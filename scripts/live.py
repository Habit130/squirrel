#!/usr/bin/python3 -B
"""Install, record and roll back the Squirrel app on this Mac.

  live.py status
  live.py install <commit> --label 1.1.2-h1 [--plugin DYLIB --plugin-commit SHA] [--check]
  live.py rollback
  live.py record --label LABEL --commit SHA [--plugin-commit SHA] [--backup CONTENTS]

`install` takes the package that CI built for a master commit. It keeps the installed engine, the
other librime plugins and SharedSupport (schemas, defaults, dictionaries), because a local extension can be bound to one engine
build. The llm-rerank plugin stays too, unless --plugin replaces it. User data is never touched.
See docs/development.md.
"""
import argparse
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

REPO = "Habit130/squirrel"
APP = pathlib.Path("/Library/Input Methods/Squirrel.app")
STATE = pathlib.Path.home() / "Library/Application Support/Squirrel/Releases"
PLUGIN = "Frameworks/rime-plugins/librime-llm-rerank.dylib"
KEPT = ("Frameworks/librime.1.dylib", "Frameworks/rime-plugins", "SharedSupport",
        "MacOS/rime_deployer", "MacOS/rime_dict_manager")


class Refused(Exception):
    """The request can't be carried out; the installed app is unchanged unless the text says so."""


def run(*args, **kwargs):
    done = subprocess.run([str(a) for a in args], capture_output=True, text=True, **kwargs)
    if done.returncode:
        raise Refused(f"{pathlib.Path(str(args[0])).name} failed: {done.stderr.strip()[-400:]}")
    return done.stdout


def clone(source, target):
    run("/bin/cp", "-cRp", source, target)


def tree_hash(root):
    """Identify a directory by its paths, contents, link targets and executable bits."""
    total = hashlib.sha256()
    for path in sorted(pathlib.Path(root).rglob("*")):
        name = str(path.relative_to(root))
        if path.is_symlink():
            entry = ("link", name, os.readlink(path))
        elif path.is_file():
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            entry = ("file", name, digest, bool(path.stat().st_mode & 0o100))
        else:
            entry = ("dir", name)
        total.update(json.dumps(entry).encode() + b"\n")
    return total.hexdigest()


def full_commit(commit):
    """Resolve a commit that is already on origin/master."""
    here = pathlib.Path(__file__).resolve().parent
    run("git", "-C", here, "fetch", "--quiet", "origin", "master")
    sha = run("git", "-C", here, "rev-parse", "--verify", f"{commit}^{{commit}}").strip()
    try:
        run("git", "-C", here, "merge-base", "--is-ancestor", sha, "origin/master")
    except Refused:
        raise Refused(f"{sha[:7]} is not on origin/master") from None
    return sha


def download(artifact, cache):
    """Return the verified package, downloading it only when the cache doesn't hold it."""
    wanted = artifact["digest"].split(":", 1)[1]
    archive = cache / f"{wanted}.zip"

    def intact(path):
        return path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == wanted
    if intact(archive):
        return archive
    print(f"downloading {artifact['size_in_bytes'] // 1000000} MB from GitHub ...", file=sys.stderr)
    shutil.rmtree(cache, ignore_errors=True)
    cache.mkdir(mode=0o700, parents=True)
    partial = cache / "partial"
    with partial.open("wb") as out:
        done = subprocess.run(["gh", "api", f"repos/{REPO}/actions/artifacts/{artifact['id']}/zip"],
                              stdout=out, stderr=subprocess.PIPE)
    if done.returncode:
        raise Refused("the CI package could not be downloaded")
    if not intact(partial):
        raise Refused("the CI package does not match its published digest")
    partial.rename(archive)
    return archive


def fetch(sha, work, cache):
    """Download the CI package of a master commit and return the app inside it."""
    def api(path):
        return json.loads(run("gh", "api", f"repos/{REPO}/actions/{path}"))
    runs = [r for r in api(f"runs?head_sha={sha}&event=push&per_page=100")["workflow_runs"]
            if r["name"] == "commit ci" and r["conclusion"] == "success"
            and r["head_branch"] == "master"]
    if not runs:
        raise Refused("no successful master build for this commit")
    artifacts = [a for a in api(f"runs/{runs[0]['id']}/artifacts")["artifacts"] if not a["expired"]]
    if len(artifacts) != 1 or not str(artifacts[0].get("digest")).startswith("sha256:"):
        raise Refused("the CI package is missing, expired or has no digest")
    archive = download(artifacts[0], cache)
    with zipfile.ZipFile(archive) as package:
        names = [n for n in package.namelist() if n.endswith(".pkg")]
        if len(names) != 1:
            raise Refused("expected one installer in the CI package")
        package.extract(names[0], work / "zip")
    run("/usr/sbin/pkgutil", "--expand-full", work / "zip" / names[0], work / "pkg")
    apps = list((work / "pkg").glob("*/Payload/Squirrel.app"))
    if len(apps) != 1:
        raise Refused("expected one app in the installer")
    return apps[0]


