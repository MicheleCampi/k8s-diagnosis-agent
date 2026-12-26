#!/usr/bin/env bash
# Scratch: optionally drop CoreDNS caching, then log Envoy's ext_proc hosts and the EPP pod IPs every second.
N=e2e-coordinator-tests-control-plane
k() { docker exec -i "$N" kubectl --kubeconfig /etc/kubernetes/admin.conf "$@"; }
until docker ps --format '{{.Names}}' | grep -qx "$N" && k -n kube-system get cm coredns >/dev/null 2>&1; do sleep 2; done
echo "$(date -u +%T) cluster up"
k -n kube-system get cm coredns -o jsonpath='{.data.Corefile}'
if [ "${NOCACHE:-}" = yes ]; then
  k -n kube-system get cm coredns -o yaml | sed '/^ *cache [0-9]*$/d' | k apply -f -
  k -n kube-system rollout restart deploy coredns
  k -n kube-system rollout status deploy coredns --timeout=120s
  echo "$(date -u +%T) coredns without cache:"
  k -n kube-system get cm coredns -o jsonpath='{.data.Corefile}'
fi
while true; do
  ts=$(date -u +%T)
  for p in $(k get pods -A -l app=envoy -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}' 2>/dev/null); do
    k get --raw "/api/v1/namespaces/${p%/*}/pods/${p#*/}:19001/proxy/clusters" 2>/dev/null \
      | grep -E '^ext_proc_epd::[0-9.]+:9002::(health_flags|rq_active|rq_error|cx_connect_fail)::' | sed "s/^/$ts /"
  done
  k get pods -A -l app=e2e-epp -o jsonpath='{range .items[*]}{.metadata.name} {.status.podIP} {.metadata.deletionTimestamp}{"\n"}{end}' 2>/dev/null | sed "s/^/$ts pod /"
  sleep 1
done
