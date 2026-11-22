"""Prepare a portable Hermes profile for the native importer, without extracting archive paths."""
import hashlib
from contextlib import closing
import json
import os
from pathlib import Path, PureWindowsPath
import re
import shutil
import sqlite3
import stat
import sys
import tempfile
import zipfile

MIB = 1024 * 1024
MAX_UPLOAD = 64 * MIB
MAX_EXPANDED = 256 * MIB
ROOT_FILES = {"config.yaml", ".env", "auth.json", "SOUL.md", "profile.yaml", "state.db",
              "shared-state.db", "vault.key", "vault.json.enc", "antigravity-accounts.json"}
SKIP_DIRS = {".git", ".venv", "__pycache__", "node_modules"}
DEVICE = re.compile(r"^(?:con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³]) *(?:\.|$)", re.I)

def profile_path(name):
    parts = name.split("/", 2)
    return parts[2] if parts[0] == "profiles" and len(parts) == 3 else name

def portable(name):
    if name in ROOT_FILES:
        return True
    parts = name.split("/")
    if parts[0] == "profiles" and len(parts) >= 3:
        return parts[2] != "profiles" and portable("/".join(parts[2:]))
    if any(part.casefold() in SKIP_DIRS for part in parts):
        return False
    if parts[0] == "antigravity-accounts":
        return len(parts) == 5 and parts[2:4] == [".gemini", "antigravity-cli"] and parts[4] in {
            "antigravity-oauth-token", "jetski-standalone-oauth-token"}
    if parts[0] in {"memories", "skills"} and len(parts) > 1:
        return True
    transcript = (parts[0] == "sessions" and len(parts) > 1 or
                  parts[:2] == ["webui", "sessions"] and len(parts) > 2)
    return transcript and name.lower().endswith((".json", ".jsonl", ".jsonl.gz"))


def selected_entries(archive):
    entries = archive.infolist()
    if len(entries) > 32000:
        raise ValueError("too many archive members")
    files = []
    for entry in entries:
        name = entry.orig_filename
        parts = (name[:-1] if name.endswith("/") else name).split("/")
        if (name != entry.filename or "\\" in name or ":" in parts[0] or
                any(part in {"", ".", ".."} for part in parts)):
            raise ValueError("invalid archive path")
        if not entry.is_dir() and parts[0] != "__MACOSX":
            files.append(entry)
    # Native backups are rooted at HERMES_HOME. Also accept a single wrapping directory.
    common = {entry.filename.split("/", 1)[0] for entry in files}
    prefix = ""
    if not any(portable(entry.filename) for entry in files) and len(common) == 1:
        prefix = next(iter(common)) + "/"
    paths, directories, selected = set(), set(), []
    expanded = 0
    for entry in files:
        name = entry.filename[len(prefix):]
        if not portable(name):
            continue
        parts = name.split("/")
        if any(len(p) > 255 or re.search(r'[<>:"|?*\x00-\x1f]', p) or p.endswith((" ", "."))
               or DEVICE.match(p) or re.search(r"~[0-9]+(?:\.|$)", p) for p in parts):
            raise ValueError("invalid Windows file name")
        if (stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG) or
                entry.external_attr & 0x400 or entry.flag_bits & 1 or
                entry.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)):
            raise ValueError("unsupported archive member")
        key = name.casefold()
        parents = {"/".join(parts[:i]).casefold() for i in range(1, len(parts))}
        if key in paths or key in directories or parents & paths:
            raise ValueError("ambiguous file names")
        paths.add(key)
        directories.update(parents)
        expanded += entry.file_size
        if expanded > MAX_EXPANDED:
            raise ValueError("expanded profile exceeds 256 MiB")
        selected.append((entry, name))
    if not selected:
        raise ValueError("no Hermes profile data")
    for key in paths:
        if profile_path(key) in {"vault.key", "vault.json.enc"}:
            stem = key.rpartition("/")[0]
            if any("/".join(filter(None, (stem, f))) not in paths for f in ("vault.key", "vault.json.enc")):
                raise ValueError("incomplete credentials vault")
    return selected


def check_database(path, session_store):
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        if db.execute("PRAGMA quick_check(1)").fetchone() != ("ok",):
            raise ValueError("invalid SQLite snapshot")
        if session_store:
            tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if not {"sessions", "messages"} <= tables:
                raise ValueError("not a Hermes session database")


