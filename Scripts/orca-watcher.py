#!/usr/bin/env python3
"""
Hourhand Orca Auto-Tracker Watcher
Polls `orca worktree ps --since 1d --json` every 15s (zero computer use, zero Accessibility).
Reads enabled automation rules via `hourhand-cli rules --json`, starts/stops auto timers
while strictly respecting the Hands-off rule (hourhand-cli never overrides or stops manual timers).
"""

import fcntl
import fnmatch
import json
import logging
import logging.handlers
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path


def parse_poll_interval(raw=None) -> int:
    if raw is None:
        raw = os.environ.get("HOURHAND_POLL_SECONDS", "15")
    try:
        value = int(str(raw).strip())
    except (ValueError, TypeError):
        return 15
    return max(5, value)


def resolve_binary(env_var: str, preferred_paths, fallback_name: str) -> str:
    override = (os.environ.get(env_var) or "").strip()
    if override:
        return override
    for candidate in preferred_paths:
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return shutil.which(fallback_name) or preferred_paths[0]


APP_SUPPORT = Path(
    os.environ.get("HOURHAND_APP_SUPPORT")
    or str(Path.home() / "Library" / "Application Support" / "Hourhand")
)
STATE_FILE = APP_SUPPORT / "watcher-state.json"
STATUS_FILE = APP_SUPPORT / "watcher-status.json"
LOCK_FILE = APP_SUPPORT / "watcher.lock"
LOG_FILE = APP_SUPPORT / "watcher.log"
POLL_INTERVAL = parse_poll_interval()

ORCA_BIN = resolve_binary(
    "HOURHAND_ORCA_BIN",
    ["/Applications/Orca.app/Contents/Resources/bin/orca"],
    "orca",
)
CLI_BIN = resolve_binary(
    "HOURHAND_CLI_BIN",
    [str(Path.home() / ".local" / "bin" / "hourhand-cli")],
    "hourhand-cli",
)

_RUNTIME_STATE = {
    "lastPollMono": None,
    "idleSinceMono": {},
    "lastErrorMsg": None,
    "suppressedErrors": 0,
}
_LOGGER = None


def ensure_secure_dir(path: Path):
    path.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path, 0o700)
    except OSError:
        pass


class _SecureRotatingFileHandler(logging.handlers.RotatingFileHandler):
    def _open(self):
        ensure_secure_dir(Path(self.baseFilename).parent)
        fd = os.open(self.baseFilename, os.O_CREAT | os.O_WRONLY | os.O_APPEND, 0o600)
        try:
            os.chmod(self.baseFilename, 0o600)
        except OSError:
            pass
        return os.fdopen(fd, self.mode, encoding=self.encoding)


def get_logger() -> logging.Logger:
    global _LOGGER
    if _LOGGER is not None:
        return _LOGGER
    logger = logging.getLogger("hourhand-watcher")
    logger.setLevel(logging.INFO)
    logger.propagate = False
    try:
        ensure_secure_dir(LOG_FILE.parent)
        handler = _SecureRotatingFileHandler(
            str(LOG_FILE),
            maxBytes=1_048_576,
            backupCount=3,
            encoding="utf-8",
        )
        handler.setFormatter(logging.Formatter("%(asctime)s [hourhand-watcher] %(levelname)s: %(message)s"))
        logger.addHandler(handler)
    except OSError:
        fallback = logging.StreamHandler(sys.stderr)
        fallback.setFormatter(logging.Formatter("[hourhand-watcher] %(levelname)s: %(message)s"))
        logger.addHandler(fallback)
    _LOGGER = logger
    return logger


def log_error_dedup(message: str):
    if _RUNTIME_STATE["lastErrorMsg"] == message:
        _RUNTIME_STATE["suppressedErrors"] += 1
        return
    if _RUNTIME_STATE["suppressedErrors"] > 0:
        get_logger().warning(
            "Suppressed %d duplicate error(s): %s",
            _RUNTIME_STATE["suppressedErrors"],
            _RUNTIME_STATE["lastErrorMsg"],
        )
        _RUNTIME_STATE["suppressedErrors"] = 0
    _RUNTIME_STATE["lastErrorMsg"] = message
    get_logger().error("%s", message)


def clear_error_dedup():
    if _RUNTIME_STATE["suppressedErrors"] > 0:
        get_logger().info(
            "Recovered after %d duplicate error(s): %s",
            _RUNTIME_STATE["suppressedErrors"],
            _RUNTIME_STATE["lastErrorMsg"],
        )
    _RUNTIME_STATE["lastErrorMsg"] = None
    _RUNTIME_STATE["suppressedErrors"] = 0


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def load_json(path: Path, default):
    try:
        if path.exists():
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, type(default)):
                return data
    except Exception:
        pass
    return default


def save_json_atomic(path: Path, data):
    ensure_secure_dir(path.parent)
    tmp_name = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=str(path.parent),
            prefix=f".{path.name}.",
            suffix=".tmp",
            delete=False,
        ) as f:
            tmp_name = f.name
            os.chmod(tmp_name, 0o600)
            json.dump(data, f, indent=2)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_name, path)
        os.chmod(path, 0o600)
    except Exception:
        if tmp_name and os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
        raise


