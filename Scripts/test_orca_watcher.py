#!/usr/bin/env python3
"""
Unit tests for Scripts/orca-watcher.py automatic session work summarization,
freshness filtering, markdown/filler stripping, deduplication, and Hands-Off Rule.
"""

import importlib.util
import json
import os
import tempfile
import time
import unittest
from pathlib import Path


def _load_watcher(app_support: Path):
    watcher_path = Path(__file__).resolve().parent / "orca-watcher.py"
    os.environ["HOURHAND_APP_SUPPORT"] = str(app_support)
    os.environ["HOURHAND_POLL_SECONDS"] = "15"
    spec = importlib.util.spec_from_file_location("orca_watcher_test_mod", str(watcher_path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class TestSummarizeSessionWork(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory(prefix="hourhand-watcher-unit-")
        cls.mod = _load_watcher(Path(cls._tmp.name))

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_portal_tax_fix_from_conversational_markdown(self):
        snippets = [
            "Sure! I have completed fixing the quote line-item tax calculation in `src/quotes/tax.ts`. "
            "See https://github.com/acme-corp/portal-web/pull/142",
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertEqual(out, "Portal: Fix quote line-item tax calculation")
        self.assertLessEqual(len(out), 90)

    def test_portal_combines_two_distinct_deliverables(self):
        snippets = [
            {"kind": "pr_title", "text": "Add PDF export preview"},
            {"kind": "task_title", "text": "Added customer selector"},
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertEqual(out, "Portal: Add PDF export preview & customer selector")
        self.assertLessEqual(len(out), 90)

    def test_deduplicates_repeated_topics_across_polls(self):
        snippets = [
            {"kind": "last_asked", "text": "Can you fix the quote line-item tax calculation?"},
            {"kind": "worktree_title", "text": "Fix quote line-item tax calculation"},
            {"kind": "last_said", "text": "**What I did:** Fixed the quote line-item tax calculation!"},
            {"kind": "branch", "text": "refs/heads/fix/quote-line-item-tax-calculation"},
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertEqual(out, "Portal: Fix quote line-item tax calculation")

    def test_strips_markdown_code_urls_ids_and_filler(self):
        snippets = [
            "### Done!\n"
            "Here's a summary of what I did:\n"
            "```ts\nconst tax = subtotal * rate;\n```\n"
            "- **Implemented** [margin validation](https://github.com/acme-corp/portal/pull/88) "
            "for orca_session_id:08234690-3e31-45f5-ba9a-fda9a31b1064 task_8463c9c51af5 (feb2076) "
            "in `src/components/QuoteForm.tsx`.",
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertTrue(out.startswith("Portal: "))
        self.assertIn("Implement margin validation", out)
        self.assertNotIn("```", out)
        self.assertNotIn("https://", out)
        self.assertNotIn("orca_session_id", out)
        self.assertNotIn("task_8463c9c51af5", out)
        self.assertNotIn("QuoteForm.tsx", out)
        self.assertLessEqual(len(out), 90)

    def test_fallback_when_no_meaningful_snippets(self):
        for noisy in (
            [],
            None,
            ["Home", "Sure!", "ok", "thanks", "LGTM", "Just put it in main."],
            [{"kind": "branch", "text": "refs/heads/main"}],
            ["You are working inside Orca, a multi-agent IDE."],
        ):
            out = self.mod.summarize_session_work(
                "Develop Portal Create-Quote Page",
                "ACME PORTAL",
                noisy,
            )
            self.assertEqual(out, "Develop Portal Create-Quote Page")

    def test_length_cap_truncates_cleanly_at_word_boundary(self):
        snippets = [
            "Implement comprehensive multi-currency quote discount tiers with automated approval routing and customer email notifications",
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertLessEqual(len(out), 90)
        self.assertTrue(out.startswith("Portal: "))
        self.assertFalse(out.endswith(("and", "&", "with", "for", "the")))

    def test_stale_chat_excluded_and_fresh_chat_included(self):
        now_ts = time.time()
        session_started = now_ts - 60  # started 1 minute ago
        old_ms = int((session_started - 3600) * 1000)  # 1 hour BEFORE session
        fresh_ms = int((now_ts - 10) * 1000)  # 10s ago (inside session)

        orig_run_cmd = self.mod.run_cmd
        try:
            def fake_run_cmd(cmd, timeout=15):
                if "bot" in cmd and "chats" in cmd:
                    return 0, json.dumps({
                        "ok": True,
                        "result": {
                            "bot": "ACME PORTAL",
                            "chats": [
                                {
                                    "id": "old-chat",
                                    "title": "Old Stale Work",
                                    "lastActivityAt": old_ms,
                                    "lastAsked": "Refactor legacy billing table",
                                    "lastSaid": "Refactored legacy billing table",
                                },
                                {
                                    "id": "fresh-chat",
                                    "title": "Home",
                                    "lastActivityAt": fresh_ms,
                                    "lastAsked": "Fix quote line-item tax calculation",
                                    "lastSaid": "Fixed quote line-item tax calculation",
                                },
                            ],
                        },
                    }), ""
                return 0, "", ""

            self.mod.run_cmd = fake_run_cmd
            rule = {
                "id": "r-portal",
                "name": "Auto · ACME PORTAL",
                "botPattern": "ACME PORTAL",
                "worktreePattern": "",
                "includeSpawnedWorkers": True,
                "clientName": "Acme Corp",
                "taskName": "Develop Portal Create-Quote Page",
            }
            snippets = self.mod.collect_rule_session_snippets(rule, [], session_started, {})
            joined = " ".join(s["text"] for s in snippets)
            self.assertNotIn("legacy billing", joined.lower())
            self.assertIn("tax calculation", joined.lower())

            summary = self.mod.summarize_session_work(
                rule["taskName"],
                rule["botPattern"],
                snippets,
            )
            self.assertEqual(summary, "Portal: Fix quote line-item tax calculation")
        finally:
            self.mod.run_cmd = orig_run_cmd

    def test_poll_once_collects_and_passes_summary_note_on_stop_with_handsoff_source(self):
        orig_run_cmd = self.mod.run_cmd
        stop_calls = []
        now_ts = time.time()
        now_ms = int(now_ts * 1000)
        try:
            def fake_run_cmd(cmd, timeout=15):
                if "rules" in cmd:
                    return 0, json.dumps([{
                        "id": "r-portal",
                        "name": "Auto · ACME PORTAL",
                        "botPattern": "ACME PORTAL",
                        "worktreePattern": "",
                        "includeSpawnedWorkers": True,
                        "clientName": "Acme Corp",
                        "taskName": "Develop Portal Create-Quote Page",
                        "idleGraceSeconds": 60,
                        "roundingMinutes": 15,
                        "isEnabled": True,
                    }]), ""
                if "status" in cmd:
                    return 0, json.dumps({
                        "activeTimers": [{
                            "entryId": "entry-42",
                            "isAutoTracked": True,
                            "source": "ACME PORTAL",
                            "clientName": "Acme Corp",
                            "taskName": "Develop Portal Create-Quote Page",
                        }]
                    }), ""
                if "worktree" in cmd:
                    return 0, json.dumps({
                        "result": {
                            "worktrees": [{
                                "bot": "ACME PORTAL",
                                "repo": "portal-web",
                                "displayName": "Quote PDF Export",
                                "branch": "refs/heads/feat/pdf-export-preview",
                                "status": "idle",
                                "lastActivityAt": now_ms,
                                "linkedPR": {"title": "Add PDF export preview & customer selector"},
                                "agents": [],
                            }]
                        }
                    }), ""
                if "bot" in cmd and "chats" in cmd:
                    return 0, json.dumps({"result": {"bot": "ACME PORTAL", "chats": []}}), ""
                if "stop" in cmd:
                    stop_calls.append(cmd)
                    return 0, "STOPPED entry-42", ""
                return 0, "", ""

            self.mod.run_cmd = fake_run_cmd
            self.mod._RUNTIME_STATE["lastPollMono"] = None
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()

            state = {
                "lastPollTs": now_ts - 15,
                "rules": {
                    "r-portal": {
                        "tracking": True,
                        "idleSince": now_ts - 120,
                        "lastWorkingAt": now_ts - 120,
                        "activeSourceKey": "ACME PORTAL",
                        "activeEntryId": "entry-42",
                        "sessionStartedAt": now_ts - 600,
                        "sessionSnippets": [],
                    }
                },
                "recentEvents": [],
            }
            self.mod.poll_once(state)
            self.assertEqual(len(stop_calls), 1)
            cmd = stop_calls[0]
            self.assertIn("--id", cmd)
            self.assertIn("entry-42", cmd)
            self.assertIn("--source", cmd)
            self.assertIn("ACME PORTAL", cmd)
            self.assertIn("--note", cmd)
            note_val = cmd[cmd.index("--note") + 1]
            self.assertEqual(note_val, "Portal: Add PDF export preview & customer selector")
            self.assertFalse(state["rules"]["r-portal"]["tracking"])
            self.assertEqual(state["rules"]["r-portal"]["sessionSnippets"], [])
        finally:
            self.mod.run_cmd = orig_run_cmd


if __name__ == "__main__":
    unittest.main()
