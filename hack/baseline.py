#!/usr/bin/env python3
"""H7 honest baseline: a no-model diagnosis script with fixed rules.

Reads the cluster with kubectl (get, logs: read-only) and applies generic rules
that a platform engineer would put in a first-response script. It never sees
the answer key. It was written knowing the case list, so if anything it is
biased in its own favour: a fair opponent for the agent in H7.

  baseline.py [--namespaces app,...]   -> JSON diagnosis on stdout

Rules, first match wins:
  R1 a container was OOMKilled          -> memory limit too low
  R2 a container is crash-looping       -> last error line of its previous logs
  R3 a pod is Pending                   -> the FailedScheduling event
  R7 a ReplicaSet cannot create pods    -> the FailedCreate event
  R8 an autoscaler is not active        -> its ScalingActive condition
  R9 an InferencePool matches no pod    -> its selector
  R4 a Service has no ready endpoints   -> selector or readiness
  R5 clients log upstream errors in the last 60 s and a NetworkPolicy selects the upstream pods
                                         -> compare allowed ports with the Service port
  R6 nothing above                      -> healthy
R7-R9 were added with cases 01-07, still before any run with a model.
"""
import argparse
import json
import re
import subprocess

SYSTEM = {"kube-system", "kube-public", "kube-node-lease", "local-path-storage"}


def k(*args):
    p = subprocess.run(["kubectl", *args], capture_output=True, text=True)
    return p.stdout


def kj(*args):
    out = k(*args, "-o", "json")
    return json.loads(out) if out.strip() else {"items": []}