def kept_data_differences(new_app, live_app):
    """Bundled schemas and defaults that the package would have changed."""
    new, old = (app / "Contents/SharedSupport" for app in (new_app, live_app))
    generated = {"build", "installation.yaml", "user.yaml"}
    names = {p.relative_to(root) for root in (new, old) for p in root.rglob("*") if p.is_file()}

    def content(path):
        return path.read_bytes() if path.is_file() else None
    return sorted(str(n) for n in names if n.parts[0] not in generated and content(new / n) != content(old / n))


def use_plugin(dylib, target):
    """Copy a locally built plugin, without the search paths of its build directory."""
    shutil.copyfile(dylib, target)
    os.chmod(target, 0o755)
    if "@rpath/librime.1.dylib" not in run("/usr/bin/otool", "-L", target):
        raise Refused("the plugin is not linked against librime")
    for path in re.findall(r"cmd LC_RPATH\n.*\n\s+path (.+) \(offset", run("/usr/bin/otool", "-l", target)):
        run("/usr/bin/install_name_tool", "-delete_rpath", path, target)
    run("/usr/bin/codesign", "-f", "-s", "-", target)


def assemble(new_app, live_app, plugin, work):
    """Combine the new frontend with the installed engine, sign the result and check it."""
    app = work / "Squirrel.app"
    clone(new_app, app)
    for name in KEPT:
        target = app / "Contents" / name
        if target.is_dir():
            shutil.rmtree(target)
        elif target.exists():
            target.unlink()
        clone(live_app / "Contents" / name, target)
    if plugin:
        use_plugin(plugin, app / "Contents" / PLUGIN)
    run("/usr/bin/codesign", "-f", "-s", "-", "--preserve-metadata=entitlements,flags", app)
    check(app)
    return app


def check(app):
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("SUEnableAutomaticChecks") or info.get("SUFeedURL"):
        raise Refused("this build would follow an update feed that can overwrite the fork")
    # Fails when the frontend can't load the kept engine.
    run(app / "Contents/MacOS/Squirrel", "--help", timeout=20)


class Live:
    """The installed app plus the history of what was installed."""

    def __init__(self, app=APP, state=STATE, restart=None):
        self.app, self.state = pathlib.Path(app), pathlib.Path(state)
        self.contents = self.app / "Contents"
        self.log = self.state / "history.json"
        self.restart = restart or self._restart

    @contextlib.contextmanager
    def locked(self):
        self.state.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (self.state / "lock").open("w") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Refused("another live deployment is running") from None
            yield

    def history(self):
        return json.loads(self.log.read_text()) if self.log.exists() else []

    def append(self, entry):
        temporary = self.log.with_suffix(".tmp")
        temporary.write_text(json.dumps(self.history() + [entry], indent=2, ensure_ascii=False) + "\n")
        os.replace(temporary, self.log)

    def entry(self, action, build, backup):
        now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
        return {"action": action, "at": now, "label": build.get("label"), "commit": build.get("commit"),
                "plugin_commit": build.get("plugin_commit"), "tree": tree_hash(self.contents),
                "backup": str(backup) if backup else None}

    def current(self):
        """The latest entry and whether the installed files still match it."""
        history = self.history()
        if not history:
            return None, False
        return history[-1], history[-1]["tree"] == tree_hash(self.contents)

    def refuse_reused_label(self, build, tree=None):
        """One label names one build, so records before and after it stay comparable.

        `record` knows the installed files and passes their hash, which also lets it add a plugin
        commit that was missing. `install` has no files yet and compares the plugin commit.
        """
        for entry in self.history():
            same = entry["commit"] == build["commit"] and (
                entry["tree"] == tree if tree else entry["plugin_commit"] == build["plugin_commit"])
            if entry["label"] == build["label"] and not same:
                raise Refused(f"label {build['label']} already names another build")

    def swap(self, source, action, build):
        """Replace the app's contents, keeping the old ones. Any failure puts them back."""
        wanted = tree_hash(source)
        stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
        backup = self.state / "backups" / stamp / "Contents"
        backup.parent.mkdir(mode=0o700, parents=True)
        clone(self.contents, backup)
        if tree_hash(backup) != tree_hash(self.contents):
            raise Refused("the backup does not match the installed app")
        # Only the app itself is writable without sudo, so both steps stay inside it.
        incoming, outgoing = self.app / "Contents.new", self.app / "Contents.old"
        if incoming.exists() or outgoing.exists():
            raise Refused(f"an interrupted deployment left files in {self.app}: if Contents is missing, "
                          "rename Contents.old to Contents; then remove Contents.new and Contents.old")
        try:
            clone(source, incoming)
            if tree_hash(incoming) != wanted:
                raise Refused("the copied build is incomplete")
            self.contents.rename(outgoing)
            incoming.rename(self.contents)
            self.append(self.entry(action, build, backup))
        except BaseException:
            if outgoing.exists():
                if self.contents.exists():
                    shutil.rmtree(self.contents)
                outgoing.rename(self.contents)
            shutil.rmtree(incoming, ignore_errors=True)
            raise
        shutil.rmtree(outgoing)
        self.restart()

    def rollback(self):
        history = self.history()
        if not history or not history[-1]["backup"]:
            raise Refused("there is no earlier build to return to")
        source = pathlib.Path(history[-1]["backup"])
        if not source.is_dir():
            raise Refused("the backup of the earlier build is missing")
        tree = tree_hash(source)
        known = [h for h in history if h["tree"] == tree]
        self.swap(source, "rollback", known[-1] if known else {"label": "unrecorded"})

    def _restart(self):
        """End the running input method and start the installed one."""
        binary = self.contents / "MacOS/Squirrel"

        def running():
            found = subprocess.run(["/usr/bin/pgrep", "-f", f"^{re.escape(str(binary))}$"],
                                   capture_output=True, text=True)
            return set(found.stdout.split())
        old = running()
        with contextlib.suppress(subprocess.TimeoutExpired):
            subprocess.run([str(binary), "--quit"], capture_output=True, timeout=20)
        # macOS may start the new build by itself, so wait for the old processes only.
        for _ in range(50):
            if not old & running():
                break
            time.sleep(0.1)
        else:
            raise Refused("installed, but the old process is still running: log out and in again")
        if old and not running():
            subprocess.run(["/usr/bin/open", str(self.app)], capture_output=True)
            for _ in range(50):
                if running():
                    return
                time.sleep(0.1)
            raise Refused("installed, but Squirrel did not start: switch input sources, or roll back")


