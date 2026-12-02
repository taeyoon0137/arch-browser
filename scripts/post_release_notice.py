#!/usr/bin/env python3
# Saves the release notice for a published release (`docs/updates.md`, Release notice): the record `latest` of type `ArchRelease` in the public database of
# Arch's CloudKit container, with only the build number and version. Its save sends a silent push to each Arch whose automatic update checks are on, which
# then checks the appcast with Sparkle. The request goes to CloudKit Web Services, signed with a server-to-server key as Apple's CloudKit Web Services Reference
# describes (Accessing CloudKit Using a Server-to-Server Key): an ECDSA signature with SHA-256 of "date:base64(SHA-256 of the body):subpath", in base64.
# Usage: scripts/post_release_notice.py [--dry-run] [path/to/Arch.app]   (default build/Arch.app)
# Environment: CLOUDKIT_KEY_ID and CLOUDKIT_PRIVATE_KEY (the key's PEM text, EC P-256); CLOUDKIT_ENVIRONMENT, production by default.
# Without the key it prints a notice and exits 0. The key goes to openssl through a pipe and is never written to a file. An HTTP error or a refused record
# exits 1. --dry-run prints the request it would send, without the signature, and needs no key.
import base64
import datetime
import hashlib
import json
import os
import plistlib
import subprocess
import sys
import urllib.error
import urllib.request

CONTAINER = "iCloud.xyz.taeyoon.arch"
RECORD_TYPE = "ArchRelease"
RECORD_NAME = "latest"
HOST = "https://api.apple-cloudkit.com"


def subpath(environment):
    """The web service URL without the host, which the signature covers."""
    return f"/database/1/{CONTAINER}/{environment}/public/records/modify"


def request_body(build, version):
    """Replaces the `latest` record, or creates it, with the build number (Int64) and version (String)."""
    record = {
        "recordType": RECORD_TYPE,
        "recordName": RECORD_NAME,
        "fields": {"build": {"value": int(build)}, "version": {"value": str(version)}},
    }
    return json.dumps({"operations": [{"operationType": "forceReplace", "record": record}]}, separators=(",", ":")).encode()


def request_date(now=None):
    """The ISO 8601 date without fractional seconds, in UTC."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    return now.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def signing_message(date, body, path):
    """The message the key signs: the date, the base64 SHA-256 hash of the body, and the subpath, joined by colons."""
    return f"{date}:{base64.b64encode(hashlib.sha256(body).digest()).decode()}:{path}"


def sign(message, private_key_pem):
    """Signs the message with ECDSA and SHA-256 through openssl, which reads the key from a pipe. Returns the DER signature in base64."""
    read_end, write_end = os.pipe()
    try:
        os.write(write_end, private_key_pem.encode())
    finally:
        os.close(write_end)
    try:
        result = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f"/dev/fd/{read_end}"], input=message.encode(),
                                capture_output=True, pass_fds=(read_end,))
    finally:
        os.close(read_end)
    if result.returncode != 0 or not result.stdout:
        sys.exit("error: openssl could not sign the request with CLOUDKIT_PRIVATE_KEY")
    return base64.b64encode(result.stdout).decode()


def app_release(app):
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as file:
            info = plistlib.load(file)
    except (OSError, plistlib.InvalidFileException) as error:
        sys.exit(f"error: cannot read the Info.plist of {app}: {error}")
    build, version = info.get("CFBundleVersion", ""), info.get("CFBundleShortVersionString", "")
    if not str(build).isdigit() or not version:
        sys.exit(f"error: {app} has no numeric CFBundleVersion or no CFBundleShortVersionString")
    return build, version


def main(argv):
    dry_run = "--dry-run" in argv
    paths = [arg for arg in argv if arg != "--dry-run"]
    app = paths[0] if paths else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "Arch.app")
    environment = os.environ.get("CLOUDKIT_ENVIRONMENT", "production")
    key_id, private_key = os.environ.get("CLOUDKIT_KEY_ID", ""), os.environ.get("CLOUDKIT_PRIVATE_KEY", "")
    if not dry_run and (not key_id or not private_key):
        print("::notice::CLOUDKIT_KEY_ID or CLOUDKIT_PRIVATE_KEY is not set, so no release notice was saved; Arch finds this release at its next check.")
        return 0
    build, version = app_release(app)
    body = request_body(build, version)
    path = subpath(environment)
    date = request_date()
    if dry_run:
        print(f"POST {HOST}{path}")
        print(f"X-Apple-CloudKit-Request-ISO8601Date: {date}")
        print(f"signed message: {signing_message(date, body, path)}")
        print(body.decode())
        return 0
    request = urllib.request.Request(HOST + path, data=body, method="POST", headers={
        "Content-Type": "text/plain",
        "X-Apple-CloudKit-Request-KeyID": key_id,
        "X-Apple-CloudKit-Request-ISO8601Date": date,
        "X-Apple-CloudKit-Request-SignatureV1": sign(signing_message(date, body, path), private_key),
    })
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            reply = json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as error:
        print(f"::error::CloudKit refused the release notice with HTTP {error.code}: {error.read().decode(errors='replace')}")
        return 1
    except (urllib.error.URLError, TimeoutError) as error:
        print(f"::error::The release notice could not reach CloudKit: {error}")
        return 1
    refused = [record for record in reply.get("records", []) if "serverErrorCode" in record]
    if refused or not reply.get("records"):
        print(f"::error::CloudKit did not save the release notice: {json.dumps(refused or reply)}")
        return 1
    print(f"Saved the release notice for {version} ({build}) in the {environment} public database.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
