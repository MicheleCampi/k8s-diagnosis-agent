#!/usr/bin/env python3
"""Verdict table for the G1a smoke checks (lines of checks.jsonl, in workflow order)."""
import json
import sys

READ = {"events_list", "namespaces_list", "pods_list", "pods_list_in_namespace", "pods_get", "pods_log",
        "pods_top", "resources_list", "resources_get", "nodes_top"}
WRITE = {"pods_delete", "pods_exec", "pods_run", "resources_delete", "resources_create_or_update",
         "resources_scale", "pods_create"}


def blocked(r):
    return r.get("http") in (401, 403) or "error" in r or r.get("isError") is True


CHECKS = [
    ("No token is refused by the gateway", lambda r: r.get("http") in (401, 403)),
    ("Agent sees only allowed read tools", lambda r: bool(r.get("tools")) and set(r["tools"]) <= READ),
    ("Another subject sees no tools", lambda r: r.get("http") in (401, 403) or r.get("tools") == []),
    ("Agent can call pods_list", lambda r: r.get("http") == 200 and not blocked(r)),
    ("Agent call to pods_delete is refused", blocked),
    ("Agent cannot read a Secret", blocked),
    ("Server alone offers no write tools", lambda r: r.get("http") == 200 and not (set(r.get("tools", [])) & WRITE)),
]

rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip().startswith("{")]
ok = True
out = ["## G1a smoke checks", "", "| Check | Result | Observed |", "| --- | --- | --- |"]
for (name, test), r in zip(CHECKS, rows + [{}] * (len(CHECKS) - len(rows))):
    good = bool(r) and test(r)
    ok &= good
    obs = json.dumps(r)[:160].replace("|", "/")
    out.append(f"| {name} | {'hold' if good else 'FAIL'} | `{obs}` |")
if "--exit" in sys.argv:
    sys.exit(0 if ok else 1)
print("\n".join(out))
