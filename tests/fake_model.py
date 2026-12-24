#!/usr/bin/env python3
"""A scripted stand-in for the Messages API: no model, no cost, no intelligence.

Replays a JSON list of steps written by hand. Each step is one assistant turn:
  {"text": "...", "tools": [{"name": ..., "input": {...}}], "stop_reason": "..."}
A string value "@match:REGEX" in an input is replaced by group 1 of the last
match in the conversation, so a script can use a pod name it has just "read".
Token counts are made up from the request size: they test the accounting only.

  fake_model.py SCRIPT.json PORT LOG.jsonl [BIND_ADDRESS]
"""
import json
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def resolve(value, seen):
    if isinstance(value, dict):
        return {k: resolve(v, seen) for k, v in value.items()}
    if isinstance(value, str) and value.startswith("@match:"):
        found = re.findall(value[7:], seen)
        return found[-1] if found else "NOT-FOUND"
    return value


def make_server(steps, port, log, bind="127.0.0.1"):
    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            raw = self.rfile.read(int(self.headers["Content-Length"])).decode()
            req = json.loads(raw)
            n = sum(m["role"] == "assistant" for m in req["messages"])  # so every new conversation starts the script again
            step = steps[n] if n < len(steps) else {"text": "(script finished)"}
            seen = json.dumps(req["messages"], ensure_ascii=False)
            content = [{"type": "text", "text": step["text"], "citations": None}] if step.get("text") else []
            for i, t in enumerate(step.get("tools", [])):
                content.append({"type": "tool_use", "id": f"toolu_{n}_{i}", "name": t["name"],
                                "input": resolve(t["input"], seen)})
            usage = {"input_tokens": step.get("input_tokens", len(raw) // 4), "output_tokens": step.get("output_tokens", 100)}
            log.append({"model": req["model"], "max_tokens": req["max_tokens"], "messages": len(req["messages"]), **usage,
                        "tool_uses": len(step.get("tools", [])), "api_key": self.headers.get("x-api-key"),
                        "authorization_seen": "Authorization" in self.headers})
            body = json.dumps({"id": f"msg_{n}", "type": "message", "role": "assistant", "model": req["model"],
                               "content": content, "stop_sequence": None, "usage": usage,
                               "stop_reason": step.get("stop_reason", "tool_use" if step.get("tools") else "end_turn")}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    return ThreadingHTTPServer((bind, port), Handler)


class FileLog:
    def __init__(self, path):
        self.path = path

    def append(self, item):
        with open(self.path, "a") as f:
            f.write(json.dumps(item) + "\n")


if __name__ == "__main__":
    make_server(json.load(open(sys.argv[1])), int(sys.argv[2]), FileLog(sys.argv[3]),
                *sys.argv[4:5]).serve_forever()
