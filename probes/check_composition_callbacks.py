"""Exercise two real IMK controllers in an isolated macOS test process."""
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def check(work):
    # Reuse only the invented test dictionary. No collector or socket.
    fixture = runpy.run_path(str(ROOT / "scripts/check-input-archive-frontend.py"))
    shared, user, log = (work / name for name in ("shared", "user", "log"))
    fixture["write_schema"](str(shared), str(user), "")
    with (shared / "default.yaml").open("a") as defaults:
        defaults.write("ascii_composer:\n  switch_key:\n    Shift_L: noop\n")
    with (user / "squirrel.yaml").open("a") as config:
        config.write("status_icon:\n  show: false\nshow_notifications_when: never\n")
    log.mkdir()
    bundle = work / "Probe.app/Contents"
    binary = bundle / "MacOS/probe"
    binary.parent.mkdir(parents=True)
    (bundle / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.rime.composition-probe", "CFBundleExecutable": "probe",
        "CFBundleVersion": "1", "CFBundlePackageType": "APPL", "LSUIElement": True,
    }))
    shutil.copy2(ROOT / "lib/librime.1.dylib", work)
    sources = sorted(path for path in (ROOT / "sources").glob("*.swift") if path.name != "Main.swift")
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-enable-bare-slash-regex",
        "-whole-module-optimization", "-module-cache-path", os.environ.get("SWIFT_MODULE_CACHE_PATH", work / "cache"),
        "-import-objc-header", "sources/Squirrel-Bridging-Header.h", "-I", "librime/src", "-I", "librime/include",
        "-L", work, "-lrime.1", "-Xlinker", "-rpath", "-Xlinker", work,
        "-framework", "AppKit", "-framework", "InputMethodKit", "-framework", "Carbon",
        "-framework", "UserNotifications", "-framework", "CoreGraphics",
        *sources, "probes/input_archive_frontend_harness.swift", "-o", binary,
    ], cwd=ROOT, check=True)
    report = work / "report.json"
    result = subprocess.run([
        binary, "--shared", shared, "--user", user, "--log", log,
        "--scenario", "composition-callbacks", "--report", report,
    ], cwd=work, env={"HOME": str(work), "TMPDIR": str(work), "PATH": "/usr/bin:/bin"},
        timeout=90)
    if report.is_file():
        failures = json.loads(report.read_text())["failures"]
        if failures:
            raise RuntimeError("\n".join(failures))
    result.check_returncode()
    if not report.is_file():
        raise RuntimeError("controller checks did not produce a report")
    print("Composition callback checks passed")


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory).resolve())
