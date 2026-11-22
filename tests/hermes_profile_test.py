import hashlib
from contextlib import closing
import json
import os
from pathlib import Path
from types import SimpleNamespace
import sqlite3
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from hermes_profile import MIB, complete_marker, join_parts, prepare, relocate_accounts


class HermesMigration(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.input = self.work / "source.zip"
        self.output = self.work / "profile.zip"

    def test_multipart_history_skills_credentials_and_profiles(self):
        history = self.work / "old.db"
        with closing(sqlite3.connect(history)) as db, db:
            db.executescript("CREATE TABLE sessions(id TEXT PRIMARY KEY); CREATE TABLE messages(session_id TEXT, content TEXT);")
            db.execute("INSERT INTO sessions VALUES (?)", ("chat-73",))
            db.execute("INSERT INTO messages VALUES (?,?)", ("chat-73", "obrolan kemarin"))
        registry = {"active_account":"school","accounts":[{"label":"school","home_dir":"/old/.agy-accounts/school"},
                                                         {"label":"work","home_dir":r"C:\Old\work"}]}
        values = {"auth.json": b'{"credential_pool":{"openai-codex":[{"label":"one"},{"label":"two"}]}}',
                  ".env": b"MODEL_TEST=dummy\n", "SOUL.md": b"persona", "memories/USER.md": b"profile",
                  "skills/my/category/SKILL.md": b"skill", "skills/my/category/assets/logo.png": b"\x00\xff",
                  "profiles/work/memories/MEMORY.md": b"named", "webui/sessions/abc.json": b'{"id":"abc"}',
                  "state.db": history.read_bytes(), "antigravity-accounts.json":json.dumps(registry).encode(),
                  "antigravity-accounts/school/.gemini/antigravity-cli/antigravity-oauth-token": b"synthetic-fixture"}
        with zipfile.ZipFile(self.input,"w") as archive:
            for name, data in values.items():
                archive.writestr(".hermes/"+name,data)
            archive.writestr(".hermes/logs/other.txt",b"x"*(2*MIB))
            archive.writestr(".hermes/cron/jobs.json",b"[]")
            archive.writestr(".hermes/state.db-wal",b"stale")
        blob=self.input.read_bytes()
        for offset in range(0,len(blob),2*MIB):
            (self.work/f"chunk-{offset//(2*MIB)}").write_bytes(blob[offset:offset+2*MIB])
        join_parts(self.work,len(blob),hashlib.sha256(blob).hexdigest())
        with zipfile.ZipFile(self.output) as archive:
            self.assertEqual(set(archive.namelist()),set(values))
            for name, data in values.items():
                self.assertEqual(archive.read(name),data)
            restored=self.work/"new.db"
            restored.write_bytes(archive.read("state.db"))
            (self.work/"antigravity-accounts.json").write_bytes(archive.read("antigravity-accounts.json"))
        relocate_accounts(self.work)
        rows=json.loads((self.work/"antigravity-accounts.json").read_bytes())["accounts"]
        self.assertEqual([r["home_dir"] for r in rows],[str(self.work/"antigravity-accounts"/n) for n in ["school","work"]])
        with closing(sqlite3.connect(restored)) as db:
            self.assertEqual(db.execute("SELECT content FROM messages JOIN sessions ON sessions.id=messages.session_id").fetchone(),("obrolan kemarin",))
        self.assertRaises(ValueError,join_parts,self.work,len(blob),"0"*64)

    def test_memory_only_uses_existing_default_config(self):
        with zipfile.ZipFile(self.input,"w") as archive:
            archive.writestr("memories/MEMORY.md","personal note")
        prepare(self.input,self.output)
        (self.work/"config.yaml").write_text("timezone: Asia/Jakarta\n",encoding="utf-8")
        complete_marker(self.output,self.work)
        complete_marker(self.output,self.work)
        with zipfile.ZipFile(self.output) as archive:
            self.assertEqual(archive.namelist().count("config.yaml"),1)
            self.assertIn(b"Asia/Jakarta",archive.read("config.yaml"))

    @unittest.skipUnless(os.getenv("TEST_HERMES_NATIVE") == "1", "requires pinned Hermes runtime")
    def test_real_hermes_import_reopens_a_chat(self):
        home = self.work / "new"
        home.mkdir()
        old_home = os.environ.get("HERMES_HOME")
        os.environ["HERMES_HOME"] = str(home)
        try:
            from hermes_state import SessionDB
            from hermes_cli.backup import run_import
            db_file = self.work / "old.db"
            db = SessionDB(db_file)
            try:
                db.create_session("migration-fixture","cli")
                db.append_message("migration-fixture","user","pesan sebelum pindah")
            finally:
                db.close()
            with zipfile.ZipFile(self.input,"w",zipfile.ZIP_DEFLATED) as archive:
                archive.write(db_file,"state.db")
                archive.writestr("config.yaml","{}")
                archive.writestr("SOUL.md","persona")
                archive.writestr("auth.json",'{"providers":{},"credential_pool":{"openai-codex":[]}}')
                archive.writestr("skills/test/SKILL.md","# Migrasi")
            prepare(self.input,self.output)
            result = run_import(SimpleNamespace(zipfile=str(self.output),force=True))
            self.assertIn(result,(None,0))
            self.assertEqual((home/"skills/test/SKILL.md").read_text(),"# Migrasi")
            self.assertIn("credential_pool",json.loads((home/"auth.json").read_bytes()))
            with closing(sqlite3.connect(home/"state.db")) as new:
                self.assertEqual(new.execute("SELECT content FROM messages WHERE session_id=?",("migration-fixture",)).fetchone(),("pesan sebelum pindah",))
        finally:
            if old_home is None: os.environ.pop("HERMES_HOME",None)
            else: os.environ["HERMES_HOME"]=old_home

    def test_rejects_bad_paths_snapshots_and_incomplete_vaults_without_publishing(self):
        for name in ["../config.yaml","skills/a/NUL.txt","skills/old./SKILL.md","state.db","vault.key","skills/a/file:stream"]:
            with self.subTest(name=name):
                with zipfile.ZipFile(self.input,"w") as archive:
                    archive.writestr("config.yaml","{}")
                    archive.writestr(name,b"invalid")
                with self.assertRaises((ValueError,sqlite3.DatabaseError)):
                    prepare(self.input,self.output)
                self.assertFalse(self.output.exists())
        with zipfile.ZipFile(self.input,"w") as archive:
            link=zipfile.ZipInfo("memories/link")
            link.external_attr=0o120777 << 16
            archive.writestr(link,b"elsewhere")
        self.assertRaises(ValueError,prepare,self.input,self.output)


if __name__ == "__main__":
    unittest.main()
