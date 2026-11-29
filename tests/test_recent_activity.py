import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "whatsapp-mcp-server"))

import whatsapp


class RecentActivityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = Path(self.tmp.name) / "messages.db"
        conn = sqlite3.connect(self.db_path)
        conn.executescript(
            """
            CREATE TABLE chats (
                jid TEXT PRIMARY KEY,
                name TEXT,
                last_message_time TIMESTAMP
            );
            CREATE TABLE messages (
                id TEXT,
                chat_jid TEXT,
                sender TEXT,
                content TEXT,
                timestamp TIMESTAMP,
                is_from_me BOOLEAN,
                media_type TEXT,
                filename TEXT,
                url TEXT,
                media_key BLOB,
                file_sha256 BLOB,
                file_enc_sha256 BLOB,
                file_length INTEGER,
                PRIMARY KEY (id, chat_jid)
            );
            """
        )
        conn.executemany(
            "INSERT INTO chats (jid, name, last_message_time) VALUES (?, ?, ?)",
            [
                ("5511999990001@s.whatsapp.net", "Ana", "2026-11-28T20:00:00+00:00"),
                ("1203630001@g.us", "Familia", "2026-11-28T19:00:00+00:00"),
                ("5511999990002@s.whatsapp.net", "Antigo", "2026-11-01T10:00:00+00:00"),
            ],
        )
        conn.executemany(
            """
            INSERT INTO messages (id, chat_jid, sender, content, timestamp, is_from_me)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            [
                ("m1", "5511999990001@s.whatsapp.net", "5511999990001@s.whatsapp.net", "Oi!", "2026-11-28T18:00:00+00:00", 0),
                ("m2", "5511999990001@s.whatsapp.net", "me", "Tudo bem?", "2026-11-28T20:00:00+00:00", 1),
                ("m3", "1203630001@g.us", "5511999990003@s.whatsapp.net", "Almoço amanhã?", "2026-11-28T19:00:00+00:00", 0),
                ("m4", "5511999990002@s.whatsapp.net", "5511999990002@s.whatsapp.net", "Old msg", "2026-11-01T10:00:00+00:00", 0),
            ],
        )
        conn.commit()
        conn.close()

    def tearDown(self):
        self.tmp.cleanup()

    def test_recent_activity_groups_chronologically_and_filters(self):
        with patch.object(whatsapp, "MESSAGES_DB_PATH", str(self.db_path)):
            result = whatsapp.get_recent_activity(since="2026-11-28T00:00:00+00:00")
            self.assertEqual(result["total_active_chats"], 2)
            self.assertEqual(
                [c["chat_jid"] for c in result["active_chats"]],
                ["5511999990001@s.whatsapp.net", "1203630001@g.us"],
            )
            ana_msgs = [m["content"] for m in result["active_chats"][0]["messages"]]
            self.assertEqual(ana_msgs, ["Oi!", "Tudo bem?"])

            no_groups = whatsapp.get_recent_activity(
                since="2026-11-28T00:00:00+00:00", include_groups=False, include_from_me=False
            )
            self.assertEqual(no_groups["total_active_chats"], 1)
            self.assertEqual(
                [m["content"] for m in no_groups["active_chats"][0]["messages"]],
                ["Oi!"],
            )


if __name__ == "__main__":
    unittest.main()
