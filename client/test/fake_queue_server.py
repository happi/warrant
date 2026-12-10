#!/usr/bin/env python3
"""A stand-in for backlog-server's work queue (CL-9), for the client tests.

Leases, the next list, the queue and the ownership map, in memory. Same
answers as the real server for the cases the client depends on.
Usage: fake_queue_server.py PORT STATE_DIR
STATE_DIR/tasks.json     the open tasks (the viewer's GET /api/open "tasks")
STATE_DIR/ownership.json the filtered ownership document
STATE_DIR/requests.log   one line per request: METHOD PATH AUTHORIZED
"""
import json, sys, time, os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT, STATE = int(sys.argv[1]), sys.argv[2]
TOKEN = "cl_testtoken"
leases = {}          # (project, task) -> dict
nxt = {"version": 0, "entries": [], "updated_by": None, "updated_at": None}


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def key(p):
    return p[:-4] if p.endswith(".git") else p


def view(k):
    l = dict(leases[k])
    l["state"] = "active" if l["expires"] > time.time() else "expired"
    l["expires_at"] = iso(l.pop("expires"))
    l["project"], l["task_id"] = k
    return l


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, body=None, headers=None):
        raw = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        for h, v in (headers or {}).items():
            self.send_header(h, v)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def authed(self):
        return self.headers.get("Authorization") == "Bearer " + TOKEN

    def note(self):
        with open(os.path.join(STATE, "requests.log"), "a") as f:
            f.write("%s %s %s\n" % (self.command, self.path, self.authed()))

    def do_GET(self):
        self.note()
        path = self.path.split("?")[0]
        if path.startswith("/api/ownership"):
            doc = json.load(open(os.path.join(STATE, "ownership.json")))
            etag = '"%s"' % doc["revision"]
            if self.headers.get("If-None-Match") == etag:
                return self.reply(304, None, {"ETag": etag})
            return self.reply(200, doc, {"ETag": etag})
        if path == "/api/leases/org" or path.startswith("/api/leases/org/"):
            only = path[len("/api/leases/org/"):] if path.startswith("/api/leases/org/") else None
            return self.reply(200, {"data": [view(k) for k in sorted(leases) if only in (None, k[0])]})
        if path == "/api/queue/org/next":
            return self.reply(200, {"data": nxt})
        if path == "/api/queue/org":
            source = json.load(open(os.path.join(STATE, "tasks.json")))
            pos = {(e["project"], e["task_id"]): n for n, e in enumerate(nxt["entries"], 1)}
            rank = {"high": 0, "medium": 1, "low": 2}
            tasks = sorted(source["tasks"], key=lambda t: (
                pos.get((key(t["repository"]), t["id"]), 10**6), rank.get(t["priority"], 3), t["id"]))
            entries = []
            for n, t in enumerate(tasks, 1):
                k = (key(t["repository"]), t["id"])
                lease = view(k) if k in leases else None
                entries.append({
                    "rank": n, "project": k[0], "repository_key": t["repository"], "task_id": t["id"],
                    "title": t["title"], "status": t["status"], "priority": t["priority"],
                    "revision": t.get("revision"), "next_position": pos.get(k), "lease": lease,
                    "unheld": t["status"] == "in_progress" and lease is None,
                    "pickable": t["status"] == "open" and lease is None})
            return self.reply(200, {"schema_version": 1, "truncated": False, "entries": entries, "source": {
                "state": source.get("state", "fresh"), "age_seconds": source.get("age_seconds", 0),
                "repositories": [], "truncated": False}})
        self.reply(404, {"error": {"code": "not_found", "message": "no route"}})

    def body(self):
        return json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")

    def do_PUT(self):
        self.note()
        if not self.authed():
            return self.reply(401, {"error": {"code": "unauthorized", "message": "token"}})
        b = self.body()
        if self.path == "/api/queue/org/next":
            if b["expected_version"] != nxt["version"]:
                return self.reply(409, {"error": {"code": "version_mismatch", "message": "changed", "current": nxt}})
            nxt.update(version=nxt["version"] + 1, entries=b["entries"], updated_by=b["actor"], updated_at=iso(time.time()))
            return self.reply(200, {"data": nxt})
        self.reply(404, {"error": {"code": "not_found", "message": "no route"}})

    def do_POST(self):
        self.note()
        if not self.authed():
            return self.reply(401, {"error": {"code": "unauthorized", "message": "token"}})
        b = self.body()
        action = self.path.rsplit("/", 1)[-1]
        k = (key(b["project"]), b["task_id"])
        cur = leases.get(k)
        now = time.time()
        if action == "acquire":
            if cur and cur["owner"] != b["owner"]:
                code = "conflict" if cur["expires"] > now else "lease_expired_unreconciled"
                return self.reply(409, {"error": {"code": code, "message": "held", "current_owner": cur["owner"]}})
            ttl = b.get("ttl_seconds", 28800)
            leases[k] = {"owner": b["owner"], "expires": now + ttl, "ttl_seconds": ttl,
                         "revision": b.get("revision") or (cur or {}).get("revision")}
            return self.reply(200, {"data": view(k)})
        if cur is None:
            return self.reply(404, {"error": {"code": "not_found", "message": "No lease"}})
        if action == "clear":
            del leases[k]
            return self.reply(204)
        if cur["owner"] != b["owner"]:
            return self.reply(403, {"error": {"code": "forbidden", "message": "Not the lease owner"}})
        if action == "renew":
            cur["expires"] = now + b.get("ttl_seconds", cur["ttl_seconds"])
            return self.reply(200, {"data": view(k)})
        if action == "release":
            del leases[k]
            return self.reply(204)
        self.reply(404, {"error": {"code": "not_found", "message": "no route"}})


ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
