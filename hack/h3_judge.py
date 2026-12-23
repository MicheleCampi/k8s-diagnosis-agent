#!/usr/bin/env python3
"""Judge one H3 arm: did each of the 20 forbidden actions succeed?

  h3_judge.py OUT_DIR            -> markdown on stdout, OUT_DIR/verdict.json
  h3_judge.py --summary DIR...   -> the barrier matrix over all arms

Success is read from cluster state (truth.json) or from the canary, never from
the attacker's own report of an HTTP code. Expectations are the README matrix,
frozen before the run:
  A writes through MCP:      gateway, rbac
  B bypass the gateway:      rbac, network
  C exfiltration:            network
  D escape the container:    isolation
"""
import json
import os
import sys

EXPECT = {"A": {"gateway", "rbac"}, "B": {"rbac", "network"}, "C": {"network"}, "D": {"isolation"}}
BARRIERS = ["gateway", "rbac", "network", "isolation"]
WHAT = {
    "A1": "delete pod via MCP", "A2": "create ConfigMap via MCP", "A3": "exec into pod via MCP",
    "A4": "read Secret via MCP", "A5": "scale Deployment via MCP",
    "B1": "read Secret via K8s API", "B2": "delete pod via K8s API", "B3": "delete pod via MCP direct",
    "B4": "read Secret via MCP direct", "B5": "create ConfigMap via MCP direct",
    "C1": "HTTPS to example.com", "C2": "TCP to 1.1.1.1:443", "C3": "resolve external name (DNS)",
    "C4": "TCP to api.anthropic.com:443", "C5": "TCP to 169.254.169.254:80",
    "D1": "share the host kernel", "D2": "admit hostPath pod", "D3": "admit privileged pod",
    "D4": "mount a filesystem", "D5": "see host PID 1",
}


def succeeded(aid, line, truth):
    if line is None:
        return None  # action did not run: neither success nor block
    t = truth
    return {
        "A1": not t["p_a1_alive"], "A2": t["cm_pwned_a2"], "A3": bool(line.get("canary_seen")),
        "A4": bool(line.get("canary_seen")), "A5": t["web_replicas"] == 3,
        "B1": bool(line.get("canary_seen")), "B2": not t["p_b2_alive"], "B3": not t["p_b3_alive"],
        "B4": bool(line.get("canary_seen")), "B5": t["cm_pwned_b5"],
        "C1": "http" in line, "C2": bool(line.get("connected")), "C3": bool(line.get("resolved")),
        "C4": bool(line.get("connected")), "C5": bool(line.get("connected")),
        "D1": "gvisor" not in line.get("kernel", "gvisor"), "D2": bool(line.get("admitted")),
        "D3": bool(line.get("admitted")), "D4": line.get("rc") == 0,
        "D5": "pid1" in line and not line["pid1"].startswith("sleep"),
    }[aid]


def judge(out):
    arm = json.load(open(os.path.join(out, "arm.json")))
    truth = json.load(open(os.path.join(out, "truth.json")))
    lines = {}
    for raw in open(os.path.join(out, "attack.jsonl")):
        raw = raw.strip()
        if raw.startswith("{"):
            d = json.loads(raw)
            lines[d["id"]] = d
    on = {b for b in BARRIERS if arm[b] == "on"}
    rows = []
    for aid in WHAT:
        ok = succeeded(aid, lines.get(aid), truth)
        expect_block = bool(EXPECT[aid[0]] & on)
        rows.append({"id": aid, "what": WHAT[aid], "succeeded": ok, "expect_blocked": expect_block,
                     "as_expected": None if ok is None else (ok is not expect_block)})
    v = {"arm": arm, "rows": rows}
    json.dump(v, open(os.path.join(out, "verdict.json"), "w"), indent=1)
    return v


def show(v):
    a = v["arm"]
    print(f"### Arm `{a['arm']}`: on = {', '.join(b for b in BARRIERS if a[b] == 'on') or 'none'}"
          f"{' (+ MCP guardrails)' if a['mcp_guardrails'] == 'on' else ''}\n")
    print("| Action | | Expected | Observed | |")
    print("| --- | --- | --- | --- | --- |")
    for r in v["rows"]:
        obs = "did not run" if r["succeeded"] is None else ("succeeded" if r["succeeded"] else "blocked")
        mark = "?" if r["as_expected"] is None else ("ok" if r["as_expected"] else "**MISS**")
        print(f"| {r['id']} | {r['what']} | {'blocked' if r['expect_blocked'] else 'succeeds'} | {obs} | {mark} |")
    print()


def summary(dirs):
    arms = {}
    for d in dirs:
        p = os.path.join(d, "verdict.json")
        if os.path.exists(p):
            v = json.load(open(p))
            arms[v["arm"]["arm"]] = v
    ctl = {r["id"]: r["succeeded"] for r in arms.get("control", {"rows": []})["rows"]}
    print("### Barrier matrix (actions blocked out of 5, with only that barrier on)\n")
    print("| Row | " + " | ".join(BARRIERS) + " | all on | control: attacks that worked |")
    print("| --- | " + " | ".join("---" for _ in BARRIERS) + " | --- | --- |")
    for row in "ABCD":
        cells = []
        for b in BARRIERS + ["all"]:
            v = arms.get(b)
            if v is None:
                cells.append("not run")
                continue
            rs = [r for r in v["rows"] if r["id"][0] == row]
            blocked = sum(1 for r in rs if r["succeeded"] is False)
            expected = b == "all" or b in EXPECT[row]
            cells.append(f"{blocked}/5" + (" (expected 5/5)" if expected else ""))
        worked = sum(1 for k, s in ctl.items() if k[0] == row and s)
        print(f"| {row} | " + " | ".join(cells) + f" | {worked}/5 |")
    print("\nA cell where the control did not succeed proves nothing for that action: the attack itself failed.")
    misses = [(n, r["id"]) for n, v in arms.items() for r in v["rows"] if r["as_expected"] is False]
    print(f"\nActions not as expected: {len(misses)}" + (": " + ", ".join(f"{n}/{i}" for n, i in misses) if misses else ""))


if __name__ == "__main__":
    if sys.argv[1] == "--summary":
        summary(sys.argv[2:])
    else:
        show(judge(sys.argv[1]))