def describe(entry):
    plugin = (entry["plugin_commit"] or "unknown")[:7]
    return f"{entry['label']}  frontend {(entry['commit'] or 'unknown')[:7]}  plugin {plugin}  {entry['at']}"


def main(argv=None, live=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status")
    commands.add_parser("rollback")
    install = commands.add_parser("install")
    install.add_argument("commit")
    install.add_argument("--plugin", type=pathlib.Path)
    install.add_argument("--check", action="store_true", help="prepare and check the build, install nothing")
    record = commands.add_parser("record")
    record.add_argument("--commit", required=True)
    record.add_argument("--backup", type=pathlib.Path)
    for command in (install, record):
        command.add_argument("--label", required=True)
        command.add_argument("--plugin-commit")
    options = parser.parse_args(argv)
    live = live or Live()
    if getattr(options, "plugin_commit", None) and not re.fullmatch("[0-9a-f]{40}", options.plugin_commit):
        raise Refused("--plugin-commit must be a full commit hash")

    if options.command == "status":
        entry, matches = live.current()
        if not entry:
            print("no recorded installation")
            return 1
        print(describe(entry))
        print("installed files match the record" if matches else "INSTALLED FILES DIFFER FROM THE RECORD")
        return 0 if matches else 1

    with live.locked():
        if options.command == "rollback":
            live.rollback()
        elif options.command == "record":
            backup = options.backup.resolve() if options.backup else None
            if backup and not (backup / "Info.plist").is_file():
                raise Refused("--backup must be the Contents directory of an app")
            build = {"label": options.label, "commit": full_commit(options.commit),
                     "plugin_commit": options.plugin_commit}
            entry = live.entry("record", build, backup)
            live.refuse_reused_label(build, entry["tree"])
            live.append(entry)
        else:
            if bool(options.plugin) != bool(options.plugin_commit):
                raise Refused("--plugin and --plugin-commit go together")
            entry, matches = live.current()
            if entry and not matches:
                raise Refused("the installed files differ from the record: find out why first")
            sha = full_commit(options.commit)
            plugin_commit = options.plugin_commit or (entry or {}).get("plugin_commit")
            build = {"label": options.label, "commit": sha, "plugin_commit": plugin_commit}
            live.refuse_reused_label(build)
            with tempfile.TemporaryDirectory() as directory:
                work = pathlib.Path(directory)
                package = fetch(sha, work, live.state / "download")
                for name in kept_data_differences(package, live.app):
                    print(f"kept the installed SharedSupport/{name}, the package has another version")
                app = assemble(package, live.app, options.plugin, work)
                if options.check:
                    print(f"{options.label} is ready to install; nothing was changed")
                    return 0
                live.swap(app / "Contents", "install", build)
        print(describe(live.history()[-1]))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Refused as error:
        print(f"live.py: {error}", file=sys.stderr)
        sys.exit(1)
