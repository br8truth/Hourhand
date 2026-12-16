import Foundation
import Testing
@testable import HourhandCore

@Suite("CLI & Watcher Security Tests")
struct CLISecurityTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HourhandCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hourhand-cli-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func locateCLIBinary() throws -> URL {
        let root = Self.repoRoot
        let candidates = [
            root.appendingPathComponent(".build/out/Products/Debug/hourhand-cli"),
            root.appendingPathComponent(".build/debug/hourhand-cli"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/hourhand-cli"),
            root.appendingPathComponent(".build/x86_64-apple-macosx/debug/hourhand-cli"),
        ]
        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        // Fallback: look next to current test binary
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("hourhand-cli")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        throw NSError(
            domain: "CLISecurityTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not locate built hourhand-cli binary under .build/"]
        )
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        cwd: URL? = nil
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in environment {
                merged[k] = v
            }
            proc.environment = merged
        }
        if let cwd {
            proc.currentDirectoryURL = cwd
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, stdout, stderr)
    }

    // MARK: - CLI Argument Parsing & Path Validation (Audit 2 P1-4)

    @Test("Missing value for --db, --ledger, or --backup-dir fails instead of falling back to live DB")
    func testMissingPathFlagValuesFail() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cases: [[String]] = [
            ["status", "--db"],
            ["status", "--ledger"],
            ["status", "--backup-dir"],
            ["status", "--db", "--json"],
            ["status", "--db", "--backup-now"],
            ["status", "--db="],
            ["status", "--db", ""],
            ["status", "--db", dir.path], // directory passed to file flag
            ["status", "--json=true"],
        ]

        for argv in cases {
            let res = try runProcess(executable: cli.path, arguments: argv, cwd: dir)
            #expect(res.exitCode != 0, "Expected non-zero exit for \(argv), got stdout='\(res.stdout)' stderr='\(res.stderr)'")
            #expect(!res.stderr.isEmpty, "Expected error message on stderr for \(argv)")
            // Ensure no literal '--json' or '--backup-now' file was created in cwd
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("--json").path))
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("--backup-now").path))
        }
    }

    // MARK: - Seed File Numeric Validation (Audit 2 P2-4)

    @Test("seed --file rejects negative numeric fields before mutating the database")
    func testSeedFileRejectsNegativeValues() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("test.sqlite3").path
        let badPayloads: [String] = [
            #"{"clients":[{"name":"Acme","defaultHourlyRate":-50}]}"#,
            #"{"clients":[{"name":"Acme","roundingMinutes":-15}]}"#,
            #"{"clients":[{"name":"Acme","tasks":[{"name":"Dev","hourlyRateOverride":-10}]}]}"#,
            #"{"clients":[{"name":"Acme","tasks":[{"name":"Dev"}]}],"rules":[{"name":"R1","botPattern":"bot","clientName":"Acme","taskName":"Dev","idleGraceSeconds":-5}]}"#,
            #"{"clients":[{"name":"Acme","tasks":[{"name":"Dev"}]}],"rules":[{"name":"R1","botPattern":"bot","clientName":"Acme","taskName":"Dev","roundingMinutes":-1}]}"#,
            #"{"clients":[{"name":"   "}]}"#,
        ]

        for (idx, json) in badPayloads.enumerated() {
            let seedFile = dir.appendingPathComponent("bad-\(idx).json")
            try Data(json.utf8).write(to: seedFile)
            let res = try runProcess(
                executable: cli.path,
                arguments: ["seed", "--db", dbPath, "--file", seedFile.path]
            )
            #expect(res.exitCode != 0, "Expected rejection for bad seed payload #\(idx)")
        }

        // Verify DB remained untouched (zero clients seeded)
        let store = try HourhandStore(
            databaseURL: URL(fileURLWithPath: dbPath),
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        #expect(try store.fetchClients().isEmpty)
    }

    // MARK: - Hands-Off Rule Defense-in-Depth in CLI stop (Audit 4 P0-1)

    @Test("CLI stop with --source and --task never stops a manual timer")
    func testSourceScopedStopProtectsManualTimer() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("handsoff.sqlite3").path
        let store = try HourhandStore(
            databaseURL: URL(fileURLWithPath: dbPath),
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "ClientA", colorHex: "#6366f1", defaultHourlyRate: 100, roundingMinutes: 15)
        let task = try store.ensureTask(clientId: client.id, name: "Coding")
        _ = try store.startTimer(clientId: client.id, taskId: task.id, isAuto: false, source: "manual")

        let res = try runProcess(
            executable: cli.path,
            arguments: ["stop", "--db", dbPath, "--source", "orca-bot", "--client", "ClientA", "--task", "Coding", "--trim-idle-seconds", "300"]
        )
        #expect(res.exitCode == 0)
        #expect(!res.stdout.hasPrefix("STOPPED"), "Manual timer must not be stopped by --source stop (got: \(res.stdout))")

        let active = try store.fetchActiveTimers()
        #expect(active.count == 1)
        #expect(active.first?.isAutoTracked == false)
    }

    // MARK: - add rejects end < start

    @Test("CLI add rejects end time earlier than start time")
    func testAddRejectsEndBeforeStart() throws {
        let cli = try locateCLIBinary()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("add.sqlite3").path
        let store = try HourhandStore(
            databaseURL: URL(fileURLWithPath: dbPath),
            ledgerURL: dir.appendingPathComponent("events.jsonl"),
            backupDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            isICloudBackup: false,
            autoScheduleBackup: false
        )
        let client = try store.ensureClient(name: "ClientA", colorHex: "#6366f1", defaultHourlyRate: 100, roundingMinutes: 15)
        _ = try store.ensureTask(clientId: client.id, name: "Coding")

        let res = try runProcess(
            executable: cli.path,
            arguments: [
                "add", "--db", dbPath,
                "--client", "ClientA", "--task", "Coding",
                "--start", "2026-12-15T12:00:00Z",
                "--end", "2026-12-15T11:00:00Z",
            ]
        )
        #expect(res.exitCode != 0)
    }

    // MARK: - Python Watcher Hardening Tests (Audit 2 & Audit 4)

    @Test("orca-watcher.py enforces single-instance flock, atomic 0600 writes, wake error safety, and ReDoS protection")
    func testOrcaWatcherHardening() throws {
        let watcherPath = Self.repoRoot.appendingPathComponent("Scripts/orca-watcher.py")
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pythonScript = """
        import importlib.util
        import json
        import os
        import stat
        import sys
        import time
        from pathlib import Path

        app_support = Path(sys.argv[1])
        watcher_path = Path(sys.argv[2])
        os.environ["HOURHAND_APP_SUPPORT"] = str(app_support)
        os.environ["HOURHAND_POLL_SECONDS"] = "0"  # must clamp to >= 5

        spec = importlib.util.spec_from_file_location("orca_watcher", str(watcher_path))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        # 1. POLL_INTERVAL validation
        assert mod.POLL_INTERVAL == 5, f"Expected clamped 5, got {mod.POLL_INTERVAL}"
        assert mod.parse_poll_interval("-10") == 5
        assert mod.parse_poll_interval("not-a-number") == 15
        assert mod.parse_poll_interval("30") == 30

        # 2. Single-instance flock lockfile
        fd1 = mod.acquire_instance_lock()
        assert fd1 is not None, "First lock acquisition must succeed"
        fd2 = mod.acquire_instance_lock()
        assert fd2 is None, "Second concurrent lock acquisition must fail"
        lock_mode = stat.S_IMODE(os.stat(mod.LOCK_FILE).st_mode)
        assert lock_mode == 0o600, f"Lockfile mode must be 0600, got {oct(lock_mode)}"
        dir_mode = stat.S_IMODE(os.stat(app_support).st_mode)
        assert dir_mode == 0o700, f"APP_SUPPORT mode must be 0700, got {oct(dir_mode)}"
        os.close(fd1)
        fd3 = mod.acquire_instance_lock()
        assert fd3 is not None, "Lock acquisition after close must succeed"
        os.close(fd3)

        # 3. Atomic JSON write with 0600 permissions & symlink protection
        victim = app_support / "victim.txt"
        victim.write_text("DO_NOT_OVERWRITE", encoding="utf-8")
        target = app_support / "watcher-status.json"
        os.symlink(victim, target)
        mod.save_json_atomic(target, {"ok": True})
        assert victim.read_text(encoding="utf-8") == "DO_NOT_OVERWRITE", "Symlink target must not be overwritten"
        assert not target.is_symlink(), "Target symlink should be atomically replaced"
        assert stat.S_IMODE(os.stat(target).st_mode) == 0o600

        # 4. Transient orca worktree ps error on wake must NEVER stop or trim active timers
        stop_calls = []
        def fake_run_cmd_ps_error(cmd, timeout=15):
            if "rules" in cmd:
                return 0, json.dumps([{
                    "id": "r1", "name": "BotRule", "botPattern": "mybot",
                    "worktreePattern": "", "includeSpawnedWorkers": True,
                    "clientName": "Acme", "taskName": "Dev",
                    "idleGraceSeconds": 60, "roundingMinutes": 15, "isEnabled": True
                }]), ""
            if "status" in cmd:
                return 0, json.dumps({
                    "activeTimers": [{
                        "entryId": "e1", "isAutoTracked": True, "source": "mybot",
                        "clientName": "Acme", "taskName": "Dev"
                    }]
                }), ""
            if "worktree" in cmd:
                return 1, "", "orca daemon reconnecting after wake"
            if "stop" in cmd:
                stop_calls.append(cmd)
                return 0, "STOPPED e1", ""
            return 0, "", ""

        mod.run_cmd = fake_run_cmd_ps_error
        old_ts = time.time() - 3600  # simulate 1-hour Mac sleep gap
        state = {
            "lastPollTs": old_ts,
            "rules": {
                "r1": {"tracking": True, "idleSince": None, "lastWorkingAt": old_ts, "activeSourceKey": "mybot", "activeEntryId": "e1"}
            },
            "recentEvents": [],
        }
        mod.poll_once(state)
        assert len(stop_calls) == 0, f"Transient orca error must NOT stop timers: {stop_calls}"
        assert state["rules"]["r1"]["tracking"] is True
        assert state["rules"]["r1"]["idleSince"] is None
        assert state["lastPollTs"] == old_ts, "lastPollTs must not advance on ps_error"
        status_after_err = json.loads(mod.STATUS_FILE.read_text(encoding="utf-8"))
        assert "error" in status_after_err

        # 5. Fallback stop command must NOT pass --client, --task, or --backup-now
        stop_calls.clear()
        def fake_run_cmd_idle_fallback(cmd, timeout=15):
            if "rules" in cmd:
                return 0, json.dumps([{
                    "id": "r1", "name": "BotRule", "botPattern": "mybot",
                    "worktreePattern": "", "includeSpawnedWorkers": True,
                    "clientName": "Acme", "taskName": "Dev",
                    "idleGraceSeconds": 60, "roundingMinutes": 15, "isEnabled": True
                }]), ""
            if "status" in cmd:
                return 1, "", "status timeout"  # forces fallback stop path
            if "worktree" in cmd:
                return 0, json.dumps({"result": {"worktrees": []}}), ""
            if "stop" in cmd:
                stop_calls.append(cmd)
                return 0, "STOPPED e1", ""
            return 0, "", ""

        mod.run_cmd = fake_run_cmd_idle_fallback
        mod._RUNTIME_STATE["lastPollMono"] = None
        mod._RUNTIME_STATE["idleSinceMono"].clear()
        state["rules"]["r1"]["idleSince"] = time.time() - 120
        mod.poll_once(state)
        assert len(stop_calls) == 1, f"Expected 1 fallback stop call, got {stop_calls}"
        cmd = stop_calls[0]
        assert "--source" in cmd and "mybot" in cmd
        assert "--task" not in cmd, f"Fallback stop must omit --task: {cmd}"
        assert "--client" not in cmd, f"Fallback stop must omit --client: {cmd}"
        assert "--backup-now" not in cmd, f"Watcher stop must omit --backup-now: {cmd}"

        # 6. Disabled/deleted rule stops its active auto-timer and prunes state
        stop_calls.clear()
        def fake_run_cmd_rule_disabled(cmd, timeout=15):
            if "rules" in cmd:
                return 0, "[]", ""  # rule r1 disabled/removed
            if "status" in cmd:
                return 0, json.dumps({
                    "activeTimers": [{
                        "entryId": "e9", "isAutoTracked": True, "source": "mybot",
                        "clientName": "Acme", "taskName": "Dev"
                    }]
                }), ""
            if "worktree" in cmd:
                return 0, json.dumps({"result": {"worktrees": []}}), ""
            if "stop" in cmd:
                stop_calls.append(cmd)
                return 0, "STOPPED e9", ""
            return 0, "", ""

        mod.run_cmd = fake_run_cmd_rule_disabled
        state2 = {
            "lastPollTs": time.time(),
            "rules": {
                "r1": {"tracking": True, "idleSince": None, "lastWorkingAt": time.time(), "activeSourceKey": "mybot", "activeEntryId": "e9"}
            },
            "recentEvents": [],
        }
        mod.poll_once(state2)
        assert len(stop_calls) == 1 and "--id" in stop_calls[0] and "e9" in stop_calls[0]
        assert "r1" not in state2["rules"]

        # 7. Malformed JSON from orca ps does not crash
        def fake_run_cmd_bad_json(cmd, timeout=15):
            if "rules" in cmd:
                return 0, "[]", ""
            if "status" in cmd:
                return 0, "{}", ""
            if "worktree" in cmd:
                return 0, json.dumps({"result": None}), ""
            return 0, "", ""

        mod.run_cmd = fake_run_cmd_bad_json
        mod.poll_once(state2)
        assert "error" in json.loads(mod.STATUS_FILE.read_text(encoding="utf-8"))

        # 8. safe_glob_match ReDoS resistance
        t0 = time.monotonic()
        evil_pattern = "*a" * 30 + "*b"
        assert mod.safe_glob_match("a" * 1000, evil_pattern) is False
        assert (time.monotonic() - t0) < 0.2, "safe_glob_match must not backtrack catastrophically"

        print("ALL_WATCHER_CHECKS_PASSED")
        """

        let res = try runProcess(
            executable: "/usr/bin/python3",
            arguments: ["-c", pythonScript, dir.path, watcherPath.path]
        )
        #expect(res.exitCode == 0, "Watcher Python tests failed: stdout=\(res.stdout)\nstderr=\(res.stderr)")
        #expect(res.stdout.contains("ALL_WATCHER_CHECKS_PASSED"))
    }

    // MARK: - LaunchAgent & Bundle Script Hardening Checks (Audit 2 P1-2, P1-5, P1-6, P2-3)

    @Test("bundle-app.sh passes bash syntax check and contains required hardening controls")
    func testBundleAppScriptHardening() throws {
        let scriptURL = Self.repoRoot.appendingPathComponent("Scripts/bundle-app.sh")
        let syntax = try runProcess(executable: "/bin/bash", arguments: ["-n", scriptURL.path])
        #expect(syntax.exitCode == 0, "bundle-app.sh syntax error: \(syntax.stderr)")

        let content = try String(contentsOf: scriptURL, encoding: .utf8)
        #expect(content.contains("ThrottleInterval"))
        #expect(content.contains("SuccessfulExit"))
        #expect(content.contains("\"Umask\": 63"))
        #expect(content.contains("ProcessType"))
        #expect(content.contains("LowPriorityIO"))
        #expect(content.contains("chmod 700"))
        #expect(content.contains("chmod 600"))
        #expect(content.contains("codesign --verify --deep --strict"))
        #expect(!content.contains("codesign --force --sign - \"$CLI_DEST\" || true"))
        #expect(content.contains("plistlib"))
    }
}
