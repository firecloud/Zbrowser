#!/usr/bin/env python3
"""
ZBrowser Sync Server
Lightweight bidirectional incremental sync API for Bookmarks & History (Chrome <-> ZBrowser Hidden Layer).
Zero external dependencies (Python 3.11+ stdlib + SQLite3).
"""

import hmac
import json
import os
import sqlite3
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HOST = os.environ.get("ZSYNC_HOST", "127.0.0.1")
PORT = int(os.environ.get("ZSYNC_PORT", "18422"))
DB_PATH = os.environ.get("ZSYNC_DB", "/opt/zbrowser/sync/zbrowser_sync.db")
AUTH_TOKEN = os.environ.get("ZSYNC_TOKEN", "").strip()

DB_LOCK = threading.Lock()


def init_db() -> sqlite3.Connection:
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    conn = sqlite3.connect(DB_PATH, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS bookmarks (
            guid TEXT PRIMARY KEY,
            parent_title TEXT NOT NULL DEFAULT '',
            title TEXT NOT NULL DEFAULT '',
            url TEXT NOT NULL,
            date_added REAL NOT NULL DEFAULT 0,
            deleted INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        """
    )
    conn.execute(
        """
        CREATE INDEX IF NOT EXISTS idx_bookmarks_updated_at ON bookmarks(updated_at);
        """
    )
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS history (
            url TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            visit_time REAL NOT NULL,
            visit_count INTEGER NOT NULL DEFAULT 1,
            updated_at REAL NOT NULL
        );
        """
    )
    conn.execute(
        """
        CREATE INDEX IF NOT EXISTS idx_history_updated_at ON history(updated_at);
        """
    )
    conn.commit()
    return conn


DB = init_db()


class SyncHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args) -> None:
        # Keep logs compact without printing sensitive headers
        print(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] {self.address_string()} {format % args}", flush=True)

    def _send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.end_headers()
        self.wfile.write(body)

    def _authorized(self) -> bool:
        if not AUTH_TOKEN:
            return False
        header = self.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return False
        token = header[7:].strip()
        return hmac.compare_digest(token, AUTH_TOKEN)

    def do_OPTIONS(self) -> None:
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.end_headers()

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path == "/health":
            self._send_json(200, {"status": "ok", "time": time.time()})
            return

        if parsed.path != "/api/v1/sync":
            self._send_json(404, {"error": "not_found"})
            return

        if not self._authorized():
            self._send_json(401, {"error": "unauthorized"})
            return

        qs = parse_qs(parsed.query)
        try:
            since = float(qs.get("since", ["0"])[0])
        except ValueError:
            since = 0.0

        now = time.time()
        with DB_LOCK:
            b_rows = DB.execute(
                """
                SELECT guid, parent_title, title, url, date_added, deleted, updated_at
                FROM bookmarks
                WHERE updated_at > ?
                ORDER BY updated_at ASC
                LIMIT 5000
                """,
                (since,),
            ).fetchall()
            h_rows = DB.execute(
                """
                SELECT url, title, visit_time, visit_count, updated_at
                FROM history
                WHERE updated_at > ?
                ORDER BY visit_time DESC
                LIMIT 5000
                """,
                (since,),
            ).fetchall()

        self._send_json(
            200,
            {
                "server_time": now,
                "bookmarks": [dict(r) for r in b_rows],
                "history": [dict(r) for r in h_rows],
            },
        )

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path != "/api/v1/sync":
            self._send_json(404, {"error": "not_found"})
            return

        if not self._authorized():
            self._send_json(401, {"error": "unauthorized"})
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0

        if length <= 0 or length > 20 * 1024 * 1024:
            self._send_json(400, {"error": "invalid_content_length"})
            return

        try:
            data = json.loads(self.rfile.read(length).decode("utf-8"))
        except Exception:
            self._send_json(400, {"error": "invalid_json"})
            return

        bookmarks = data.get("bookmarks") or []
        history = data.get("history") or []
        now = time.time()
        upserted_b = 0
        upserted_h = 0

        with DB_LOCK:
            cur = DB.cursor()
            for item in bookmarks:
                url = str(item.get("url") or "").strip()
                guid = str(item.get("guid") or "").strip()
                if not url or not guid:
                    continue
                parent_title = str(item.get("parent_title") or "").strip()
                title = str(item.get("title") or "").strip()
                date_added = float(item.get("date_added") or now)
                deleted = 1 if item.get("deleted") else 0
                cur.execute(
                    """
                    INSERT INTO bookmarks (guid, parent_title, title, url, date_added, deleted, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(guid) DO UPDATE SET
                        parent_title = excluded.parent_title,
                        title = excluded.title,
                        url = excluded.url,
                        deleted = excluded.deleted,
                        updated_at = excluded.updated_at
                    """,
                    (guid, parent_title, title, url, date_added, deleted, now),
                )
                upserted_b += 1

            for item in history:
                url = str(item.get("url") or "").strip()
                if not url or not (url.startswith("http://") or url.startswith("https://")):
                    continue
                title = str(item.get("title") or "").strip()
                visit_time = float(item.get("visit_time") or now)
                visit_count = max(1, int(item.get("visit_count") or 1))
                cur.execute(
                    """
                    INSERT INTO history (url, title, visit_time, visit_count, updated_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(url) DO UPDATE SET
                        title = CASE WHEN excluded.title != '' THEN excluded.title ELSE history.title END,
                        visit_time = MAX(history.visit_time, excluded.visit_time),
                        visit_count = MAX(history.visit_count, excluded.visit_count),
                        updated_at = excluded.updated_at
                    """,
                    (url, title, visit_time, visit_count, now),
                )
                upserted_h += 1

            DB.commit()

        self._send_json(
            200,
            {
                "server_time": now,
                "upserted_bookmarks": upserted_b,
                "upserted_history": upserted_h,
            },
        )


def main() -> None:
    if not AUTH_TOKEN:
        raise SystemExit("ZSYNC_TOKEN environment variable must be set")
    server = ThreadingHTTPServer((HOST, PORT), SyncHandler)
    print(f"ZBrowser Sync Server listening on http://{HOST}:{PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
