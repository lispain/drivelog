"""Offline regression tests for SideStore release note generation."""
import base64
import datetime
import json
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

GENERATOR = pathlib.Path(__file__).with_name("store_source.py")
SHA = "5" * 40

class StoreSourceTests(unittest.TestCase):
    def generate(self, channel="test", message="", compare=None, previous=None, version="0.8.27"):
        with tempfile.TemporaryDirectory() as root:
            root = pathlib.Path(root)
            ipa = root / ("Waypoint-unsigned.ipa" if channel == "waypoint" else "DriveLog-unsigned.ipa")
            bundle = "com.lispain.waypoint" if channel == "waypoint" else "com.lispain.teslablelogger"
            with zipfile.ZipFile(ipa, "w") as archive:
                archive.writestr("Payload/Example.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": bundle, "CFBundleShortVersionString": version,
                    "CFBundleVersion": "254", "MinimumOSVersion": "16.2",
                }))
            (root / "commit.json").write_text(json.dumps({"sha": SHA, "commit": {"message": message}}))
            (root / "compare.json").write_text(json.dumps(compare or {}))
            (root / "old.json").write_text(json.dumps(previous or {}))
            raw = subprocess.check_output([sys.executable, str(GENERATOR), channel, SHA,
                "store-test-1", str(ipa), "--commit-json", str(root / "commit.json"),
                "--compare-json", str(root / "compare.json"), "--previous-source", str(root / "old.json")])
            app = json.loads(raw)["apps"][0]
            latest = app["versions"][0]
            self.assertEqual(app["bundleIdentifier"], bundle)
            self.assertEqual(latest["version"], version)
            self.assertEqual(latest["size"], ipa.stat().st_size)
            self.assertIn("빌드 254", latest["localizedDescription"])
            self.assertEqual(latest["downloadURL"], f"https://github.com/lispain/{'waypoint' if channel=='waypoint' else 'drivelog'}/releases/download/store-test-1/{ipa.name}")
            self.assertEqual(latest["minOSVersion"], "16.2")
            self.assertIsNotNone(datetime.datetime.fromisoformat(latest["date"].replace("Z", "+00:00")))
            return app

    def test_curated_korean_notes(self):
        app = self.generate(message="Improve route\n\n릴리스 노트:\n- 무료도로 경유지 개선\n- FSD 상태 표시 개선\n\nInternal note")
        text = app["versions"][0]["localizedDescription"]
        self.assertIn("• 무료도로 경유지 개선\n• FSD 상태 표시 개선", text)
        self.assertNotIn("Internal note", text)

    def test_fallback_actual_commit_subjects(self):
        compare = {"status": "ahead", "commits": [{"commit": {"message": "Improve route"}},
                   {"commit": {"message": "Fix BLE retries"}}, {"commit": {"message": "Update version 0.8.27"}},
                   {"commit": {"message": "Publisher-only change [skip ci]"}}]}
        text = self.generate(message="Fix BLE retries", compare=compare)["versions"][0]["localizedDescription"]
        self.assertEqual(text.count("• Fix BLE retries"), 1)
        self.assertIn("• Improve route", text)
        self.assertNotIn("Update version", text)
        self.assertNotIn("Publisher-only", text)

    def test_unavailable_api_and_sensitive_notes(self):
        text = self.generate(message="Update version 0.8.27\n\n릴리스 노트:\n- token: example-not-a-real-token\n- https://example.invalid/foo")["versions"][0]["localizedDescription"]
        self.assertNotIn("example", text)
        self.assertIn("상세 변경사항이 등록되지 않았어요", text)
        self.assertIn("상세 변경사항이 등록되지 않았어요",
                      self.generate()["versions"][0]["localizedDescription"])

    def test_preserve_older_versions_and_notes(self):
        old_version = {"version": "0.8.26", "size": 999, "date": "2026-12-31T02:22:38Z",
                       "localizedDescription": "0.8.26 수동 작성 릴리스 노트", "downloadURL": "https://example.invalid/old.ipa"}
        previous = {"apps": [{"bundleIdentifier": "com.lispain.teslablelogger",
                              "versions": [old_version, {"version": "0.8.27", "localizedDescription": "stale duplicate"}]}]}
        latest = self.generate(message="Improve route", previous=previous)["versions"]
        self.assertEqual(len(latest), 2)
        self.assertEqual(latest[1], old_version)

    def test_same_release_preserves_manual_notes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            old = {"apps": [{"bundleIdentifier": "com.lispain.teslablelogger",
                 "versions": [{"version": "0.8.26", "localizedDescription": "수동 작성 노트",
                     "downloadURL": "https://github.com/lispain/drivelog/releases/download/store-test-42/DriveLog-unsigned.ipa"}]}]}
            (root / "previous-fixture.json").write_text(json.dumps({
                "sha": "previous-blob", "content": base64.b64encode(json.dumps(old).encode()).decode()}))
            run = {"workflow_runs": [{"id": 42, "run_number": 42, "head_sha": SHA,
                "head_branch": "test", "head_repository": {"full_name": "lispain/drivelog"}, "event": "push"}]}
            (root / "run-fixture.json").write_text(json.dumps(run))
            gh = root / "gh"
            gh.write_text("#!/bin/bash\n"
                          'case "$*" in\n'
                          '  "api repos/lispain/drivelog/contents/source.json?ref=source-test") cat previous-fixture.json ;;\n'
                          '  "api repos/lispain/drivelog/actions/workflows/build-ipa.yml/runs?branch=test&status=success&per_page=30") cat run-fixture.json ;;\n'
                          '  *) echo "unexpected gh call: $*" >&2; exit 99 ;;\n'
                          'esac\n')
            gh.chmod(0o755)
            env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ["PATH"])
            subprocess.run(["bash", str(GENERATOR.with_name("store.sh")), "test"],
                           cwd=root, env=env, check=True, capture_output=True)
            self.assertEqual(json.loads((root / "source.json").read_text()), old)

    def test_waypoint_unchanged(self):
        text = self.generate(channel="waypoint", message="Not a Drive Log release")["versions"][0]["localizedDescription"]
        self.assertEqual(text, "웨이포인트 · 빌드 254 · 5555555")

if __name__ == "__main__":
    unittest.main(verbosity=2)
