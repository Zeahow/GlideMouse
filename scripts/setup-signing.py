#!/usr/bin/env python3
"""Create one local code-signing identity. Run with python3 -I; never regenerates silently."""
from pathlib import Path
import os
import re
import secrets
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
NAME = "GlideMouse Local Development"
PIN = ROOT / "Resources" / "SigningIdentity.sha1"
PUBLIC_CERTIFICATE = ROOT / "Resources" / "LocalSigningCertificate.pem"


def run(arguments, *, input_text=None):
    result = subprocess.run(arguments, input=input_text, capture_output=True, text=True)
    if result.returncode:
        # Never print full commands (the import has an ephemeral PKCS#12 password).
        raise RuntimeError(f"{Path(arguments[0]).name} failed ({result.returncode}): {result.stderr.strip()[:500]}")
    return result.stdout


def valid_identities():
    return run(["security", "find-identity", "-v", "-p", "codesigning"])


def main():
    if PIN.exists():
        fingerprint = PIN.read_text().strip().upper()
        if not re.fullmatch(r"[0-9A-F]{40}", fingerprint):
            raise RuntimeError("Existing signing pin is invalid; nothing was replaced.")
        if fingerprint not in valid_identities():
            raise RuntimeError("Pinned identity is not available/unlocked/trusted; refusing to generate another certificate.")
        print("Existing pinned code-signing identity is valid; reused without changes.")
        return
    found = subprocess.run(["security", "find-certificate", "-c", NAME], capture_output=True, text=True)
    if found.returncode == 0:
        raise RuntimeError("A certificate with this name already exists. Inspect it before pinning; no duplicate was created.")
    if PUBLIC_CERTIFICATE.exists():
        raise RuntimeError("A public certificate already exists; refusing to overwrite it.")

    keychain = run(["security", "default-keychain", "-d", "user"]).strip().strip('"')
    temporary = Path(tempfile.mkdtemp(prefix="GlideMouse-signing-"))
    os.chmod(temporary, 0o700)
    key = temporary / "private-key.pem"
    certificate = temporary / "certificate.pem"
    bundle = temporary / "identity.p12"
    try:
        run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-sha256", "-days", "3650",
             "-noenc", "-keyout", str(key), "-out", str(certificate),
             "-config", str(ROOT / "scripts" / "local-signing.cnf")])
        os.chmod(key, 0o600)
        password = secrets.token_urlsafe(32)
        run(["openssl", "pkcs12", "-export", "-inkey", str(key), "-in", str(certificate),
             "-name", NAME, "-out", str(bundle), "-passout", "stdin",
             "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES", "-macalg", "sha1"],
            input_text=password + "\n")
        os.chmod(bundle, 0o600)
        # Only the platform codesign executable receives private-key application access.
        run(["security", "import", str(bundle), "-k", keychain, "-P", password, "-T", "/usr/bin/codesign"])
        # User-level trust, restricted to code signing; NOT SSL/global certificate trust.
        run(["security", "add-trusted-cert", "-r", "trustRoot", "-p", "codeSign", "-k", keychain, str(certificate)])
        fingerprint_output = run(["openssl", "x509", "-in", str(certificate), "-noout", "-fingerprint", "-sha1"])
        fingerprint = fingerprint_output.split("=", 1)[1].strip().replace(":", "").upper()
        if not re.fullmatch(r"[0-9A-F]{40}", fingerprint) or fingerprint not in valid_identities():
            raise RuntimeError("Imported identity is not valid for code signing. The key remains in the keychain; no fallback identity was generated.")
        # Only public material enters the project; the private key lives in the keychain.
        with PUBLIC_CERTIFICATE.open("x") as output:
            output.write(certificate.read_text())
        with PIN.open("x") as output:
            output.write(fingerprint + "\n")
        print("Created and pinned one local code-signing identity (10-year certificate).")
        print("Trust is restricted to code signing. Private key is stored in the login/default keychain.")
        print("Certificate SHA-1:", fingerprint)
    finally:
        # Inspect only the known files we created before deleting private temporary material.
        for path in (key, bundle, certificate):
            if path.exists():
                if not stat.S_ISREG(path.lstat().st_mode):
                    raise RuntimeError("Unexpected temporary file type; stopped cleanup.")
                path.unlink()
        temporary.rmdir()
        print("Temporary signing files cleaned; no private keys or PKCS#12 files are in the project.")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Signing setup stopped:", str(error)[:600])
        raise SystemExit(1)
