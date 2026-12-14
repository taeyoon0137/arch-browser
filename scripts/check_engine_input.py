#!/usr/bin/env python3
"""Run the real Chromium input check: trusted input and frame scripts in a window that is never ordered in."""
import argparse
import functools
import http.server
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]
RECORD = """<script>
  const events = [];
  for (const type of ["mousedown", "mousemove", "mouseup", "click", "contextmenu", "keydown", "keyup", "input"]) {
    document.addEventListener(type, (event) => {
      events.push({ type, trusted: event.isTrusted, target: event.target.id || "", button: event.button ?? null,
        buttons: event.buttons ?? null, key: event.key ?? null });
      document.documentElement.dataset.events = JSON.stringify(events);
    }, true);
  }
  document.addEventListener("contextmenu", (event) => event.preventDefault());
  addEventListener("load", () => { document.documentElement.dataset.ready = "1"; });
</script>"""
MAIN = """<!doctype html><title>Arch input check</title><body style="margin:0">
<input id="field" style="position:absolute;left:10px;top:10px;width:200px;height:30px">
<button id="go" style="position:absolute;left:10px;top:60px;width:120px;height:40px">Go</button>
<textarea id="area" style="position:absolute;left:10px;top:120px;width:200px;height:60px"></textarea>
<div id="editor" contenteditable style="position:absolute;left:10px;top:200px;width:200px;height:40px">plain</div>
<div id="handle" style="position:absolute;left:10px;top:260px;width:200px;height:40px;background:#ddd"></div>
<iframe id="frame" src="http://localhost:{port}/frame.html" style="position:absolute;left:300px;top:10px;width:300px;height:200px;border:0"></iframe>
""" + RECORD
FRAME = """<!doctype html><body style="margin:0">
<button id="innerGo" style="position:absolute;left:20px;top:20px;width:100px;height:40px">Inner</button>
<input id="inner" style="position:absolute;left:20px;top:80px;width:150px;height:30px">
""" + RECORD


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Arch.app",
                        help="an Arch.app built from this checkout (default: build/Arch.app)")
    parser.add_argument("--ordered", action="store_true",
                        help="order the window in, far off the screens, instead of never ordering it in")
    arguments = parser.parse_args()
    source = arguments.app.resolve() / "Contents/Frameworks"
    if not (source / "Arch Helper.app/Contents/MacOS/Arch Helper").is_file():
        parser.error("build the app with swift build and ./scripts/bundle_app.sh first")

    subprocess.run(["swift", "build", "--product", "ARCHEngineInputCheck"], cwd=ROOT, check=True)
    bin_path = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=ROOT, text=True).strip()
    with tempfile.TemporaryDirectory(prefix="arch-engine-input-") as scratch:
        root = Path(scratch)
        pages = root / "pages"
        pages.mkdir()
        handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(pages))
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        port = server.server_address[1]
        (pages / "main.html").write_text(MAIN.replace("{port}", str(port)), encoding="utf-8")
        (pages / "frame.html").write_text(FRAME, encoding="utf-8")
        threading.Thread(target=server.serve_forever, daemon=True).start()
        contents = root / "Arch.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy2(Path(bin_path) / "ARCHEngineInputCheck", contents / "MacOS/Arch")
        subprocess.run(["ditto", source, contents / "Frameworks"], check=True)
        with (contents / "Info.plist").open("wb") as file:
            plistlib.dump(dict(CFBundleExecutable="Arch", CFBundleName="Arch", CFBundlePackageType="APPL",
                               CFBundleIdentifier="xyz.taeyoon.arch.engine-input-check", LSUIElement=True), file)
        subprocess.run(["codesign", "--force", "--sign", "-", contents.parent], check=True)
        command = [contents / "MacOS/Arch", "--use-mock-keychain", "--page", f"http://127.0.0.1:{port}/main.html"]
        if arguments.ordered:
            command.append("--ordered")
        process = subprocess.Popen(command, start_new_session=True)
        try:
            status = process.wait(timeout=60)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            if isinstance(error, subprocess.TimeoutExpired):
                sys.exit("Chromium did not finish the input check within 60 seconds.")
            raise
        finally:
            server.shutdown()
        if status:
            sys.exit(f"Chromium input check exited with status {status}")


if __name__ == "__main__":
    main()
