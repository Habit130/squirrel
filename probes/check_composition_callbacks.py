"""Exercise two real IMK controllers in an isolated macOS test process."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def add_reader(work, shared, libraries):
    plugins = work / "rime-plugins"
    plugins.mkdir()
    shutil.copy2(libraries / "rime-plugins/librime-llm-rerank.dylib", plugins)
    runtime = work / "Library/Application Support/Squirrel/SelectiveChoice/current"
    runtime.mkdir(parents=True)
    (runtime / "manifest.json").write_text("{}")
    (runtime / "service.py").write_bytes((ROOT / "probes/rolling_reader.py").read_bytes())
    dictionary = shared / "luna_pinyin.dict.yaml"
    dictionary.write_text(dictionary.read_text().replace("你好\tnihao", "你好\tni hao"))
    schema = shared / "luna_pinyin.schema.yaml"
    text = schema.read_text().replace("  processors:\n", "  processors:\n    - rolling_commit\n")
    text = text.replace("engine:\n", "engine:\n  filters:\n    - selective_choice\n")
    schema.write_text(text + """
switches:
  - name: zh_hans
    reset: 1
rolling_commit:
  enabled: true
selective_choice:
  enabled: true
llm_rerank:
  recording_enabled: false
  reranking_enabled: false
""")


def check(work, libraries):
    # Reuse only the invented test dictionary. No collector or socket.
    fixture = runpy.run_path(str(ROOT / "scripts/check-input-archive-frontend.py"))
    shared, user, log = (work / name for name in ("shared", "user", "log"))
    fixture["write_schema"](str(shared), str(user), "")
    # Both A and B pressed together produce a different spelling. A
    # missing release can strand B or cause the two clients to share it.
    chord = shared / "other_schema.schema.yaml"
    text = chord.read_text().replace("  processors:\n", "  processors:\n    - chord_composer\n")
    chord.write_text(text + """
chord_composer:
  alphabet: ab
  algebra:
    - xform/^a$/n/
    - xform/^b$/h/
    - xform/^ab$/i/
""")
    with (shared / "default.yaml").open("a") as defaults:
        defaults.write("ascii_composer:\n  switch_key:\n    Shift_L: noop\n")
        defaults.write("switcher:\n  hotkeys: [F4]\n")
    with (user / "squirrel.yaml").open("a") as config:
        config.write("status_icon:\n  show: false\nshow_notifications_when: never\n")
        config.write("app_options:\n  org.rime.floating:\n    no_inline: true\n")
    log.mkdir()
    bundle = work / "Probe.app/Contents"
    binary = bundle / "MacOS/probe"
    binary.parent.mkdir(parents=True)
    (bundle / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.rime.composition-probe", "CFBundleExecutable": "probe",
        "CFBundleVersion": "1", "CFBundlePackageType": "APPL", "LSUIElement": True,
    }))
    shutil.copy2((libraries or ROOT / "lib") / "librime.1.dylib", work)
    sources = sorted(path for path in (ROOT / "sources").glob("*.swift") if path.name != "Main.swift")
    if libraries:
        add_reader(work, shared, libraries)
        sources.remove(ROOT / "sources/InputSource.swift")
        sources.extend(["-D", "ROLLING_READER_PROBE", "probes/rolling_notifications.swift"])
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rolling-libraries", type=Path, help="directory with matching librime and rime-plugins")
    options = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory).resolve(), options.rolling_libraries)
