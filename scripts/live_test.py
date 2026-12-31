#!/usr/bin/python3 -B
"""Exercise live.py on throwaway directories. Run: /usr/bin/python3 -B scripts/live_test.py"""
import contextlib
import hashlib
import io
import pathlib
import tempfile
import unittest
from unittest import mock

import live


class LiveTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = pathlib.Path(directory.name)
        self.app = self.make("installed/Squirrel.app", "old")
        self.restarts = []
        resolve = mock.patch.object(live, "full_commit", lambda commit: commit[0] * 40)
        resolve.start()
        self.addCleanup(resolve.stop)
        self.live = live.Live(self.app, self.root / "state", lambda: self.restarts.append(self.text()))

    def make(self, name, text):
        app = self.root / name
        (app / "Contents/MacOS").mkdir(parents=True)
        (app / "Contents/MacOS/Squirrel").write_text(text)
        (app / "Contents/Info.plist").write_text("plist")
        (app / "Contents/Current").symlink_to("MacOS")
        return app

    def text(self):
        return (self.app / "Contents/MacOS/Squirrel").read_text()

    def install(self, text, label):
        source = self.make(f"build-{label}/Squirrel.app", text)
        self.live.swap(source / "Contents", "install", {"label": label, "commit": label * 7})

    def command(self, *args):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            code = live.main(list(args), self.live)
        return code, out.getvalue()

    def test_install_then_rollback_and_forward_again(self):
        self.assertEqual(0, self.command("record", "--label", "a", "--commit", "aaaaaaa")[0])
        self.install("new", "b")
        self.assertEqual("new", self.text())
        self.command("rollback")
        self.assertEqual(("old", "a"), (self.text(), self.live.current()[0]["label"]))
        self.command("rollback")
        self.assertEqual(("new", "b"), (self.text(), self.live.current()[0]["label"]))
        self.assertEqual(["new", "old", "new"], self.restarts)
        self.assertEqual(["Contents"], [p.name for p in self.app.iterdir()])

    def test_failed_swap_puts_the_old_app_back(self):
        with mock.patch.object(self.live, "append", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                self.install("new", "b")
        self.assertEqual("old", self.text())
        self.assertEqual(["Contents"], [p.name for p in self.app.iterdir()])
        self.assertEqual(([], []), (self.live.history(), self.restarts))

    def test_incomplete_copy_is_refused_before_the_app_changes(self):
        real = live.clone

        def damaged(source, target):
            real(source, target)
            if target.name == "Contents.new":
                (target / "Info.plist").unlink()
        with mock.patch.object(live, "clone", damaged), self.assertRaises(live.Refused):
            self.install("new", "b")
        self.assertEqual("old", self.text())
        self.assertEqual(["Contents"], [p.name for p in self.app.iterdir()])

    def test_leftovers_of_an_interrupted_swap_are_not_overwritten(self):
        (self.app / "Contents.old").mkdir()
        with self.assertRaises(live.Refused):
            self.install("new", "b")
        self.assertEqual("old", self.text())
        self.assertTrue((self.app / "Contents.old").is_dir())

    def test_status_reports_drift_and_install_refuses_it(self):
        self.assertEqual(1, self.command("status")[0])
        self.command("record", "--label", "a", "--commit", "aaaaaaa")
        self.assertEqual(0, self.command("status")[0])
        (self.app / "Contents/MacOS/Squirrel").write_text("edited by hand")
        code, text = self.command("status")
        self.assertEqual(1, code)
        self.assertIn("DIFFER", text)
        with self.assertRaisesRegex(live.Refused, "differ from the record"):
            self.command("install", "aaaaaaa", "--label", "b")

    def test_check_installs_nothing(self):
        build = self.make("build/Squirrel.app", "new")
        with mock.patch.object(live, "fetch", return_value=build), \
                mock.patch.object(live, "kept_data_differences", return_value=[]), \
                mock.patch.object(live, "assemble", return_value=build):
            self.assertEqual(0, self.command("install", "bbb", "--label", "b", "--check")[0])
            self.assertEqual(("old", []), (self.text(), self.live.history()))
            self.assertEqual(0, self.command("install", "bbb", "--label", "b")[0])
        self.assertEqual("new", self.text())

    def test_download_is_verified_and_reused(self):
        cache, calls = self.root / "download", []

        def gh(body):
            def fake(args, stdout, stderr):
                calls.append(args)
                stdout.write(body)
                return mock.Mock(returncode=0)
            return mock.patch.object(live.subprocess, "run", fake)
        artifact = {"id": 1, "size_in_bytes": 7,
                    "digest": "sha256:" + hashlib.sha256(b"package").hexdigest()}
        with contextlib.redirect_stderr(io.StringIO()):
            with gh(b"tampered"), self.assertRaisesRegex(live.Refused, "digest"):
                live.download(artifact, cache)
            with gh(b"package"):
                archive = live.download(artifact, cache)
                self.assertEqual(archive, live.download(artifact, cache))
        self.assertEqual((b"package", 2), (archive.read_bytes(), len(calls)))

    def test_label_names_one_build(self):
        record = ("record", "--label", "a", "--commit")
        self.command(*record, "aaaaaaa")
        # A short and a full hash are the same commit, and a missing plugin commit can be added.
        self.command(*record, "a" * 40, "--plugin-commit", "c" * 40)
        with self.assertRaisesRegex(live.Refused, "another build"):
            self.command(*record, "bbbbbbb")
        with self.assertRaisesRegex(live.Refused, "another build"):
            self.command("install", "bbbbbbb", "--label", "a")
        with self.assertRaisesRegex(live.Refused, "full commit hash"):
            self.command(*record, "aaaaaaa", "--plugin-commit", "ccccccc")
        (self.app / "Contents/MacOS/Squirrel").write_text("edited by hand")
        with self.assertRaisesRegex(live.Refused, "another build"):
            self.command(*record, "aaaaaaa")
        self.assertEqual(2, len(self.live.history()))

    def test_differences_in_kept_data_are_listed(self):
        build = self.make("build/Squirrel.app", "new")
        for app, text in ((self.app, "old"), (build, "new")):
            data = app / "Contents/SharedSupport"
            (data / "build").mkdir(parents=True)
            (data / "build/x.bin").write_text(text)
            (data / "squirrel.yaml").write_text(text)
            (data / "same.yaml").write_text("same")
        (build / "Contents/SharedSupport/added.yaml").write_text("new")
        self.assertEqual(["added.yaml", "squirrel.yaml"], live.kept_data_differences(build, self.app))

    def restart_with(self, *polls):
        """Run the real restart; each poll lists the process IDs that pgrep would report."""
        answers, commands = list(polls), []

        def fake(args, **_):
            commands.append(pathlib.Path(args[0]).name)
            pids = answers.pop(0) if commands[-1] == "pgrep" and len(answers) > 1 else answers[0]
            return mock.Mock(stdout=pids, returncode=0)
        with mock.patch.object(live.subprocess, "run", fake), mock.patch.object(live.time, "sleep"):
            live.Live(self.app, self.root / "state").restart()
        return commands

    def test_restart_accepts_a_process_that_macos_started(self):
        self.assertNotIn("open", self.restart_with("1", "1", "2"))

    def test_restart_starts_the_app_and_reports_a_stuck_process(self):
        self.assertIn("open", self.restart_with("1", "", "", "2"))
        with self.assertRaisesRegex(live.Refused, "still running"):
            self.restart_with("1")

    def test_rollback_needs_a_backup(self):
        with self.assertRaises(live.Refused):
            self.live.rollback()
        self.command("record", "--label", "a", "--commit", "aaaaaaa")
        with self.assertRaises(live.Refused):
            self.live.rollback()

    def test_recorded_backup_can_be_restored(self):
        backup = self.make("saved/Squirrel.app", "older") / "Contents"
        self.command("record", "--label", "a", "--commit", "aaaaaaa", "--backup", str(backup))
        self.command("rollback")
        self.assertEqual(("older", "unrecorded"), (self.text(), self.live.current()[0]["label"]))
        self.assertTrue(backup.is_dir())

    def test_two_deployments_cannot_overlap(self):
        other = live.Live(self.app, self.root / "state", lambda: None)
        with self.live.locked(), self.assertRaises(live.Refused), other.locked():
            pass

    def test_tree_hash_sees_links_and_modes(self):
        binary = self.app / "Contents/MacOS/Squirrel"
        before = live.tree_hash(self.app)
        binary.chmod(0o755)
        self.assertNotEqual(before, live.tree_hash(self.app))
        binary.chmod(0o644)
        self.assertEqual(before, live.tree_hash(self.app))
        (self.app / "Contents/Current").unlink()
        (self.app / "Contents/Current").symlink_to("Resources")
        self.assertNotEqual(before, live.tree_hash(self.app))


if __name__ == "__main__":
    unittest.main()
