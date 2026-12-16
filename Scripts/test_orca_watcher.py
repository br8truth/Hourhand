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

    def test_conversational_oauth_chat_produces_generic_client_ready_summary(self):
        snippets = [
            'We\'d use OAuth 2.0 "machine to machine" sign-in',
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertEqual(out, "Develop Portal Create-Quote Page — Authentication & OAuth")
        self.assertNotIn("We'd", out)
        self.assertNotIn('"', out)
        self.assertNotIn("machine to machine", out.lower())
        self.assertNotIn("sign-in", out.lower())
        self.assertLessEqual(len(out), 90)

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
        self.assertEqual(out, "Develop Portal Create-Quote Page — Quote Builder & Line Items")
        self.assertNotIn("Sure", out)
        self.assertNotIn("tax.ts", out)
        self.assertLessEqual(len(out), 90)

    def test_portal_combines_two_distinct_topics(self):
        snippets = [
            {"kind": "pr_title", "text": "Add PDF export preview"},
            {"kind": "task_title", "text": "Added customer selector"},
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertEqual(out, "Develop Portal Create-Quote Page — PDF Export & Customer Lookup")
        self.assertLessEqual(len(out), 90)

        ui_quote_snippets = [
            {"kind": "task_title", "text": "Quote line-item pricing table"},
            {"kind": "task_title", "text": "Responsive modal layout and CSS styling"},
        ]
        ui_out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            ui_quote_snippets,
        )
        self.assertEqual(ui_out, "Develop Portal Create-Quote Page — Quote Builder & UI Polish")
        self.assertLessEqual(len(ui_out), 90)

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
        self.assertEqual(out, "Develop Portal Create-Quote Page — Quote Builder & Line Items")

    def test_never_leaks_markdown_code_urls_ids_paths_or_pronouns(self):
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
        self.assertEqual(out, "Develop Portal Create-Quote Page — Quote Builder & Line Items")
        self.assertNotIn("```", out)
        self.assertNotIn("https://", out)
        self.assertNotIn("orca_session_id", out)
        self.assertNotIn("task_8463c9c51af5", out)
        self.assertNotIn("QuoteForm.tsx", out)
        self.assertNotIn("Here's", out)
        self.assertLessEqual(len(out), 90)

    def test_fallback_when_no_meaningful_or_unmatched_snippets(self):
        for noisy in (
            [],
            None,
            ["Home", "Sure!", "ok", "thanks", "LGTM", "Just put it in main."],
            ["I checked with them and we should revisit that tomorrow."],
            ["We'd probably want to double-check that before moving forward."],
            [{"kind": "branch", "text": "refs/heads/main"}],
            ["You are working inside Orca, a multi-agent IDE."],
        ):
            out = self.mod.summarize_session_work(
                "Develop Portal Create-Quote Page",
                "ACME PORTAL",
                noisy,
            )
            self.assertEqual(out, "Develop Portal Create-Quote Page")

    def test_length_cap_preserves_clean_task_name_when_budget_tight(self):
        snippets = [
            "Implement comprehensive multi-currency quote discount tiers with automated approval routing and customer email notifications",
        ]
        out = self.mod.summarize_session_work(
            "Develop Portal Create-Quote Page",
            "ACME PORTAL",
            snippets,
        )
        self.assertLessEqual(len(out), 90)
        self.assertTrue(out.startswith("Develop Portal Create-Quote Page — "))
        self.assertNotIn("multi-currency", out)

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
                "id": "r-ls",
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
            self.assertEqual(summary, "Develop Portal Create-Quote Page — Quote Builder & Line Items")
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
                        "id": "r-ls",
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
                                "repo": "portal-ui-sales",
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
                    "r-ls": {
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
            self.assertEqual(note_val, "Develop Portal Create-Quote Page — Customer Lookup & PDF Export")
            self.assertFalse(state["rules"]["r-ls"]["tracking"])
            self.assertEqual(state["rules"]["r-ls"]["sessionSnippets"], [])
        finally:
            self.mod.run_cmd = orig_run_cmd

    def test_idle_waiting_done_stopped_portal_states_never_active(self):
        for inactive_state in ("idle", "waiting", "ready", "done", "stopped", "inactive", "completed", "paused"):
            wt = {
                "bot": "ACME PORTAL",
                "repo": "Bots",
                "displayName": "ACME PORTAL",
                "status": inactive_state,
                "agents": [{
                    "state": inactive_state,
                    "mainAgent": {"state": inactive_state},
                    "activity": {"status": inactive_state},
                }],
            }
            self.assertFalse(
                self.mod.is_worktree_working(wt),
                f"Expected state '{inactive_state}' to be inactive",
            )

        # Stale worktree status="working" must NOT override done/idle/waiting agents
        stale_wt = {
            "bot": "ACME PORTAL",
            "repo": "Bots",
            "displayName": "ACME PORTAL",
            "status": "working",
            "agents": [{
                "state": "done",
                "mainAgent": {"state": "done"},
                "activity": {"status": "done"},
            }],
        }
        self.assertFalse(self.mod.is_worktree_working(stale_wt))

        # Stale activity.status="working" must NOT override explicit agent state="idle"/"waiting"/"done"
        stale_activity_wt = {
            "bot": "ACME PORTAL",
            "repo": "Bots",
            "displayName": "ACME PORTAL",
            "status": "working",
            "agents": [{
                "state": "waiting",
                "mainAgent": {"state": "waiting"},
                "activity": {"status": "working"},
            }],
        }
        self.assertFalse(self.mod.is_worktree_working(stale_activity_wt))

        # Interrupted agent must NOT count as active
        interrupted_wt = {
            "bot": "ACME PORTAL",
            "repo": "Bots",
            "displayName": "ACME PORTAL",
            "status": "working",
            "agents": [{
                "state": "working",
                "interrupted": True,
            }],
        }
        self.assertFalse(self.mod.is_worktree_working(interrupted_wt))

        # Genuinely active states MUST count as active
        for active_state in ("working", "running", "streaming"):
            active_wt = {
                "bot": "ACME PORTAL",
                "repo": "Bots",
                "displayName": "ACME PORTAL",
                "status": "inactive",
                "agents": [{
                    "state": active_state,
                    "mainAgent": {"state": active_state},
                    "activity": {"status": active_state},
                }],
            }
            self.assertTrue(
                self.mod.is_worktree_working(active_wt),
                f"Expected state '{active_state}' to be active",
            )

    def test_portal_default_45s_grace_prompts_stop_and_trims_idle(self):
        orig_run_cmd = self.mod.run_cmd
        stop_calls = []
        now_ts = time.time()
        try:
            def fake_run_cmd(cmd, timeout=15):
                if "rules" in cmd:
                    # Omit idleGraceSeconds to verify default is 45s (not 300s)
                    return 0, json.dumps([{
                        "id": "r-agent-45",
                        "name": "Auto · ACME PORTAL",
                        "botPattern": "ACME PORTAL",
                        "worktreePattern": "",
                        "includeSpawnedWorkers": True,
                        "clientName": "Acme",
                        "taskName": "Develop Portal Create-Quote Page",
                        "roundingMinutes": 15,
                        "isEnabled": True,
                    }]), ""
                if "status" in cmd:
                    return 0, json.dumps({
                        "activeTimers": [{
                            "entryId": "entry-99",
                            "isAutoTracked": True,
                            "source": "ACME PORTAL",
                            "clientName": "Acme",
                            "taskName": "Develop Portal Create-Quote Page",
                        }]
                    }), ""
                if "worktree" in cmd:
                    return 0, json.dumps({
                        "result": {
                            "worktrees": [{
                                "bot": "ACME PORTAL",
                                "repo": "Bots",
                                "displayName": "ACME PORTAL",
                                "status": "working",  # stale worktree status
                                "agents": [{
                                    "state": "done",
                                    "mainAgent": {"state": "done"},
                                    "activity": {"status": "done"},
                                }],
                            }]
                        }
                    }), ""
                if "bot" in cmd and "chats" in cmd:
                    return 0, json.dumps({"result": {"bot": "ACME PORTAL", "chats": []}}), ""
                if "stop" in cmd:
                    stop_calls.append(cmd)
                    return 0, "STOPPED entry-99", ""
                return 0, "", ""

            self.mod.run_cmd = fake_run_cmd
            self.mod._RUNTIME_STATE["lastPollMono"] = None
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()

            state = {
                "lastPollTs": now_ts - 15,
                "rules": {
                    "r-agent-45": {
                        "tracking": True,
                        "idleSince": now_ts - 48,
                        "lastWorkingAt": now_ts - 48,
                        "activeSourceKey": "ACME PORTAL",
                        "activeEntryId": "entry-99",
                        "sessionStartedAt": now_ts - 300,
                        "sessionSnippets": [],
                    }
                },
                "recentEvents": [],
            }
            self.mod.poll_once(state)
            self.assertEqual(len(stop_calls), 1)
            cmd = stop_calls[0]
            self.assertIn("--trim-idle-seconds", cmd)
            trim_val = int(cmd[cmd.index("--trim-idle-seconds") + 1])
            self.assertGreaterEqual(trim_val, 45)
            self.assertLessEqual(trim_val, 52)
            self.assertFalse(state["rules"]["r-agent-45"]["tracking"])
            self.assertIn("48s idle", state["recentEvents"][0]["detail"])
        finally:
            self.mod.run_cmd = orig_run_cmd

    def test_auto_start_omits_rounding_when_matching_client_default(self):
        orig_run_cmd = self.mod.run_cmd
        start_calls = []
        try:
            def run_for_rule(rule_rounding, client_rounding):
                start_calls.clear()

                def fake_run_cmd(cmd, timeout=15):
                    if "rules" in cmd:
                        return 0, json.dumps([{
                            "id": "r-round",
                            "name": "Auto · ACME PORTAL",
                            "botPattern": "ACME PORTAL",
                            "worktreePattern": "",
                            "includeSpawnedWorkers": True,
                            "clientName": "Acme",
                            "taskName": "Develop Portal",
                            "idleGraceSeconds": 45,
                            "roundingMinutes": rule_rounding,
                            "clientRoundingMinutes": client_rounding,
                            "isEnabled": True,
                        }]), ""
                    if "status" in cmd:
                        return 0, json.dumps({"activeTimers": []}), ""
                    if "worktree" in cmd:
                        return 0, json.dumps({
                            "result": {
                                "worktrees": [{
                                    "bot": "ACME PORTAL",
                                    "repo": "portal-ui-sales",
                                    "displayName": "Quote Flow",
                                    "status": "working",
                                    "agents": [{"state": "working"}],
                                }]
                            }
                        }), ""
                    if "start" in cmd:
                        start_calls.append(cmd)
                        return 0, "STARTED entry-1", ""
                    return 0, "", ""

                self.mod.run_cmd = fake_run_cmd
                self.mod._RUNTIME_STATE["lastPollMono"] = None
                self.mod._RUNTIME_STATE["idleSinceMono"].clear()
                state = {"lastPollTs": time.time() - 15, "rules": {}, "recentEvents": []}
                # Requires 2 consecutive active polls to confirm start (prevents 1-poll ghost blips)
                self.mod.poll_once(state)
                self.assertEqual(len(start_calls), 0)
                self.mod.poll_once(state)
                return list(start_calls)

            # Matching client default -> omit --rounding so entry stores nil and inherits dynamically
            matching_calls = run_for_rule(rule_rounding=5, client_rounding=5)
            self.assertEqual(len(matching_calls), 1)
            self.assertNotIn("--rounding", matching_calls[0])

            # Explicit rule override different from client default -> pass --rounding
            override_calls = run_for_rule(rule_rounding=30, client_rounding=5)
            self.assertEqual(len(override_calls), 1)
            self.assertIn("--rounding", override_calls[0])
            self.assertEqual(override_calls[0][override_calls[0].index("--rounding") + 1], "30")
            # Auto-start always passes --merge-today so same-day bot sessions merge into one entry
            self.assertIn("--merge-today", matching_calls[0])
            self.assertIn("--merge-today", override_calls[0])
        finally:
            self.mod.run_cmd = orig_run_cmd

    def test_same_day_topic_accumulation_and_midnight_reset(self):
        orig_run_cmd = self.mod.run_cmd
        orig_time = self.mod.time.time
        start_calls = []
        stop_calls = []

        # Fixed timestamps: Day 1 at 10:00 and 14:00 local, Day 2 at 09:00 local
        base_local = time.mktime((2026, 12, 15, 10, 0, 0, 0, 0, -1))
        day1_s1_start = base_local
        day1_s1_stop = base_local + 600
        day1_s2_start = base_local + 4 * 3600
        day1_s2_stop = day1_s2_start + 600
        day2_s1_start = time.mktime((2026, 12, 16, 9, 0, 0, 0, 0, -1))
        day2_s1_stop = day2_s1_start + 600

        current_now = [day1_s1_start]
        current_working = [True]
        current_active_timers = [[]]
        current_pr_title = ["Implement OAuth 2.0 machine-to-machine sign-in"]
        next_entry_id = ["entry-day1"]

        try:
            self.mod.time.time = lambda: current_now[0]

            def fake_run_cmd(cmd, timeout=15):
                if "rules" in cmd:
                    return 0, json.dumps([{
                        "id": "r-agent-merge",
                        "name": "Auto · ACME PORTAL",
                        "botPattern": "ACME PORTAL",
                        "worktreePattern": "",
                        "includeSpawnedWorkers": True,
                        "clientName": "Acme Corp",
                        "taskName": "Develop Portal Create-Quote Page",
                        "idleGraceSeconds": 45,
                        "roundingMinutes": 15,
                        "clientRoundingMinutes": 15,
                        "isEnabled": True,
                    }]), ""
                if "status" in cmd:
                    return 0, json.dumps({"activeTimers": current_active_timers[0]}), ""
                if "worktree" in cmd:
                    agent_state = "working" if current_working[0] else "done"
                    return 0, json.dumps({
                        "result": {
                            "worktrees": [{
                                "bot": "ACME PORTAL",
                                "repo": "portal-ui-sales",
                                "displayName": "Portal Work",
                                "status": agent_state,
                                "lastActivityAt": int(current_now[0] * 1000),
                                "linkedPR": {"title": current_pr_title[0]},
                                "agents": [{"state": agent_state}],
                            }]
                        }
                    }), ""
                if "bot" in cmd and "chats" in cmd:
                    return 0, json.dumps({"result": {"bot": "ACME PORTAL", "chats": []}}), ""
                if "start" in cmd:
                    start_calls.append(cmd)
                    eid = next_entry_id[0]
                    current_active_timers[0] = [{
                        "entryId": eid,
                        "isAutoTracked": True,
                        "source": "ACME PORTAL",
                        "clientName": "Acme Corp",
                        "taskName": "Develop Portal Create-Quote Page",
                    }]
                    return 0, f"STARTED {eid}  Acme Corp / Develop Portal Create-Quote Page", ""
                if "stop" in cmd:
                    stop_calls.append(cmd)
                    current_active_timers[0] = []
                    return 0, f"STOPPED {next_entry_id[0]}", ""
                return 0, "", ""

            self.mod.run_cmd = fake_run_cmd
            self.mod._RUNTIME_STATE["lastPollMono"] = None
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()

            state = {"lastPollTs": day1_s1_start - 15, "rules": {}, "recentEvents": [], "dailyTopics": {}}

            # Day 1, Session 1: Authentication work (2 consecutive active polls to confirm)
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 0)
            current_now[0] = day1_s1_start + 15
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 1)
            self.assertIn("--merge-today", start_calls[0])
            self.assertIn("--start", start_calls[0])

            # Stop Session 1 after idle grace
            current_now[0] = day1_s1_stop
            current_working[0] = False
            state["rules"]["r-agent-merge"]["idleSince"] = day1_s1_stop - 60
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()
            self.mod.poll_once(state)
            self.assertEqual(len(stop_calls), 1)
            note1 = stop_calls[0][stop_calls[0].index("--note") + 1]
            self.assertEqual(note1, "Develop Portal Create-Quote Page — Authentication & OAuth")

            # Day 1, Session 2: UI layout & CSS polish (resumes same entry, accumulates topics!)
            current_now[0] = day1_s2_start
            current_working[0] = True
            current_pr_title[0] = "Responsive modal layout and CSS styling"
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 1)
            current_now[0] = day1_s2_start + 15
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 2)
            self.assertIn("--merge-today", start_calls[1])

            # Stop Session 2 after idle grace -> combined day summary reflects BOTH Auth & UI!
            current_now[0] = day1_s2_stop
            current_working[0] = False
            state["rules"]["r-agent-merge"]["idleSince"] = day1_s2_stop - 60
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()
            self.mod.poll_once(state)
            self.assertEqual(len(stop_calls), 2)
            note2 = stop_calls[1][stop_calls[1].index("--note") + 1]
            self.assertIn("Develop Portal Create-Quote Page — ", note2)
            self.assertIn("Authentication", note2)
            self.assertIn("UI Polish", note2)
            self.assertLessEqual(len(note2), 90)
            self.assertIn("r-agent-merge:2026-12-15", state["dailyTopics"])

            # Day 2 (after midnight): PDF export work -> Day 1 topics pruned cleanly!
            next_entry_id[0] = "entry-day2"
            current_now[0] = day2_s1_start
            current_working[0] = True
            current_pr_title[0] = "Add PDF invoice export"
            self.mod.poll_once(state)
            current_now[0] = day2_s1_start + 15
            self.mod.poll_once(state)
            self.assertNotIn("r-agent-merge:2026-12-15", state["dailyTopics"])
            self.assertIn("r-agent-merge:2026-12-16", state["dailyTopics"])

            # Stop Day 2 Session 1 -> ONLY PDF export (no Day 1 leakage!)
            current_now[0] = day2_s1_stop
            current_working[0] = False
            state["rules"]["r-agent-merge"]["idleSince"] = day2_s1_stop - 60
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()
            self.mod.poll_once(state)
            self.assertEqual(len(stop_calls), 3)
            note3 = stop_calls[2][stop_calls[2].index("--note") + 1]
            self.assertEqual(note3, "Develop Portal Create-Quote Page — PDF & Document Export")
            self.assertNotIn("Authentication", note3)
            self.assertNotIn("UI Polish", note3)
        finally:
            self.mod.run_cmd = orig_run_cmd
            self.mod.time.time = orig_time

    def test_look_around_and_tidy_up_background_runs_never_create_ghost_entries(self):
        # Live-shaped Orca Look-Around and Tidy-up agents on ACME PORTAL
        look_around_agent = {
            "orcaSessionId": "5cf0ef07-6104-45aa-bd9e-7084fa657016",
            "state": "working",
            "conversationName": "Look around",
            "prompt": "Look around: find what is waiting on your owner and suggest up to 5 next steps for their Suggestions list. This run only reads.",
            "mainAgent": {"state": "working"},
            "activity": {"listed": True, "status": "working", "title": "Look around"},
        }
        tidy_up_agent = {
            "orcaSessionId": "98e56ece-68a6-43c6-899e-11ef3ef179d8",
            "state": "working",
            "conversationName": "Tidy-up",
            "prompt": "Tidy-up: tidy your memory using your chats since your last tidy-up. You have no tools in this run.",
            "mainAgent": {"state": "working"},
            "activity": {"listed": True, "status": "working", "title": "Tidy-up"},
        }
        unlisted_bg_agent = {
            "state": "working",
            "conversationName": "Home",
            "activity": {"listed": False, "status": "working", "title": "Home"},
        }
        flagged_bg_agent = {
            "state": "working",
            "background": True,
            "conversationName": "Home",
        }
        idle_home_agent = {
            "orcaSessionId": "7d46e3f1-2bcf-4295-b43f-8bbfdff6e554",
            "state": "done",
            "conversationName": "ACME PORTAL",
            "prompt": "Does REST have FULL control of Read and Write abilities on Opportunities and Quotes?",
            "mainAgent": {"state": "done"},
            "activity": {"listed": True, "status": "done", "title": "Home"},
        }

        for bg_agent in (look_around_agent, tidy_up_agent, unlisted_bg_agent, flagged_bg_agent):
            self.assertTrue(self.mod.is_background_system_agent(bg_agent))
            self.assertFalse(self.mod.is_agent_working(bg_agent))
            wt = {
                "bot": "ACME PORTAL",
                "repo": "Bots",
                "displayName": "ACME PORTAL",
                "status": "working",
                "agents": [idle_home_agent, bg_agent],
            }
            self.assertFalse(self.mod.is_worktree_working(wt))

        # Real user chat that merely mentions "look around" in prose MUST still be tracked!
        real_user_agent = {
            "orcaSessionId": "7d46e3f1-2bcf-4295-b43f-8bbfdff6e554",
            "state": "working",
            "conversationName": "ACME PORTAL",
            "prompt": "Can you look around the repo and check the REST quote endpoint?",
            "mainAgent": {"state": "working"},
            "activity": {"listed": True, "status": "working", "title": "Home"},
        }
        self.assertFalse(self.mod.is_background_system_agent(real_user_agent))
        self.assertTrue(self.mod.is_agent_working(real_user_agent))

        # End-to-end poll_once across 3 consecutive polls of a Look-Around run -> ZERO starts!
        orig_run_cmd = self.mod.run_cmd
        start_calls = []
        try:
            def fake_run_cmd(cmd, timeout=15):
                if "rules" in cmd:
                    return 0, json.dumps([{
                        "id": "r-agent-ghost",
                        "name": "Auto · ACME PORTAL",
                        "botPattern": "ACME PORTAL",
                        "worktreePattern": "",
                        "includeSpawnedWorkers": True,
                        "clientName": "Acme Corp",
                        "taskName": "Develop Portal Create-Quote Page",
                        "idleGraceSeconds": 45,
                        "roundingMinutes": 5,
                        "clientRoundingMinutes": 5,
                        "isEnabled": True,
                    }]), ""
                if "status" in cmd:
                    return 0, json.dumps({"activeTimers": []}), ""
                if "worktree" in cmd:
                    return 0, json.dumps({
                        "result": {
                            "worktrees": [{
                                "bot": "ACME PORTAL",
                                "repo": "Bots",
                                "displayName": "ACME PORTAL",
                                "status": "working",
                                "agents": [idle_home_agent, look_around_agent],
                            }]
                        }
                    }), ""
                if "start" in cmd:
                    start_calls.append(cmd)
                    return 0, "STARTED ghost-1", ""
                return 0, "", ""

            self.mod.run_cmd = fake_run_cmd
            self.mod._RUNTIME_STATE["lastPollMono"] = None
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()
            state = {"lastPollTs": time.time() - 15, "rules": {}, "recentEvents": []}
            for _ in range(3):
                self.mod.poll_once(state)
            self.assertEqual(start_calls, [])
        finally:
            self.mod.run_cmd = orig_run_cmd

    def test_single_poll_blip_ignored_and_two_polls_backdates_start_time(self):
        orig_run_cmd = self.mod.run_cmd
        orig_time = self.mod.time.time
        start_calls = []
        base_ts = time.mktime((2026, 12, 16, 10, 0, 0, 0, 0, -1))
        current_now = [base_ts]
        current_working = [True]

        try:
            self.mod.time.time = lambda: current_now[0]

            def fake_run_cmd(cmd, timeout=15):
                if "rules" in cmd:
                    return 0, json.dumps([{
                        "id": "r-debounce",
                        "name": "Auto · ACME PORTAL",
                        "botPattern": "ACME PORTAL",
                        "worktreePattern": "",
                        "includeSpawnedWorkers": True,
                        "clientName": "Acme Corp",
                        "taskName": "Develop Portal Create-Quote Page",
                        "idleGraceSeconds": 45,
                        "roundingMinutes": 5,
                        "clientRoundingMinutes": 5,
                        "isEnabled": True,
                    }]), ""
                if "status" in cmd:
                    return 0, json.dumps({"activeTimers": []}), ""
                if "worktree" in cmd:
                    st = "working" if current_working[0] else "done"
                    return 0, json.dumps({
                        "result": {
                            "worktrees": [{
                                "bot": "ACME PORTAL",
                                "repo": "Bots",
                                "displayName": "ACME PORTAL",
                                "status": st,
                                "agents": [{"state": st, "conversationName": "ACME PORTAL", "activity": {"listed": True, "status": st, "title": "Home"}}],
                            }]
                        }
                    }), ""
                if "bot" in cmd and "chats" in cmd:
                    return 0, json.dumps({"result": {"bot": "ACME PORTAL", "chats": []}}), ""
                if "start" in cmd:
                    start_calls.append(cmd)
                    return 0, "STARTED entry-real-1", ""
                return 0, "", ""

            self.mod.run_cmd = fake_run_cmd
            self.mod._RUNTIME_STATE["lastPollMono"] = None
            self.mod._RUNTIME_STATE["idleSinceMono"].clear()
            state = {"lastPollTs": base_ts - 15, "rules": {}, "recentEvents": []}

            # 1) Single-poll blip: working -> idle -> NEVER creates an entry!
            current_working[0] = True
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 0)
            self.assertEqual(state["rules"]["r-debounce"]["pendingActivePolls"], 1)

            current_now[0] = base_ts + 15
            current_working[0] = False
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 0)
            self.assertEqual(state["rules"]["r-debounce"]["pendingActivePolls"], 0)
            self.assertIsNone(state["rules"]["r-debounce"]["pendingActiveSince"])

            # 2) Pre-sleep blip + sleep gap + single post-wake poll -> NEVER combines into a start!
            current_now[0] = base_ts + 30
            current_working[0] = True
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 0)
            self.assertEqual(state["rules"]["r-debounce"]["pendingActivePolls"], 1)

            # Simulate 10-minute sleep gap (600s > sleep_gap_threshold)
            wake_ts = base_ts + 630
            current_now[0] = wake_ts
            self.mod._RUNTIME_STATE["lastPollMono"] = None
            self.mod.poll_once(state)
            # Wake poll resets pre-sleep pending and counts as poll 1, NOT poll 2
            self.assertEqual(len(start_calls), 0)
            self.assertEqual(state["rules"]["r-debounce"]["pendingActivePolls"], 1)
            self.assertEqual(state["rules"]["r-debounce"]["pendingActiveSince"], wake_ts)

            # 3) Second consecutive active poll 15s later -> confirms start AND backdates --start to wake_ts!
            current_now[0] = wake_ts + 15
            self.mod.poll_once(state)
            self.assertEqual(len(start_calls), 1)
            cmd = start_calls[0]
            self.assertIn("--start", cmd)
            passed_start = cmd[cmd.index("--start") + 1]
            self.assertEqual(passed_start, self.mod.format_iso_utc(wake_ts))
            self.assertTrue(state["rules"]["r-debounce"]["tracking"])
            self.assertEqual(state["rules"]["r-debounce"]["sessionStartedAt"], wake_ts)
        finally:
            self.mod.run_cmd = orig_run_cmd
            self.mod.time.time = orig_time


if __name__ == "__main__":
    unittest.main()
