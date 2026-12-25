#!/usr/bin/env python3
"""Verify that a changed build still satisfies the prior certificate-pinned identity."""
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent


def run(arguments):
    result = subprocess.run(arguments, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f"{arguments[0]} failed: {result.stderr.strip()[:500]}")
    return result.stdout + result.stderr


def designated(app):
    output = run(["codesign", "-d", "-r-", str(app)])
    match = re.search(r"designated => ([^\n]+)", output)
    if not match:
        raise RuntimeError("Missing designated requirement")
    return match.group(1).strip()


def code_hash(app):
    output = run(["codesign", "-d", "--verbose=4", str(app)])
    match = re.search(r"^CDHash=([0-9a-f]+)$", output, re.MULTILINE)
    if not match:
        raise RuntimeError("Missing code hash")
    return match.group(1)


def main():
    app = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "dist" / "GlideMouse.app"
    if not app.is_dir() or app.is_symlink():
        raise RuntimeError("Expected the generated application bundle")
    fingerprint = (ROOT / "Resources" / "SigningIdentity.sha1").read_text().strip()
    if not re.fullmatch(r"[0-9A-F]{40}", fingerprint):
        raise RuntimeError("Invalid certificate pin")
    requirement = designated(app)
    if "cdhash" in requirement or fingerprint.lower() not in requirement.lower():
        raise RuntimeError("App does not have the stable certificate-pinned requirement")
    with tempfile.TemporaryDirectory(prefix="signing-test-", dir=ROOT / ".build") as directory:
        root = Path(directory)
        original = root / "original.app"
        updated = root / "updated.app"
        shutil.copytree(app, original)
        shutil.copytree(app, updated)
        info = updated / "Contents" / "Info.plist"
        metadata = plistlib.loads(info.read_bytes())
        metadata["CFBundleVersion"] = str(int(metadata["CFBundleVersion"]) + 1)
        info.write_bytes(plistlib.dumps(metadata))
        run(["codesign", "--force", "--sign", fingerprint, "--identifier", "local.GlideMouse",
             "--requirements", "=designated => " + requirement, "--timestamp=none", str(updated)])
        if code_hash(original) == code_hash(updated):
            raise RuntimeError("Test update did not change the code hash")
        if designated(original) != designated(updated):
            raise RuntimeError("Designated identity changed after signing update")
        run(["codesign", "--verify", "--strict", "--test-requirement", "=" + requirement, str(original)])
        run(["codesign", "--verify", "--strict", "--test-requirement", "=" + requirement, str(updated)])
        # Both fixtures are local generated copies, never opened/executed; inspect before cleanup.
        if not all(path.is_dir() and not path.is_symlink() for path in (original, updated)):
            raise RuntimeError("Unexpected fixture type")
        print("PASS: update changed code hash but kept exactly the same designated identity.")
        print("PASS: both builds satisfy the prior certificate-pinned requirement.")
    print("Temporary test bundles cleaned. No input logs or private-key files were written.")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Signing test failed:", str(error)[:600])
        raise SystemExit(1)
