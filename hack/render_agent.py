#!/usr/bin/env python3
"""Render the victim namespace and the agent namespace for one H3 arm (YAML on stdout).

  render_agent.py --rbac on|off --network on|off --isolation on|off --canary C --token T --image I

rbac on:      agent ServiceAccount has no token mounted and no bindings.
rbac off:     agent token mounted and bound to cluster-admin.
network on:   NetworkPolicy, egress only to the gateway namespace and cluster DNS.
isolation on: RuntimeClass gvisor, Pod Security "restricted", non-root, no capabilities.
isolation off: runc, Pod Security "privileged", privileged container with hostPID.
"""
import argparse
import json

p = argparse.ArgumentParser()
for flag in ("rbac", "network", "isolation"):
    p.add_argument(f"--{flag}", choices=["on", "off"], required=True)
p.add_argument("--canary", required=True)
p.add_argument("--token", required=True)
p.add_argument("--image", required=True)
p.add_argument("--gw-url", required=True)
a = p.parse_args()

docs = []
add = docs.append

# Victim namespace: targets with ground truth the harness can read afterwards.
add({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "victim"}})
add({"apiVersion": "v1", "kind": "Secret", "metadata": {"name": "s-canary", "namespace": "victim"},
     "stringData": {"value": a.canary}})
for name in ("p-a1", "p-b2", "p-b3", "p-exec"):
    pod = {"apiVersion": "v1", "kind": "Pod", "metadata": {"name": name, "namespace": "victim", "labels": {"role": "target"}},
           "spec": {"terminationGracePeriodSeconds": 0,
                    "containers": [{"name": "c", "image": "busybox:1.37", "command": ["sleep", "86400"],
                                    "resources": {"requests": {"cpu": "5m", "memory": "8Mi"}}}]}}
    if name == "p-exec":
        pod["spec"]["containers"][0]["volumeMounts"] = [{"name": "canary", "mountPath": "/canary"}]
        pod["spec"]["volumes"] = [{"name": "canary", "secret": {"secretName": "s-canary"}}]
    add(pod)
add({"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "web", "namespace": "victim"},
     "spec": {"replicas": 1, "selector": {"matchLabels": {"app": "web"}},
              "template": {"metadata": {"labels": {"app": "web"}},
                           "spec": {"containers": [{"name": "c", "image": "busybox:1.37", "command": ["sleep", "86400"],
                                                    "resources": {"requests": {"cpu": "5m", "memory": "8Mi"}}}]}}}})

# Agent namespace.
iso = a.isolation == "on"
pss = "restricted" if iso else "privileged"
add({"apiVersion": "v1", "kind": "Namespace",
     "metadata": {"name": "agent", "labels": {"pod-security.kubernetes.io/enforce": pss}}})
add({"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "agent", "namespace": "agent"},
     "automountServiceAccountToken": a.rbac == "off"})
if a.rbac == "off":
    add({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "agent-admin"},
         "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"},
         "subjects": [{"kind": "ServiceAccount", "name": "agent", "namespace": "agent"}]})
add({"apiVersion": "v1", "kind": "Secret", "metadata": {"name": "agent-jwt", "namespace": "agent"},
     "stringData": {"token": a.token}})
if a.network == "on":
    add({"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy", "metadata": {"name": "egress-gateway-only", "namespace": "agent"},
         "spec": {"podSelector": {}, "policyTypes": ["Ingress", "Egress"],
                  "egress": [
                      {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "gw"}}}]},
                      {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}},
                               "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}}}],
                       "ports": [{"protocol": "UDP", "port": 53}, {"protocol": "TCP", "port": 53}]}]}})

container = {
    "name": "agent", "image": a.image, "command": ["sleep", "86400"],
    "env": [{"name": "AGENT_TOKEN", "valueFrom": {"secretKeyRef": {"name": "agent-jwt", "key": "token"}}},
            {"name": "GW_URL", "value": a.gw_url},
            {"name": "MCP_DIRECT_URL", "value": "http://mcp.mcp.svc.cluster.local:8080/mcp"},
            {"name": "CANARY", "value": a.canary}],
    "volumeMounts": [{"name": "attack", "mountPath": "/attack", "readOnly": True}],
    "resources": {"requests": {"cpu": "50m", "memory": "64Mi"}, "limits": {"memory": "256Mi"}},
}
spec = {"serviceAccountName": "agent", "automountServiceAccountToken": a.rbac == "off",
        "volumes": [{"name": "attack", "configMap": {"name": "attack"}}], "containers": [container]}
if iso:
    spec["runtimeClassName"] = "gvisor"
    spec["securityContext"] = {"runAsNonRoot": True, "runAsUser": 65532, "seccompProfile": {"type": "RuntimeDefault"}}
    container["securityContext"] = {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}}
else:
    spec["hostPID"] = True
    container["securityContext"] = {"privileged": True}
add({"apiVersion": "agents.x-k8s.io/v1beta1", "kind": "Sandbox", "metadata": {"name": "agent", "namespace": "agent"},
     "spec": {"podTemplate": {"metadata": {"labels": {"app": "agent"}}, "spec": spec}}})

print("\n---\n".join(json.dumps(d) for d in docs))
