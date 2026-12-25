#!/usr/bin/env python3
"""Prepare a tagged release and upload it to the addon stores. Used by .github/workflows/release.yml.

    release.py prepare OUT [--tag vX.Y.Z]   build the zip, notes and checksum from HEAD; no network
    release.py check STORE OUT              check the token and game version; uploads nothing
    release.py upload STORE OUT             upload once, without retries

A store may have accepted a file even when the request failed. Look at its file list before repeating.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener
import uuid

ROOT = Path(__file__).resolve().parents[1]
CF_PROJECT = "1895660"
CF_FOREVER_TYPE = 88568  # CurseForge's "WoW Forever" version group
INTERFACE, PATCH = "16001", "1.60.1"
CHANNEL = "beta"
USER_AGENT = "KwikCraft-Release/1.0 (+https://github.com/postblink/KwikCraft)"


def toc_field(name):
    values = re.findall(rf"(?m)^## {name}: *(.+?)\r?$", (ROOT / "KwikCraft.toc").read_text(encoding="utf-8"))
    if len(values) != 1:
        raise ValueError(f"KwikCraft.toc needs exactly one {name}")
    return values[0]


def changelog(version):
    text = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    match = re.search(rf"(?ms)^## {re.escape(version)}\n(.*?)(?=^## |\Z)", text)
    if not match or not match.group(1).strip():
        raise ValueError(f"CHANGELOG.md has no section for {version}")
    return match.group(1).strip() + "\n"


def prepare(out, tag=None):
    version = toc_field("Version")
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError(f"Unexpected version {version}")
    if tag is not None and tag != "v" + version:
        raise ValueError(f"Tag {tag} does not match version {version} in KwikCraft.toc")
    if toc_field("Interface") != INTERFACE:
        raise ValueError("The interface changed; update INTERFACE and PATCH together")
    try:
        notes = changelog(version)
    except ValueError:
        if tag is not None:
            raise
        notes = "Test build.\n"
    out.mkdir(parents=True)
    built = subprocess.run([str(ROOT / "package.sh"), str(out.resolve())], check=True, capture_output=True, text=True)
    archive = out / f"KwikCraft-{version}.zip"
    Path(built.stdout.strip()).rename(archive)
    (out / "notes.md").write_text(notes, encoding="utf-8")
    (out / "version").write_text(version, encoding="utf-8")
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (out / "SHA256SUMS").write_text(f"{digest}  {archive.name}\n", encoding="utf-8")
    return version


def load(out):
    version = (out / "version").read_text(encoding="utf-8")
    archive = out / f"KwikCraft-{version}.zip"
    if (out / "SHA256SUMS").read_text() != f"{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive.name}\n":
        raise ValueError("The zip does not match its checksum")
    return version, archive, (out / "notes.md").read_text(encoding="utf-8")


class NoRedirect(HTTPRedirectHandler):
    """Tokens only ever go to the host named here."""

    def redirect_request(self, *_):
        return None


def send(url, headers, body=None):
    request = Request(url, data=body, headers={**headers, "User-Agent": USER_AGENT})
    with build_opener(NoRedirect()).open(request, timeout=60) as response:
        return response.read()


def curseforge_plan(version, notes, token):
    headers = {"X-Api-Token": token}
    rows = json.loads(send("https://wow.curseforge.com/api/game/versions", headers))
    ids = [row["id"] for row in rows if row.get("gameVersionTypeID") == CF_FOREVER_TYPE and row.get("name") == PATCH]
    if len(ids) != 1:
        raise ValueError(f"CurseForge does not list exactly one Forever {PATCH}")
    return f"https://wow.curseforge.com/api/projects/{CF_PROJECT}/upload-file", headers, {
        "displayName": f"KwikCraft {version}", "gameVersions": ids, "releaseType": CHANNEL,
        "changelog": notes, "changelogType": "markdown"}


def wago_plan(version, notes, token):
    project = os.environ.get("WAGO_PROJECT_ID", "")
    if not re.fullmatch(r"[A-Za-z0-9]+", project):
        raise ValueError("WAGO_PROJECT_ID is not set")
    game = json.loads(send("https://addons.wago.io/api/data/game", {}))
    if PATCH not in game.get("patches", {}).get("forever", []):
        raise ValueError(f"Wago does not list Forever {PATCH}")
    return f"https://addons.wago.io/api/projects/{project}/version", {
        "Authorization": f"Bearer {token}", "Accept": "application/json"}, {
        "label": f"KwikCraft {version}", "supported_forever_patches": [PATCH],
        "stability": CHANNEL, "changelog": notes}


STORES = {"curseforge": ("CF_API_KEY", curseforge_plan), "wago": ("WAGO_API_TOKEN", wago_plan)}


def multipart(metadata, archive):
    edge = "kwikcraft-" + uuid.uuid4().hex
    head = (f'--{edge}\r\nContent-Disposition: form-data; name="metadata"\r\n'
            f"Content-Type: application/json\r\n\r\n{json.dumps(metadata)}\r\n"
            f'--{edge}\r\nContent-Disposition: form-data; name="file"; filename="{archive.name}"\r\n'
            "Content-Type: application/zip\r\n\r\n")
    return head.encode() + archive.read_bytes() + f"\r\n--{edge}--\r\n".encode(), edge


def store(name, out, upload):
    variable, plan = STORES[name]
    token = os.environ.get(variable)
    if not token:
        raise ValueError(f"{variable} is not set; nothing was uploaded")
    version, archive, notes = load(out)
    url, headers, metadata = plan(version, notes, token)
    print(f"{name}: ready to upload {archive.name}", flush=True)
    if not upload:
        return
    body, edge = multipart(metadata, archive)
    reply = send(url, {**headers, "Content-Type": f"multipart/form-data; boundary={edge}"}, body)
    # The file is in. An unreadable receipt must not look like a failed upload.
    try:
        receipt = str(json.loads(reply)["id"])
    except (ValueError, KeyError, TypeError):
        receipt = ""
    print(f"{name}: uploaded, file {receipt if re.fullmatch(r'[A-Za-z0-9_-]{1,64}', receipt) else 'ID not given'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("prepare")
    command.add_argument("out", type=Path)
    command.add_argument("--tag")
    for name in ("check", "upload"):
        command = commands.add_parser(name)
        command.add_argument("store", choices=STORES)
        command.add_argument("out", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            print(prepare(args.out, args.tag))
        else:
            store(args.store, args.out, args.command == "upload")
    except HTTPError as error:
        raise SystemExit(f"{args.store} answered HTTP {error.code}; check its file list before retrying") from None
    except ValueError as error:
        raise SystemExit(str(error)) from None


if __name__ == "__main__":
    main()