def acquire_instance_lock(lock_path: Path = None):
    target = lock_path or LOCK_FILE
    ensure_secure_dir(target.parent)
    fd = os.open(str(target), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        os.chmod(target, 0o600)
    except OSError:
        pass
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except (BlockingIOError, OSError):
        os.close(fd)
        return None
    try:
        os.ftruncate(fd, 0)
        os.write(fd, f"{os.getpid()}\n".encode("utf-8"))
    except OSError:
        pass
    return fd


def run_cmd(cmd, timeout=15):
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except Exception as e:
        return 1, "", str(e)


def safe_glob_match(text: str, pattern: str) -> bool:
    collapsed = re.sub(r"\*+", "*", pattern)
    if len(collapsed) > 256 or collapsed.count("*") > 8:
        parts = [p for p in collapsed.split("*") if p]
        pos = 0
        for part in parts:
            idx = text.find(part, pos)
            if idx == -1:
                return False
            pos = idx + len(part)
        return True
    return fnmatch.fnmatchcase(text, collapsed)


_ACTIVE_AGENT_STATES = {"working", "running", "streaming", "in_progress"}
_INACTIVE_AGENT_STATES = {
    "idle", "waiting", "ready", "done", "stopped", "inactive",
    "completed", "finished", "paused", "error", "failed",
    "cancelled", "canceled", "exited",
}
DEFAULT_IDLE_GRACE_SECONDS = 45


def is_agent_working(agent: dict) -> bool:
    """Return True ONLY when an agent is genuinely running/working/streaming."""
    if not isinstance(agent, dict):
        return False
    if agent.get("interrupted") is True:
        return False

    main_agent = agent.get("mainAgent")
    activity = agent.get("activity")
    candidates = [
        agent.get("state"),
        main_agent.get("state") if isinstance(main_agent, dict) else None,
        agent.get("status"),
        activity.get("status") if isinstance(activity, dict) else None,
    ]
    for raw in candidates:
        if not isinstance(raw, str):
            continue
        norm = raw.strip().lower()
        if not norm:
            continue
        if norm in _INACTIVE_AGENT_STATES:
            return False
        if norm in _ACTIVE_AGENT_STATES:
            return True
    return False


def is_worktree_working(wt: dict) -> bool:
    if not isinstance(wt, dict):
        return False
    agents = [a for a in (wt.get("agents") or []) if isinstance(a, dict)]
    if agents:
        # When agents are reported, trust their live turn state rather than a potentially stale worktree status.
        return any(is_agent_working(agent) for agent in agents)
    wt_status = (wt.get("status") or "").strip().lower()
    return wt_status in _ACTIVE_AGENT_STATES


def worktree_matches_rule(wt: dict, rule: dict) -> bool:
    if not isinstance(wt, dict) or not isinstance(rule, dict):
        return False
    bot_pattern = (rule.get("botPattern") or "").strip().lower()
    wt_pattern = (rule.get("worktreePattern") or "").strip().lower()
    include_workers = bool(rule.get("includeSpawnedWorkers", True))

    wt_bot = (wt.get("bot") or "").strip().lower()
    wt_repo = (wt.get("repo") or "").strip().lower()
    wt_kind = (wt.get("workspaceKind") or "").strip().lower()
    wt_name = (wt.get("displayName") or "").strip().lower()
    wt_path = (wt.get("path") or "").strip().lower()
    wt_branch = (wt.get("branch") or "").strip().lower()

    if bot_pattern:
        bot_match = False
        if wt_bot == bot_pattern or bot_pattern in wt_bot:
            bot_match = True
        elif wt_repo == "bots" and bot_pattern in wt_name:
            bot_match = True
        if not bot_match:
            return False
    elif not wt_pattern:
        return False

    if not include_workers:
        # Only match the bot's own workspace (not spawned worker worktrees or child folder-workspaces)
        if wt.get("parentWorktreeId"):
            return False
        is_bot_home = (
            (wt_repo == "bots")
            or (wt_kind == "folder-workspace")
            or (bool(wt_bot) and wt_name == wt_bot)
        )
        if not is_bot_home:
            return False

    if wt_pattern:
        fields = [wt_repo, wt_name, wt_path, wt_branch]
        if any(ch in wt_pattern for ch in "*?["):
            if not any(safe_glob_match(f, wt_pattern) for f in fields if f):
                return False
        else:
            haystack = " ".join(fields)
            if wt_pattern not in haystack:
                return False

    return True


def rule_source_key(rule: dict, bot_counts: dict) -> str:
    """Return a stable, non-empty, collision-free --source key for an automation rule."""
    bot = (rule.get("botPattern") or "").strip()
    wt = (rule.get("worktreePattern") or "").strip()
    rule_id = (rule.get("id") or "")[:8]
    if bot and not wt and bot_counts.get(bot.lower(), 0) == 1:
        return bot
    if bot:
        return f"{bot} [{rule_id}]" if rule_id else bot
    label = (rule.get("name") or wt or "worktree").strip()
    return f"{label} [{rule_id}]" if rule_id else label


def append_event(state: dict, rule_name: str, bot_name: str, action: str, detail: str):
    events = state.setdefault("recentEvents", [])
    events.insert(
        0,
        {
            "id": f"{int(time.time() * 1000)}-{uuid.uuid4().hex[:8]}-{action}",
            "timestamp": now_iso(),
            "ruleName": rule_name,
            "botName": bot_name,
            "action": action,
            "detail": detail,
        },
    )
    state["recentEvents"] = events[:30]


def write_status(state: dict, working_names: list, error: str = None):
    status_payload = {
        "lastPollAt": now_iso(),
        "pollIntervalSeconds": POLL_INTERVAL,
        "activeWorktrees": working_names,
        "recentEvents": state.get("recentEvents", [])[:20],
        "pid": os.getpid(),
    }
    if error:
        status_payload["error"] = error
    save_json_atomic(STATUS_FILE, status_payload)


def _stop_auto_timer(entry_id: str, source_key: str, trim_sec: int = 0, note: str = None):
    if entry_id:
        cmd = [CLI_BIN, "stop", "--id", entry_id]
        if source_key:
            cmd.extend(["--source", source_key])
    else:
        # Hands-Off Rule: never pass --client/--task in source-scoped fallback stop
        cmd = [CLI_BIN, "stop", "--source", source_key]
    if trim_sec > 0:
        cmd.extend(["--trim-idle-seconds", str(trim_sec)])
    if isinstance(note, str):
        clean_note = note.strip()
        if clean_note:
            cmd.extend(["--note", clean_note])
    return run_cmd(cmd)


MAX_SESSION_SNIPPETS = 40
MAX_SUMMARY_LENGTH = 90
SESSION_START_GRACE_SECONDS = 5.0

_SNIPPET_PRIORITY = {
    "pr_title": 5,
    "issue_title": 5,
    "task_title": 4,
    "chat_title": 4,
    "worktree_title": 4,
    "last_said": 3,
    "assistant_message": 3,
    "text": 3,
    "last_asked": 2,
    "branch": 1,
}

_GENERIC_TITLES = {
    "home", "new chat", "untitled", "main", "master", "develop", "dev",
    "staging", "prod", "production", "head", "default", "bots", "workspace",
    "chat", "general", "work", "session",
}

_GENERIC_BRANCHES = {
    "main", "master", "develop", "dev", "staging", "prod", "production",
    "head", "default",
}

_GENERIC_BOT_TOKENS = {
    "bot", "agent", "auto", "watcher", "worker", "orca",
}

_STOPWORDS = {
    "a", "an", "the", "and", "or", "for", "of", "to", "in", "on", "at",
    "by", "with", "from", "as", "is", "are", "was", "were", "be", "been",
    "being", "it", "its", "this", "that", "these", "those", "into", "onto",
    "up", "out", "about", "over", "after", "before", "my", "our", "your",
    "their", "just", "now", "all", "only", "also",
}

_TRAILING_DANGLING_WORDS = {
    "and", "&", "or", "for", "of", "to", "in", "on", "at", "by", "with",
    "from", "the", "a", "an", "into", "via", "about", "as",
}

_PAST_TO_IMPERATIVE = {
    "fixed": "fix", "fixing": "fix",
    "added": "add", "adding": "add",
    "implemented": "implement", "implementing": "implement",
    "updated": "update", "updating": "update",
    "created": "create", "creating": "create",
    "built": "build", "building": "build",
    "resolved": "resolve", "resolving": "resolve",
    "refactored": "refactor", "refactoring": "refactor",
    "improved": "improve", "improving": "improve",
    "removed": "remove", "removing": "remove",
    "deleted": "delete", "deleting": "delete",
    "cleaned": "clean", "cleaning": "clean",
    "configured": "configure", "configuring": "configure",
    "integrated": "integrate", "integrating": "integrate",
    "migrated": "migrate", "migrating": "migrate",
    "optimized": "optimize", "optimizing": "optimize",
    "polished": "polish", "polishing": "polish",
    "redesigned": "redesign", "redesigning": "redesign",
    "wired": "wire", "wiring": "wire",
    "enabled": "enable", "enabling": "enable",
    "disabled": "disable", "disabling": "disable",
    "styled": "style", "styling": "style",
    "repaired": "repair", "repairing": "repair",
    "debugged": "debug", "debugging": "debug",
    "hardened": "harden", "hardening": "harden",
    "deployed": "deploy", "deploying": "deploy",
    "developed": "develop", "developing": "develop",
    "tested": "test", "testing": "test",
    "verified": "verify", "verifying": "verify",
    "supported": "support", "supporting": "support",
}

_ACTION_VERBS = set(_PAST_TO_IMPERATIVE.values()) | {
    "merge", "move", "rename", "extract", "split", "simplify", "convert",
    "replace", "restore", "prevent", "handle", "validate", "format",
    "export", "import", "sync", "track", "summarize", "design", "setup",
}

_NON_WORK_PHRASES = {
    "yes", "no", "ok", "okay", "sure", "yep", "yeah", "nope", "done",
    "all set", "completed", "finished", "sounds good", "looks good",
    "looks great", "lgtm", "thanks", "thank you", "go ahead", "do it",
    "ship it", "push it", "merge it", "put it in main", "just put it in main",
    "you have full control", "you have full control of this repo",
    "this is just our own repo", "no pull request", "status", "check status",
    "what is the status", "whats the status", "working on it", "on it",
    "will do", "got it", "understood", "makes sense", "perfect", "great",
    "awesome", "nice", "cool", "hi", "hello", "hey",
}

_LEADING_FILLER_PATTERNS = [
    re.compile(r"^(?:sure|certainly|of course|absolutely|got it|great|awesome|perfect|nice|done|all set|no problem|happy to help|hey|hi|hello|thanks|thank you|please|yeah|yep|ok|okay|alright|right)[!,.:;\-\s]+", re.I),
    re.compile(r"^(?:owner request(?:\s+on\s+top\s+of\s+latest\s+main)?|user request|task|summary|changes|what i did|completed|work done|update|note|pr\s*#?\d+|issue\s*#?\d+)\s*[:\-–—]\s*", re.I),
    re.compile(r"^(?:can you|could you|would you|will you|please|let['’]?s|we need to|i need you to|i want you to|go ahead and|make sure to|help me)\s+", re.I),
    re.compile(r"^(?:i(?:'ve| have)?\s+(?:just\s+)?(?:completed|finished|wrapped up|taken care of|gone ahead and|went ahead and))\s+", re.I),
    re.compile(r"^(?:i(?:'ve| have| will|'ll|'m going to| just| also| went ahead and))\s+", re.I),
    re.compile(r"^(?:we(?:'ve| have| will|'ll| just))\s+", re.I),
    re.compile(r"^(?:here(?:'s| is)\s+(?:a\s+)?(?:summary\s+of\s+)?(?:what\s+(?:i|we)\s+did\s*[:\-]?\s*)?)", re.I),
    re.compile(r"^(?:this\s+(?:pr|commit|change|update|patch)\s+(?:will\s+)?)", re.I),
    re.compile(r"^(?:the\s+update\s+is\s+now\s+on\s+main[.:;\-\s]*)", re.I),
]

_TRAILING_NOISE_PATTERNS = [
    re.compile(r"\s*[,;.\-–—]?\s*(?:let me know if.*|please review.*|no pull request.*|all tests pass.*|verified with.*|see\s+#?\d*)$", re.I),
]

_CODE_BLOCK_RE = re.compile(r"```[\s\S]*?```")
_MD_LINK_RE = re.compile(r"\[([^\]]+)\]\([^)]+\)")
_URL_RE = re.compile(r"(?:https?://|www\.)\S+", re.I)
_ORCA_ID_RE = re.compile(
    r"\b(?:orca_session_id:\S+|task_[0-9a-f]{6,}|ctx_[0-9a-f]{6,}|"
    r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\b",
    re.I,
)
_COMMIT_HASH_RE = re.compile(r"\(\s*[0-9a-f]{7,40}\s*\)")
_FILE_PATH_RE = re.compile(
    r"(?:\bin\s+)?(?:(?:/[\w.\-]+){2,}|(?:[\w.\-]+/)+[\w.\-]+\.(?:tsx?|jsx?|py|swift|json|md|css|scss|html|sql|sh|ya?ml|toml))\b",
    re.I,
)
_INLINE_CODE_RE = re.compile(r"`([^`]+)`")
_SUMMARY_MARKER_RE = re.compile(r"(?:what i did|summary|changes made|completed)\s*:\s*(.+)", re.I)


def parse_iso_timestamp(raw) -> float:
    if not isinstance(raw, str) or not raw.strip():
        return None
    try:
        dt = datetime.fromisoformat(raw.strip().replace("Z", "+00:00"))
        return dt.timestamp()
    except Exception:
        return None


def _derive_project_prefix(rule_task_name: str, bot_name: str) -> str:
    raw_bot = (bot_name or "").strip()
    if not raw_bot:
        return ""
    tokens = [t for t in re.findall(r"[A-Za-z0-9]+", raw_bot) if t.lower() not in _GENERIC_BOT_TOKENS]
    if not tokens:
        return ""

    task_text = rule_task_name or ""
    for tok in tokens:
        if len(tok) >= 3:
            m = re.search(rf"\b({re.escape(tok)})\b", task_text, re.I)
            if m:
                matched = m.group(1)
                if matched.isupper() and len(matched) > 3:
                    return matched.capitalize()
                return matched

    if len(tokens) >= 2 and len(tokens[0]) <= 3 and tokens[0].isupper():
        tokens = tokens[1:]

    formatted = []
    for tok in tokens[:2]:
        if tok.isupper() and len(tok) <= 3:
            formatted.append(tok)
        elif tok.isupper() or tok.islower():
            formatted.append(tok.capitalize())
        else:
            formatted.append(tok)
    return " ".join(formatted)


def _strip_inline_code(match: re.Match) -> str:
    inner = match.group(1).strip()
    if not inner:
        return ""
    if "/" in inner or inner.startswith("--") or re.search(r"\.(?:tsx?|jsx?|py|swift|json|md|css|html|sql|sh)$", inner, re.I):
        return ""
    if len(inner) > 40 or " " in inner:
        return ""
    return inner


def _clean_branch_name(raw: str) -> str:
    branch = (raw or "").strip()
    for prefix in ("refs/heads/", "refs/remotes/origin/", "origin/"):
        if branch.startswith(prefix):
            branch = branch[len(prefix):]
    if not branch or branch.lower() in _GENERIC_BRANCHES:
        return ""

    lead_verb = ""
    if "/" in branch:
        head, rest = branch.split("/", 1)
        head_l = head.lower()
        if head_l in ("fix", "bugfix", "hotfix"):
            lead_verb = "Fix "
            branch = rest
        elif head_l in ("feat", "feature", "chore", "refactor", "docs", "test", "ci", "wip", "codex", "claude", "bot", "work"):
            branch = rest

    branch = re.sub(r"[-_]+", " ", branch)
    branch = re.sub(r"\b[0-9a-f]{7,40}\b", "", branch)
    branch = re.sub(r"\s+", " ", branch).strip()
    if not branch or branch.lower() in _GENERIC_BRANCHES:
        return ""
    if lead_verb and not branch.lower().startswith("fix "):
        branch = lead_verb + branch
    return branch


def _normalize_leading_verb(text: str) -> str:
    parts = text.split(None, 2)
    if not parts:
        return text
    first_l = parts[0].lower()
    if first_l in _PAST_TO_IMPERATIVE:
        imp = _PAST_TO_IMPERATIVE[first_l]
        if len(parts) == 1:
            return imp
        if len(parts) >= 2 and parts[1].lower() == "the" and len(parts) == 3:
            return f"{imp} {parts[2]}"
        return f"{imp} " + " ".join(parts[1:])
    return text


def _capitalize_phrase(text: str) -> str:
    if not text:
        return ""
    return text[0].upper() + text[1:]


def _lowercase_start_for_join(text: str) -> str:
    if not text:
        return ""
    first_word = text.split(None, 1)[0]
    if first_word.isupper() and len(first_word) >= 2:
        return text
    return text[0].lower() + text[1:]


def _is_meaningful_phrase(text: str, bot_name: str = "", prefix: str = "") -> bool:
    if not text:
        return False
    low = text.lower().strip()
    if len(low) < 8:
        return False
    if low in _GENERIC_TITLES or low in _NON_WORK_PHRASES:
        return False
    if bot_name and low == bot_name.strip().lower():
        return False
    if prefix and low == prefix.strip().lower():
        return False
    if low.startswith("{") or low.startswith("[") or "traceback" in low:
        return False
    words = re.findall(r"[A-Za-z0-9]+", low)
    if len(words) < 2:
        return False
    alpha_words = [w for w in words if any(c.isalpha() for c in w) and len(w) >= 3 and w not in _STOPWORDS]
    if not alpha_words:
        return False
    # Reject generic meta-phrases about git/control without concrete work nouns
    if re.match(r"^(?:just\s+)?(?:put|push|merge|commit)\s+(?:it|this|that)\s+(?:in|to|into)\s+(?:main|master)\b", low):
        return False
    if re.match(r"^moved?\s+main\s+forward\b", low):
        return False
    return True


def _clean_snippet_text(raw: str, kind: str = "text", bot_name: str = "", prefix: str = "") -> str:
    if not isinstance(raw, str):
        return ""
    text = raw.strip()
    if not text:
        return ""

    if kind == "branch":
        cleaned = _clean_branch_name(text)
        return _capitalize_phrase(cleaned) if _is_meaningful_phrase(cleaned, bot_name, prefix) else ""

    if "=== TASK ===" in text:
        text = text.split("=== TASK ===", 1)[1].strip()
    elif text.startswith("You are working inside Orca"):
        return ""

    text = _CODE_BLOCK_RE.sub(" ", text)
    text = _MD_LINK_RE.sub(r"\1", text)
    text = _URL_RE.sub(" ", text)
    text = _ORCA_ID_RE.sub(" ", text)
    text = _COMMIT_HASH_RE.sub(" ", text)
    text = _INLINE_CODE_RE.sub(_strip_inline_code, text)
    text = _FILE_PATH_RE.sub(" ", text)

    # Strip markdown emphasis/headings/blockquotes
    text = re.sub(r"[*_~`]+", "", text)
    text = re.sub(r"(?m)^\s*#{1,6}\s*", "", text)
    text = re.sub(r"(?m)^\s*>\s*", "", text)
    text = re.sub(r"(?m)^\s*(?:[-•*]|\d+[.)])\s+", "", text)

    # Prefer explicit "What I did:" / "Summary:" section if present
    m_summary = _SUMMARY_MARKER_RE.search(text)
    if m_summary:
        text = m_summary.group(1).strip()

    # Split into candidate sentences/lines and pick the first meaningful work clause
    raw_clauses = []
    for line in re.split(r"[\r\n]+", text):
        line = line.strip()
        if not line:
            continue
        for sent in re.split(r"(?<=[.!?])\s+", line):
            sent = sent.strip()
            if sent:
                raw_clauses.append(sent)

    for clause in raw_clauses:
        cand = clause
        # Iteratively strip conversational filler / meta prefixes
        for _ in range(5):
            prev = cand
            for pat in _LEADING_FILLER_PATTERNS:
                cand = pat.sub("", cand).strip()
            if cand == prev:
                break

        for pat in _TRAILING_NOISE_PATTERNS:
            cand = pat.sub("", cand).strip()

        cand = re.sub(r"\s+", " ", cand).strip(" \t\r\n.,!?:;-–—\"'()")
        cand = _normalize_leading_verb(cand)
        cand = re.sub(r"\s+", " ", cand).strip(" \t\r\n.,!?:;-–—\"'()")
        cand_words = cand.split()
        while len(cand_words) > 2 and cand_words[-1].lower().strip(",;:-–—") in _TRAILING_DANGLING_WORDS:
            cand_words.pop()
        cand = " ".join(cand_words).strip(" \t\r\n.,!?:;-–—\"'()")

        # Strip redundant leading project prefix from clause (re-applied cleanly later)
        if prefix:
            cand = re.sub(rf"^{re.escape(prefix)}\s*[:\-–—]\s*", "", cand, flags=re.I).strip()

        if _is_meaningful_phrase(cand, bot_name=bot_name, prefix=prefix):
            return _capitalize_phrase(cand)

    return ""


def _content_words(text: str) -> set:
    return {
        w for w in re.findall(r"[a-z0-9]+", text.lower())
        if len(w) >= 2 and w not in _STOPWORDS
    }


def _jaccard_similarity(a: set, b: set) -> float:
    if not a or not b:
        return 0.0
    inter = len(a & b)
    union = len(a | b)
    return inter / union if union else 0.0


def _overlap_coefficient(a: set, b: set) -> float:
    if not a or not b:
        return 0.0
    denom = min(len(a), len(b))
    return len(a & b) / denom if denom else 0.0


def _is_redundant_topic(a: set, b: set) -> bool:
    return _jaccard_similarity(a, b) >= 0.6 or _overlap_coefficient(a, b) >= 0.65


def _truncate_clean(text: str, max_len: int = MAX_SUMMARY_LENGTH) -> str:
    text = re.sub(r"\s+", " ", text).strip()
    if len(text) <= max_len:
        return text
    cut = text[:max_len].rsplit(" ", 1)[0].strip(" ,;:-–—")
    if not cut:
        cut = text[:max_len].strip()
    words = cut.split()
    while len(words) > 2 and words[-1].lower().strip(",;:-–—") in _TRAILING_DANGLING_WORDS:
        words.pop()
    return " ".join(words).strip(" ,;:-–—")


def summarize_session_work(rule_task_name: str, bot_name: str, snippets) -> str:
    """
    Deterministically turn captured Orca session activity snippets into a short,
    crisp, invoice-ready timesheet description (max ~90 chars).
    Always falls back safely to `rule_task_name` on empty/low-signal input or error.
    """
    fallback = (rule_task_name or "").strip() or (bot_name or "").strip() or "Work session"
    try:
        if not snippets:
            return fallback

        prefix = _derive_project_prefix(rule_task_name or "", bot_name or "")
        candidates = []

        for item in snippets:
            if isinstance(item, str):
                kind, raw_text = "text", item
            elif isinstance(item, dict):
                kind = str(item.get("kind") or "text").strip().lower()
                raw_text = item.get("text") or item.get("title") or ""
            else:
                continue

            cleaned = _clean_snippet_text(raw_text, kind=kind, bot_name=bot_name or "", prefix=prefix)
            if not cleaned:
                continue

            priority = _SNIPPET_PRIORITY.get(kind, 3)
            words = _content_words(cleaned)
            if not words:
                continue

            # Favor crisp phrases with action verbs and ideal invoice-line length (16..68 chars)
            first_word = cleaned.split(None, 1)[0].lower()
            score = 0
            if first_word in _ACTION_VERBS:
                score += 3
            if 16 <= len(cleaned) <= 68:
                score += 2
            elif len(cleaned) <= 90:
                score += 1
            if len(words) >= 3:
                score += 1

            candidates.append({
                "text": cleaned,
                "priority": priority,
                "score": score,
                "words": words,
            })

        if not candidates:
            return fallback

        # Deduplicate semantically overlapping snippets (keep highest priority, then score)
        candidates.sort(key=lambda c: (c["priority"], c["score"], -abs(len(c["text"]) - 42)), reverse=True)
        unique = []
        for cand in candidates:
            if any(_is_redundant_topic(cand["words"], u["words"]) for u in unique):
                continue
            unique.append(cand)

        if not unique:
            return fallback

        primary = unique[0]["text"]
        prefix_str = f"{prefix}: " if prefix and not primary.lower().startswith(prefix.lower()) else ""
        budget = MAX_SUMMARY_LENGTH - len(prefix_str)

        combined = primary
        primary_already_compound = (" & " in primary) or bool(re.search(r"\band\b", primary, re.I))
        if len(unique) >= 2 and unique[1]["priority"] >= 2 and not primary_already_compound:
            second = unique[1]["text"]
            if _jaccard_similarity(unique[0]["words"], unique[1]["words"]) < 0.35 and _overlap_coefficient(unique[0]["words"], unique[1]["words"]) < 0.5:
                # Share leading verb cleanly when both start with the same action (e.g. "Add X" + "Add Y" -> "Add X & Y")
                p1_parts = primary.split(None, 1)
                p2_parts = second.split(None, 1)
                if (
                    len(p1_parts) == 2
                    and len(p2_parts) == 2
                    and p1_parts[0].lower() == p2_parts[0].lower()
                    and p1_parts[0].lower() in _ACTION_VERBS
                ):
                    second_join = _lowercase_start_for_join(p2_parts[1])
                else:
                    second_join = _lowercase_start_for_join(second)

                candidate_pair = f"{primary} & {second_join}"
                if len(candidate_pair) <= budget:
                    combined = candidate_pair

        final_text = _truncate_clean(f"{prefix_str}{combined}", MAX_SUMMARY_LENGTH)
        return final_text if len(final_text) >= 6 else fallback
    except Exception:
        return fallback


def fetch_bot_chats(bot_name: str, cache: dict) -> list:
    key = (bot_name or "").strip().lower()
    if not key:
        return []
    if key in cache:
        return cache[key]
    chats = []
    try:
        rc, out, _ = run_cmd([ORCA_BIN, "bot", "chats", "--bot", bot_name.strip(), "--json"], timeout=5)
        if rc == 0 and out:
            data = json.loads(out)
            if isinstance(data, dict):
                res = data.get("result")
                if isinstance(res, dict) and isinstance(res.get("chats"), list):
                    chats = [c for c in res["chats"] if isinstance(c, dict)]
    except Exception:
        chats = []
    cache[key] = chats
    return chats


def collect_rule_session_snippets(
    rule: dict,
    worktrees: list,
    session_started_at: float,
    bot_chats_cache: dict,
) -> list:
    """
    Collect work activity snippets observed during THIS active session only
    (strictly filtering out stale worktree/chat text older than session_started_at).
    """
    collected = []
    if not isinstance(rule, dict):
        return collected
    try:
        session_start_ms = int((float(session_started_at) - SESSION_START_GRACE_SECONDS) * 1000)
    except (TypeError, ValueError):
        return collected

    def add(kind: str, val):
        if isinstance(val, str):
            s = val.strip()
            if s:
                collected.append({"kind": kind, "text": s[:400]})

    matched_bot_name = (rule.get("botPattern") or "").strip()

    for wt in worktrees or []:
        if not worktree_matches_rule(wt, rule):
            continue
        if not matched_bot_name and isinstance(wt.get("bot"), str) and wt["bot"].strip():
            matched_bot_name = wt["bot"].strip()

        wt_working = is_worktree_working(wt)
        wt_last_act = wt.get("lastActivityAt")
        wt_recent = isinstance(wt_last_act, (int, float)) and wt_last_act >= session_start_ms
        if not (wt_working or wt_recent):
            continue

        # Linked PR / Issue titles (highest signal)
        for field, kind in (
            ("linkedPR", "pr_title"),
            ("linkedGitLabMR", "pr_title"),
            ("linkedIssue", "issue_title"),
            ("linkedLinearIssue", "issue_title"),
            ("linkedGitLabIssue", "issue_title"),
        ):
            linked = wt.get(field)
            if isinstance(linked, dict):
                add(kind, linked.get("title"))
        for item in wt.get("linkedItems") or []:
            if isinstance(item, dict):
                add("issue_title", item.get("title"))

        # Worktree display name & branch (skip generic/bot/repo names)
        wt_disp = (wt.get("displayName") or "").strip()
        wt_repo = (wt.get("repo") or "").strip().lower()
        wt_bot = (wt.get("bot") or "").strip().lower()
        if wt_disp and wt_disp.lower() not in _GENERIC_TITLES and wt_disp.lower() not in (wt_repo, wt_bot):
            add("worktree_title", wt_disp)
        add("branch", wt.get("branch"))

        # Active or session-updated agents inside this worktree
        for agent in wt.get("agents") or []:
            if not isinstance(agent, dict):
                continue
            activity = agent.get("activity") or {}
            agent_working = is_agent_working(agent)
            agent_ts = max(
                (
                    v for v in (
                        agent.get("updatedAt"),
                        agent.get("stateStartedAt"),
                        activity.get("sortAt") if isinstance(activity, dict) else None,
                    )
                    if isinstance(v, (int, float))
                ),
                default=0,
            )
            if not (agent_working or agent_ts >= session_start_ms):
                continue

            add("task_title", agent.get("taskTitle"))
            if isinstance(activity, dict):
                add("task_title", activity.get("title"))
            add("task_title", agent.get("conversationName"))
            add("task_title", agent.get("displayName"))
            add("assistant_message", agent.get("lastAssistantMessage"))

    # Query `orca bot chats --bot "<bot_name>" --json` for session-fresh asks/answers
    if matched_bot_name:
        for chat in fetch_bot_chats(matched_bot_name, bot_chats_cache):
            last_act = chat.get("lastActivityAt")
            if not (isinstance(last_act, (int, float)) and last_act >= session_start_ms):
                continue
            title = (chat.get("title") or "").strip()
            if title and title.lower() not in _GENERIC_TITLES and title.lower() != matched_bot_name.lower():
                add("chat_title", title)
            add("last_said", chat.get("lastSaid"))
            add("last_asked", chat.get("lastAsked"))

    return collected


def merge_session_snippets(existing: list, new_snippets: list) -> list:
    merged = []
    seen = set()
    for item in (existing or []) + (new_snippets or []):
        if isinstance(item, str):
            norm = {"kind": "text", "text": item.strip()[:400]}
        elif isinstance(item, dict) and isinstance(item.get("text"), str):
            norm = {
                "kind": str(item.get("kind") or "text").strip().lower(),
                "text": item["text"].strip()[:400],
            }
        else:
            continue
        if not norm["text"]:
            continue
        key = (norm["kind"], norm["text"].lower())
        if key in seen:
            continue
        seen.add(key)
        merged.append(norm)
    if len(merged) > MAX_SESSION_SNIPPETS:
        merged = merged[-MAX_SESSION_SNIPPETS:]
    return merged


def poll_once(state: dict):
    now_ts = time.time()
    now_mono = time.monotonic()
    last_poll_ts = state.get("lastPollTs")
    last_poll_mono = _RUNTIME_STATE.get("lastPollMono")
    sleep_gap_threshold = max(POLL_INTERVAL * 4, 120)

    is_sleep_gap = False
    if last_poll_ts is not None:
        wall_delta = now_ts - float(last_poll_ts)
        if last_poll_mono is not None:
            mono_delta = now_mono - float(last_poll_mono)
            if wall_delta > sleep_gap_threshold and (wall_delta - mono_delta) > 60:
                is_sleep_gap = True
            elif mono_delta > sleep_gap_threshold:
                is_sleep_gap = True
        else:
            if wall_delta > sleep_gap_threshold:
                is_sleep_gap = True

    # 1. Fetch enabled automation rules from Hourhand
    rc, out, err = run_cmd([CLI_BIN, "rules", "--json"])
    if rc != 0 or not out:
        rules_err = err or f"hourhand-cli rules failed (rc={rc})"
        log_error_dedup(f"rules error (rc={rc}): {rules_err}")
        write_status(state, [], error=rules_err)
        return
    try:
        rules = json.loads(out)
        if not isinstance(rules, list):
            raise ValueError("rules JSON is not a list")
    except Exception as e:
        rules_err = f"rules parse error: {e}"
        log_error_dedup(rules_err)
        write_status(state, [], error=rules_err)
        return

    enabled_rules = []
    for r in rules:
        if not isinstance(r, dict):
            continue
        if not r.get("isEnabled", True):
            continue
        if not (isinstance(r.get("id"), str) and r["id"].strip()):
            continue
        if not (isinstance(r.get("clientName"), str) and r["clientName"].strip()):
            continue
        if not (isinstance(r.get("taskName"), str) and r["taskName"].strip()):
            continue
        enabled_rules.append(r)

    bot_counts = {}
    for r in enabled_rules:
        b = (r.get("botPattern") or "").strip().lower()
        if b:
            bot_counts[b] = bot_counts.get(b, 0) + 1

    # 2. Fetch currently active auto-timer sources so we recover cleanly across watcher restarts
    active_auto_by_tuple = {}
    active_auto_by_id = {}
    active_auto_by_source = {}
    rc_st, out_st, _ = run_cmd([CLI_BIN, "status", "--json"])
    if rc_st == 0 and out_st:
        try:
            st_data = json.loads(out_st)
            if isinstance(st_data, dict):
                for t in st_data.get("activeTimers") or []:
                    if not isinstance(t, dict):
                        continue
                    if t.get("isAutoTracked") and t.get("source"):
                        entry_id = t.get("entryId")
                        src_norm = t["source"].strip().lower()
                        key = (
                            src_norm,
                            (t.get("clientName") or "").strip().lower(),
                            (t.get("taskName") or "").strip().lower(),
                        )
                        active_auto_by_tuple[key] = entry_id
                        if entry_id:
                            active_auto_by_id[entry_id] = t
                        active_auto_by_source[src_norm] = entry_id
        except Exception:
            pass

    # 3. Fetch Orca worktree activity
    ps_error = None
    worktrees = []
    rc_ps, out_ps, err_ps = run_cmd([ORCA_BIN, "worktree", "ps", "--since", "1d", "--json"])
    if rc_ps != 0 or not out_ps:
        ps_error = err_ps or f"orca worktree ps failed (rc={rc_ps})"
        log_error_dedup(f"orca ps error (rc={rc_ps}): {ps_error}")
    else:
        try:
            ps_data = json.loads(out_ps)
            if not isinstance(ps_data, dict):
                raise ValueError("orca ps root JSON is not an object")
            result_obj = ps_data.get("result")
            if not isinstance(result_obj, dict):
                raise ValueError("orca ps missing 'result' object")
            raw_worktrees = result_obj.get("worktrees")
            if not isinstance(raw_worktrees, list):
                raise ValueError("orca ps missing 'worktrees' list")
            worktrees = [w for w in raw_worktrees if isinstance(w, dict)]
        except Exception as e:
            ps_error = f"orca ps parse error: {e}"
            log_error_dedup(ps_error)

    # CRITICAL: Never stop or trim active timers when Orca CLI returns a transient error
    # (e.g. during Mac wake / Orca reconnect). Treat as unknown state and preserve timers & lastPollTs.
    if ps_error is not None:
        write_status(state, [], error=ps_error)
        return

    clear_error_dedup()

    working_names = [
        f"{w.get('bot') or 'NoBot'}/{w.get('displayName') or w.get('repo') or '?'}"
        for w in worktrees
        if is_worktree_working(w)
    ]

    rule_states = state.setdefault("rules", {})
    enabled_rule_ids = set()
    bot_chats_cache = {}

    for rule in enabled_rules:
        rule_id = rule["id"]
        enabled_rule_ids.add(rule_id)
        rule_name = (rule.get("name") or rule_id).strip()
        source_key = rule_source_key(rule, bot_counts)
        display_bot = (rule.get("botPattern") or "").strip() or source_key
        client_name = rule["clientName"]
        task_name = rule["taskName"]
        try:
            idle_grace = max(0, int(rule.get("idleGraceSeconds", DEFAULT_IDLE_GRACE_SECONDS)))
        except (ValueError, TypeError):
            idle_grace = DEFAULT_IDLE_GRACE_SECONDS
        try:
            rounding = max(0, int(rule.get("roundingMinutes", 15)))
        except (ValueError, TypeError):
            rounding = 15

        rule_tuple = (
            source_key.strip().lower(),
            client_name.strip().lower(),
            task_name.strip().lower(),
        )

        matched_working = any(
            worktree_matches_rule(wt, rule) and is_worktree_working(wt)
            for wt in worktrees
        )

        rs = rule_states.setdefault(
            rule_id,
            {"tracking": False, "idleSince": None, "lastWorkingAt": None, "sessionStartedAt": None, "sessionSnippets": []},
        )

        # If this rule's source key changed while an old auto-timer was tracked, stop the old one cleanly
        prev_source_key = rs.get("activeSourceKey")
        if rs.get("tracking") and prev_source_key and prev_source_key != source_key:
            prev_entry_id = rs.get("activeEntryId")
            if prev_entry_id not in active_auto_by_id:
                prev_entry_id = active_auto_by_source.get(prev_source_key.strip().lower())
            if prev_entry_id or prev_source_key.strip().lower() in active_auto_by_source:
                prev_summary = summarize_session_work(task_name, display_bot, rs.get("sessionSnippets") or [])
                _stop_auto_timer(prev_entry_id, prev_source_key, trim_sec=0, note=prev_summary)
            rs["tracking"] = False
            rs["idleSince"] = None
            rs["activeEntryId"] = None
            rs["activeSourceKey"] = source_key
            rs["sessionStartedAt"] = None
            rs["sessionSnippets"] = []
            _RUNTIME_STATE["idleSinceMono"].pop(rule_id, None)

        if matched_working:
            if is_sleep_gap and rs.get("tracking") and last_poll_ts is not None:
                get_logger().warning(
                    "Sleep gap (%ds) detected while rule '%s' remained working",
                    int(max(0.0, now_ts - float(last_poll_ts))),
                    rule_name,
                )
            rs["idleSince"] = None
            _RUNTIME_STATE["idleSinceMono"].pop(rule_id, None)
            rs["lastWorkingAt"] = now_ts
            rs["activeSourceKey"] = source_key
            if rule_tuple in active_auto_by_tuple:
                # Already running in Hourhand — skip redundant CLI start invocation
                active_id = active_auto_by_tuple.get(rule_tuple)
                rs["tracking"] = True
                rs["activeEntryId"] = active_id
                if rs.get("sessionStartedAt") is None:
                    timer_info = active_auto_by_id.get(active_id) or {}
                    rs["sessionStartedAt"] = parse_iso_timestamp(timer_info.get("startTime")) or now_ts
                    rs["sessionSnippets"] = []
            else:
                rc_start, start_out, _ = run_cmd(
                    [
                        CLI_BIN,
                        "start",
                        "--client",
                        client_name,
                        "--task",
                        task_name,
                        "--note",
                        task_name,
                        "--auto",
                        "--source",
                        source_key,
                        "--rounding",
                        str(rounding),
                    ]
                )
                if rc_start == 0:
                    parts = start_out.split()
                    started_id = parts[1] if len(parts) >= 2 else None
                    if start_out.startswith("STARTED"):
                        rs["tracking"] = True
                        rs["activeEntryId"] = started_id
                        rs["sessionStartedAt"] = now_ts
                        rs["sessionSnippets"] = []
                        append_event(
                            state,
                            rule_name,
                            display_bot,
                            "started",
                            f"Started {client_name} / {task_name}",
                        )
                    elif start_out.startswith("ALREADY_RUNNING"):
                        rs["tracking"] = True
                        rs["activeEntryId"] = started_id
                        if rs.get("sessionStartedAt") is None:
                            timer_info = active_auto_by_id.get(started_id) or {}
                            rs["sessionStartedAt"] = parse_iso_timestamp(timer_info.get("startTime")) or now_ts
                            rs["sessionSnippets"] = []
                    elif start_out.startswith("IGNORED_MANUAL_ACTIVE"):
                        # Hands-off rule: manual timer is active, do not touch
                        if rs.get("lastNotice") != "manual":
                            append_event(
                                state,
                                rule_name,
                                display_bot,
                                "skipped_manual",
                                "Skipped auto-start because a manual timer is active",
                            )
                            rs["lastNotice"] = "manual"

            # Collect session activity snippets while auto-timer is active
            if rs.get("tracking"):
                session_started = rs.get("sessionStartedAt")
                if session_started is None:
                    session_started = now_ts
                    rs["sessionStartedAt"] = session_started
                try:
                    fresh = collect_rule_session_snippets(rule, worktrees, session_started, bot_chats_cache)
                    rs["sessionSnippets"] = merge_session_snippets(rs.get("sessionSnippets") or [], fresh)
                except Exception:
                    pass
        else:
            rs["lastNotice"] = None
            has_live_auto = rule_tuple in active_auto_by_tuple
            if has_live_auto:
                active_id = active_auto_by_tuple.get(rule_tuple)
                rs["activeEntryId"] = active_id
                rs["activeSourceKey"] = source_key
                if not rs.get("tracking"):
                    rs["tracking"] = True
                if rs.get("sessionStartedAt") is None:
                    timer_info = active_auto_by_id.get(active_id) or {}
                    rs["sessionStartedAt"] = parse_iso_timestamp(timer_info.get("startTime")) or rs.get("lastWorkingAt") or now_ts
                    rs["sessionSnippets"] = []
            if rs.get("tracking"):
                if not has_live_auto and rc_st == 0:
                    # Auto timer was already stopped externally (e.g. manually in UI)
                    rs["tracking"] = False
                    rs["idleSince"] = None
                    rs["activeEntryId"] = None
                    rs["sessionStartedAt"] = None
                    rs["sessionSnippets"] = []
                    _RUNTIME_STATE["idleSinceMono"].pop(rule_id, None)
                else:
                    if rs.get("idleSince") is None:
                        if is_sleep_gap:
                            rs["idleSince"] = rs.get("lastWorkingAt") or float(last_poll_ts)
                            _RUNTIME_STATE["idleSinceMono"].pop(rule_id, None)
                        else:
                            rs["idleSince"] = now_ts
                            _RUNTIME_STATE["idleSinceMono"][rule_id] = now_mono

                    idle_mono = _RUNTIME_STATE["idleSinceMono"].get(rule_id)
                    if idle_mono is not None:
                        idle_elapsed = max(0.0, now_mono - float(idle_mono))
                    else:
                        wall_idle = now_ts - float(rs["idleSince"])
                        if wall_idle < 0:
                            # Backward clock jump after restart: reset baseline so timer still auto-stops
                            rs["idleSince"] = now_ts
                            _RUNTIME_STATE["idleSinceMono"][rule_id] = now_mono
                            idle_elapsed = 0.0
                        else:
                            idle_elapsed = wall_idle

                    if idle_elapsed >= idle_grace:
                        trim_sec = int(round(idle_elapsed))
                        active_entry_id = active_auto_by_tuple.get(rule_tuple)
                        # Final snippet capture right before stopping so we catch final bot answer / PR title
                        session_started = rs.get("sessionStartedAt") or rs.get("lastWorkingAt") or now_ts
                        try:
                            final_fresh = collect_rule_session_snippets(rule, worktrees, session_started, bot_chats_cache)
                            rs["sessionSnippets"] = merge_session_snippets(rs.get("sessionSnippets") or [], final_fresh)
                        except Exception:
                            pass
                        summary_note = summarize_session_work(
                            task_name,
                            display_bot,
                            rs.get("sessionSnippets") or [],
                        )
                        rc_stop, stop_out, err_stop = _stop_auto_timer(
                            active_entry_id,
                            source_key,
                            trim_sec=trim_sec,
                            note=summary_note,
                        )
                        if rc_stop == 0:
                            rs["tracking"] = False
                            rs["idleSince"] = None
                            rs["activeEntryId"] = None
                            rs["sessionStartedAt"] = None
                            rs["sessionSnippets"] = []
                            _RUNTIME_STATE["idleSinceMono"].pop(rule_id, None)
                            if stop_out.startswith("STOPPED"):
                                idle_label = f"{trim_sec // 60}m" if trim_sec >= 60 else f"{trim_sec}s"
                                append_event(
                                    state,
                                    rule_name,
                                    display_bot,
                                    "stopped",
                                    f"Stopped after {idle_label} idle (trimmed {trim_sec}s) · {summary_note}",
                                )
                        elif err_stop:
                            log_error_dedup(f"stop error (rc={rc_stop}): {err_stop}")

    # 4. Stop and prune any rules that were disabled or deleted while tracking
    stale_rule_ids = [rid for rid in list(rule_states.keys()) if rid not in enabled_rule_ids]
    for stale_id in stale_rule_ids:
        stale_rs = rule_states.get(stale_id)
        if isinstance(stale_rs, dict):
            prev_source = stale_rs.get("activeSourceKey")
            prev_entry_id = stale_rs.get("activeEntryId")
            if prev_entry_id not in active_auto_by_id:
                prev_entry_id = active_auto_by_source.get((prev_source or "").strip().lower())
            if stale_rs.get("tracking") or prev_entry_id:
                if prev_entry_id or prev_source:
                    rc_stop, stop_out, err_stop = _stop_auto_timer(prev_entry_id, prev_source or "", trim_sec=0)
                    if rc_stop == 0 and stop_out.startswith("STOPPED"):
                        append_event(
                            state,
                            stale_id,
                            prev_source or "auto",
                            "stopped",
                            "Stopped auto-timer after rule was disabled or deleted",
                        )
                    elif rc_stop != 0 and err_stop:
                        log_error_dedup(f"stale rule stop error (rc={rc_stop}): {err_stop}")
        rule_states.pop(stale_id, None)
        _RUNTIME_STATE["idleSinceMono"].pop(stale_id, None)

    state["lastPollTs"] = now_ts
    _RUNTIME_STATE["lastPollMono"] = now_mono
    save_json_atomic(STATE_FILE, state)
    write_status(state, working_names, error=None)


def main():
    os.umask(0o077)
    ensure_secure_dir(APP_SUPPORT)

    lock_fd = acquire_instance_lock(LOCK_FILE)
    if lock_fd is None:
        get_logger().info("Another hourhand watcher instance is already running; exiting.")
        return

    try:
        state = load_json(STATE_FILE, {"rules": {}, "recentEvents": []})

        if "--once" in sys.argv:
            poll_once(state)
            return

        while True:
            try:
                poll_once(state)
            except Exception as e:
                log_error_dedup(f"unhandled poll error: {e}")
            time.sleep(POLL_INTERVAL)
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            os.close(lock_fd)
        except OSError:
            pass


if __name__ == "__main__":
    main()
