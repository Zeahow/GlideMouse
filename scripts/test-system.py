#!/usr/bin/env python3
"""Finite, explicitly authorized system input test. Leaves the regular app installed and stopped."""
from pathlib import Path
import argparse
import json
import re
import subprocess
import time

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "dist" / "GlideMouse.app"
parser = argparse.ArgumentParser()
parser.add_argument("--run-label", default="passive")
parser.add_argument("--interval", type=float, help="Run one finite trial instead of all three")
parser.add_argument("--test-app", type=Path, default=ROOT / "dist" / "passive-self-test-final" / "GlideMouse.app")
parser.add_argument("--release-app", type=Path, default=ROOT / "dist" / "passive-release" / "GlideMouse.app")
options = parser.parse_args()
if not re.fullmatch(r"[A-Za-z0-9_-]{1,32}", options.run_label):
    raise SystemExit("Invalid run label")
if options.interval is not None and not 0.001 <= options.interval <= 0.1:
    raise SystemExit("Test interval must be finite and between 0.001 and 0.1 seconds")
INTERVALS = (options.interval,) if options.interval is not None else (0.001, 0.007, 0.07)
LABEL = options.run_label
TEST_APP = options.test_app.resolve()
RELEASE_APP = options.release_app.resolve()
BACKUP = ROOT / "dist" / f"GlideMouse-before-system-{LABEL}.app"
TEST_BACKUP = ROOT / "dist" / f"system-tested-{LABEL}.app"


def run(arguments):
    result = subprocess.run(arguments, capture_output=True, text=True, timeout=20)
    if result.returncode:
        raise RuntimeError(f"{arguments[0]} failed: {result.stderr[:400]}")
    return result.stdout + result.stderr


def stopped():
    return subprocess.run(["pgrep", "-x", "GlideMouse"], capture_output=True).returncode == 1


def quit_app():
    if stopped():
        return
    pid = subprocess.run(["pgrep", "-x", "GlideMouse"], capture_output=True, text=True).stdout.strip()
    args = run(["ps", "-ww", "-p", pid, "-o", "args="])
    if str(APP / "Contents" / "MacOS" / "GlideMouse") not in args:
        raise RuntimeError("Another application copy is running; no quit/replacement performed")
    run(["osascript", "-e", f'tell application "{APP}" to quit'])
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if stopped():
            return
        time.sleep(0.1)
    raise RuntimeError("Normal quit did not finish; no force quit performed")


def main():
    for app in (APP, TEST_APP, RELEASE_APP):
        if not app.is_dir() or app.is_symlink():
            raise RuntimeError("Expected local generated application bundles")
    if BACKUP.exists() or TEST_BACKUP.exists():
        raise RuntimeError("Test backup already exists; refusing to overwrite")
    if not stopped():
        raise RuntimeError("App must be stopped before this test")
    match = re.search(r"designated => ([^\n]+)", run(["codesign", "-d", "-r-", str(APP)]))
    if not match:
        raise RuntimeError("Missing designated identity")
    requirement = "=" + match.group(1).strip()
    for app in (TEST_APP, RELEASE_APP):
        run(["codesign", "--verify", "--strict", "--test-requirement", requirement, str(app)])
    APP.rename(BACKUP)
    TEST_APP.rename(APP)
    outcomes = []
    try:
        for index, interval in enumerate(INTERVALS, start=1):
            output = ROOT / ".build" / f"system-{LABEL}-{index}.json"
            if output.exists():
                raise RuntimeError("A prior result exists; refusing to overwrite")
            arguments = ["open", "-n", str(APP), "--args", "--no-permission-prompt", "--settings",
                         "--self-test-output", str(output), "--self-test-interval", str(interval)]
            if index == 3:
                arguments.extend(["--snapshot", str(ROOT / ".build" / f"system-{LABEL}-preview.png")])
            run(arguments)
            deadline = time.monotonic() + 15
            while not output.exists() and time.monotonic() < deadline:
                time.sleep(0.2)
            if not output.exists():
                raise RuntimeError("Finite system test timed out")
            result = json.loads(output.read_text())
            if result.get("skipped"):
                outcomes.append({"intervalSeconds": interval, "skipped": True, "error": result.get("error")})
                print(json.dumps(outcomes[-1], ensure_ascii=False), flush=True)
                quit_app()
                break
            transmission = result.get("pointerTransmission", {})
            passed = (result.get("bothGesturesRecognized") is True
                      and result.get("atLeastOneActualSpaceSwitch") is True
                      and result.get("desktopRestored") is True
                      and result.get("pointerRestored") is True
                      and transmission.get("probeAvailable") is True
                      and transmission.get("missingEvents") == 0
                      and transmission.get("changedMovementEvents") == 0)
            outcomes.append({"intervalSeconds": interval, "systemGesturePass": passed,
                             "pointerTransmission": result.get("pointerTransmission"),
                             "error": result.get("error")})
            print(json.dumps(outcomes[-1], ensure_ascii=False), flush=True)
            if index == 3:
                # Allow the explicitly requested single view capture to finish, never screen-record.
                snapshot = ROOT / ".build" / f"system-{LABEL}-preview.png"
                deadline = time.monotonic() + 3
                while not snapshot.exists() and time.monotonic() < deadline:
                    time.sleep(0.1)
            quit_app()
    finally:
        quit_app()
        APP.rename(TEST_BACKUP)
        RELEASE_APP.rename(APP)
        print("Regular fixed-signature build installed; app stopped; no continuous input logs.", flush=True)
    with (ROOT / ".build" / f"system-{LABEL}-summary.json").open("x") as output:
        output.write(json.dumps(outcomes, indent=2) + "\n")
    if any(item.get("skipped") for item in outcomes):
        print("System input tests skipped because the session is locked; no unlock attempted.", flush=True)
        return
    if not all(item["systemGesturePass"] for item in outcomes):
        raise RuntimeError("One or more real-system gesture tests failed; see bounded results")
    print(f"All {len(INTERVALS)} real-system gesture/desktop-restoration tests passed.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("System test stopped:", str(error)[:500], flush=True)
        raise SystemExit(1)
