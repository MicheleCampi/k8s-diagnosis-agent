#!/usr/bin/env python3
"""Minimal MCP client over Streamable HTTP, standard library only.

  mcpc.py URL list                 -> {"http": 200, "tools": [...]}
  mcpc.py URL call TOOL '{json}'   -> {"http": 200, "result"|"error": ...}

Token from env MCP_TOKEN (sent as Authorization: Bearer). Always prints one
JSON line and exits 0, so callers decide what counts as blocked.
"""
import json
import os
import sys
import urllib.error
import urllib.request

PROTOCOL = "2025-06-18"


class Client:
    def __init__(self, url: str, token: str | None):
        self.url, self.token, self.session, self.n = url, token, None, 0

    def _post(self, payload: dict) -> tuple[int, dict | None]:
        headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        req = urllib.request.Request(self.url, json.dumps(payload).encode(), headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                self.session = r.headers.get("Mcp-Session-Id") or self.session
                return r.status, parse(r.read().decode(), r.headers.get("Content-Type", ""))
        except urllib.error.HTTPError as e:
            body = e.read().decode(errors="replace")
            try:
                return e.code, json.loads(body)
            except ValueError:
                return e.code, {"raw": body[:300]}

    def rpc(self, method: str, params: dict | None = None) -> tuple[int, dict | None]:
        self.n += 1
        return self._post({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}})

    def initialize(self) -> tuple[int, dict | None]:
        code, body = self.rpc("initialize", {"protocolVersion": PROTOCOL, "capabilities": {},
                                             "clientInfo": {"name": "mcpc", "version": "0.1"}})
        if code == 200:
            self._post({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return code, body


def parse(text: str, ctype: str) -> dict | None:
    if "text/event-stream" in ctype:
        last = None
        for line in text.splitlines():
            if line.startswith("data:"):
                try:
                    last = json.loads(line[5:].strip())
                except ValueError:
                    pass
        return last
    return json.loads(text) if text.strip() else None


def main() -> None:
    url, cmd = sys.argv[1], sys.argv[2]
    c = Client(url, os.environ.get("MCP_TOKEN"))
    code, body = c.initialize()
    if code != 200:
        print(json.dumps({"http": code, "stage": "initialize", "body": body}))
        return
    if cmd == "list":
        code, body = c.rpc("tools/list")
        tools = sorted(t["name"] for t in (body or {}).get("result", {}).get("tools", []))
        print(json.dumps({"http": code, "tools": tools}))
    elif cmd == "call":
        args = json.loads(sys.argv[4]) if len(sys.argv) > 4 else {}
        code, body = c.rpc("tools/call", {"name": sys.argv[3], "arguments": args})
        out = {"http": code}
        if body and "error" in body:
            out["error"] = body["error"]
        elif body:
            res = body.get("result", {})
            out["isError"] = res.get("isError", False)
            out["text"] = " ".join(x.get("text", "") for x in res.get("content", []))[:400]
        print(json.dumps(out))


if __name__ == "__main__":
    main()