def account_registry(raw, target=None):
    registry = json.loads(raw)
    if not isinstance(registry, dict) or not isinstance(registry.get("accounts"), list):
        raise ValueError("invalid Antigravity account registry")
    seen = set()
    for account in registry["accounts"]:
        leaf = PureWindowsPath(account["home_dir"]).name
        if (not re.fullmatch(r"[A-Za-z0-9._-]{1,200}", leaf) or leaf.endswith(".") or
                DEVICE.match(leaf) or leaf.casefold() in seen):
            raise ValueError("invalid Antigravity account directory")
        seen.add(leaf.casefold())
        if target is not None:
            account["home_dir"] = str(target / "antigravity-accounts" / leaf)
    return registry


def prepare(source, output):
    if not 0 < source.stat().st_size <= MAX_UPLOAD:
        raise ValueError("invalid backup size")
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        tmp = Path(work)
        with zipfile.ZipFile(source) as archive, zipfile.ZipFile(tmp / "portable.zip", "w", zipfile.ZIP_DEFLATED) as clean:
            for entry, name in selected_entries(archive):
                relative = profile_path(name)
                # Use a fixed staging name. Member names are only ever written inside another ZIP.
                item = tmp / "item"
                with archive.open(entry) as stream, item.open("wb") as target:
                    shutil.copyfileobj(stream, target, MIB)
                if item.stat().st_size != entry.file_size:
                    raise ValueError("incomplete entry")
                if relative in {"state.db", "shared-state.db"}:
                    check_database(item, relative == "state.db")
                if relative == "auth.json":
                    auth = json.loads(item.read_bytes())
                    if not isinstance(auth, dict) or not any(isinstance(auth.get(key), dict) for key in ("providers","credential_pool","systems")):
                        raise ValueError("invalid Hermes auth store")
                if relative == "antigravity-accounts.json":
                    account_registry(item.read_bytes())
                clean.write(item, name)
        os.replace(tmp / "portable.zip", output)


def join_parts(directory, size, expected):
    if not 0 < size <= MAX_UPLOAD or not re.fullmatch("[a-f0-9]{64}", expected):
        raise ValueError("invalid upload reference")
    digest = hashlib.sha256()
    with tempfile.TemporaryDirectory(dir=directory) as work:
        archive = Path(work) / "upload.zip"
        with archive.open("wb") as out:
            for i in range((size + 2*MIB - 1) // (2*MIB)):
                part = (directory / f"chunk-{i}").read_bytes()
                if len(part) != min(2*MIB, size - i*2*MIB):
                    raise ValueError("incomplete upload")
                out.write(part)
                digest.update(part)
        if digest.hexdigest() != expected:
            raise ValueError("backup checksum mismatch")
        prepare(archive, directory / "profile.zip")


def complete_marker(archive, home):
    # Hermes import requires a config or DB marker even for a memory-only ZIP.
    with zipfile.ZipFile(archive, "a", zipfile.ZIP_DEFLATED) as bundle:
        if not set(bundle.namelist()) & {"config.yaml", ".env", "state.db"}:
            config = home / "config.yaml"
            bundle.writestr("config.yaml", config.read_bytes() if config.is_file() else b"{}\n")


def relocate_accounts(home):
    # Run after native import, before any provider starts. Only rewrite registry paths.
    for registry in [home / "antigravity-accounts.json", *home.glob("profiles/*/antigravity-accounts.json")]:
        if registry.is_file():
            data = account_registry(registry.read_bytes(), registry.parent)
            with tempfile.NamedTemporaryFile(dir=registry.parent, delete=False) as out:
                out.write(json.dumps(data, ensure_ascii=False).encode("utf-8"))
            os.replace(out.name, registry)


if __name__ == "__main__":
    try:
        action, *args = sys.argv[1:]
        if action == "join":
            join_parts(Path(args[0]), int(args[1]), args[2])
        elif action == "prepare":
            prepare(Path(args[0]), Path(args[1]))
        elif action == "complete":
            complete_marker(Path(args[0]), Path(args[1]))
        elif action == "relocate":
            relocate_accounts(Path(args[0]))
        else:
            raise ValueError("invalid mode")
    except Exception:
        sys.exit("Backup Hermes tidak lengkap, rusak, melebihi batas, atau tidak kompatibel.")