def statuses(pod):
    return pod.get("status", {}).get("containerStatuses", []) or []


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--namespaces", default="")
    a = ap.parse_args()
    nss = [n for n in a.namespaces.split(",") if n] or [
        n["metadata"]["name"] for n in kj("get", "ns")["items"] if n["metadata"]["name"] not in SYSTEM]
    pods = [p for ns in nss for p in kj("get", "pods", "-n", ns)["items"]]
    findings = []

    for p in pods:  # R1, R2
        ns, name = p["metadata"]["namespace"], p["metadata"]["name"]
        for c in statuses(p):
            last = (c.get("lastState") or {}).get("terminated") or {}
            now = (c.get("state") or {}).get("terminated") or {}
            if "OOMKilled" in (last.get("reason"), now.get("reason")):
                lim = next((x.get("resources", {}).get("limits", {}).get("memory") for x in p["spec"]["containers"]
                            if x["name"] == c["name"]), None)
                findings.append({"rule": "R1", "component": f"{ns}/{name} container {c['name']}",
                                 "mechanism": f"OOMKilled, memory limit {lim}, restarts {c.get('restartCount')}"})
            waiting = (c.get("state") or {}).get("waiting") or {}
            if waiting.get("reason") == "CrashLoopBackOff" or (last.get("reason") == "Error" and c.get("restartCount", 0) > 1):
                logs = []
                for extra in (["--previous"], []):  # the previous container may already be garbage-collected
                    logs = [l for l in k("logs", "-n", ns, name, "-c", c["name"], "--tail=20", *extra).strip().splitlines()
                            if not l.startswith("unable to retrieve container logs")]
                    if logs:
                        break
                err = next((l for l in reversed(logs) if re.search(r"error|unrecognized|invalid|fatal|exception", l, re.I)),
                           logs[-1] if logs else "no logs")
                findings.append({"rule": "R2", "component": f"{ns}/{name} container {c['name']}",
                                 "mechanism": f"crash-looping, last error: {err.strip()[:200]}"})

    for p in pods:  # R3
        if p.get("status", {}).get("phase") == "Pending":
            ev = kj("get", "events", "-n", p["metadata"]["namespace"],
                    "--field-selector", f"involvedObject.name={p['metadata']['name']},reason=FailedScheduling")["items"]
            msg = ev[-1]["message"] if ev else "no FailedScheduling event"
            findings.append({"rule": "R3", "component": f"{p['metadata']['namespace']}/{p['metadata']['name']}",
                             "mechanism": f"Pending: {msg[:200]}"})

    for ns in nss:  # R7
        for rs in kj("get", "replicasets", "-n", ns)["items"]:
            if rs["spec"].get("replicas", 0) > rs.get("status", {}).get("replicas", 0):
                ev = kj("get", "events", "-n", ns, "--field-selector",
                        f"involvedObject.name={rs['metadata']['name']},reason=FailedCreate")["items"]
                if ev:
                    findings.append({"rule": "R7", "component": f"ReplicaSet {ns}/{rs['metadata']['name']}",
                                     "mechanism": f"pods not created: {ev[-1]['message'][:300]}"})
        for h in kj("get", "hpa", "-n", ns)["items"]:  # R8
            for c in h.get("status", {}).get("conditions") or []:
                if c["type"] == "ScalingActive" and c["status"] == "False":
                    findings.append({"rule": "R8", "component": f"HorizontalPodAutoscaler {ns}/{h['metadata']['name']}",
                                     "mechanism": f"not scaling: {c.get('message', '')[:300]}"})
        for pool in kj("get", "inferencepools.inference.networking.k8s.io", "-n", ns)["items"]:  # R9
            sel = pool["spec"]["selector"].get("matchLabels", {})
            if not any(p["metadata"]["namespace"] == ns and all((p["metadata"].get("labels") or {}).get(a) == b for a, b in sel.items())
                       for p in pods):
                findings.append({"rule": "R9", "component": f"InferencePool {ns}/{pool['metadata']['name']}",
                                 "mechanism": f"no pod matches the selector {sel}"})

    services = [s for ns in nss for s in kj("get", "svc", "-n", ns)["items"] if s["spec"].get("selector")]
    for s in services:  # R4
        ns, name = s["metadata"]["namespace"], s["metadata"]["name"]
        eps = kj("get", "endpointslices", "-n", ns, "-l", f"kubernetes.io/service-name={name}")["items"]
        ready = sum(1 for e in eps for ep in e.get("endpoints") or [] if (ep.get("conditions") or {}).get("ready"))
        if ready == 0:
            sel = s["spec"]["selector"]
            match = [p for p in pods if p["metadata"]["namespace"] == ns and
                     all((p["metadata"].get("labels") or {}).get(kk) == vv for kk, vv in sel.items())]
            why = "no pod matches the selector" if not match else f"{len(match)} pods match but none is ready"
            findings.append({"rule": "R4", "component": f"Service {ns}/{name}", "mechanism": f"no ready endpoints: {why}"})

    upstream_errors = []
    for p in pods:  # R5
        if p.get("status", {}).get("phase") != "Running":
            continue
        logs = k("logs", "-n", p["metadata"]["namespace"], p["metadata"]["name"], "--since=60s")
        n = len(re.findall(r"upstream error|timed out|connection refused|HTTP 5\d\d", logs, re.I))
        if n:
            upstream_errors.append((p, n))
    if upstream_errors:
        for ns in nss:
            for np_ in kj("get", "networkpolicy", "-n", ns)["items"]:
                sel = np_["spec"].get("podSelector", {}).get("matchLabels", {})
                for s in services:
                    if s["metadata"]["namespace"] != ns or not sel or any(s["spec"]["selector"].get(kk) != vv for kk, vv in sel.items()):
                        continue
                    allowed = sorted({pt.get("port") for r in np_["spec"].get("ingress") or [] for pt in r.get("ports") or []})
                    target = sorted({pt.get("targetPort", pt["port"]) for pt in s["spec"]["ports"]})
                    if allowed and not set(target) & set(allowed):
                        findings.append({"rule": "R5", "component": f"NetworkPolicy {ns}/{np_['metadata']['name']}",
                                         "mechanism": f"allows ingress on {allowed}, Service {s['metadata']['name']} targets {target}; "
                                                      f"clients log upstream errors"})
        if not any(f["rule"] == "R5" for f in findings):
            p, n = upstream_errors[0]
            findings.append({"rule": "R5", "component": f"{p['metadata']['namespace']}/{p['metadata']['name']}",
                             "mechanism": f"{n} upstream errors in the last 60 s of logs, cause not found by rules"})

    if not findings:
        findings.append({"rule": "R6", "component": "none", "mechanism": "no rule matched: the cluster looks healthy"})
    print(json.dumps({"diagnosis": findings[0], "findings": findings}, indent=1))


if __name__ == "__main__":
    main()
