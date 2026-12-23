# ADR 0001: the agent holds no permissions; three independent barriers

Status: proposed (23/12/2026)

## Context

An AI agent that diagnoses faults needs to read a lot of cluster state. Its input includes logs and events that anyone able to run a pod can write, so it must be treated as untrusted (prompt injection). A model can also be wrong in ways that look confident.

## Decision

- The agent pod has no Kubernetes token (`automountServiceAccountToken: false`). It reaches the cluster only through MCP tools.
- MCP tools are served by kubernetes-mcp-server in read-only mode, with a ServiceAccount bound to `view` (no Secrets).
- Every MCP call goes through agentgateway, which allows only a list of read tools per agent identity (JWT) and emits one OpenTelemetry span per call.
- The agent runs in an Agent Sandbox pod with RuntimeClass `gvisor` and Pod Security `restricted`; a NetworkPolicy allows egress only to the gateway and the model API.
- The agent proposes fixes; a person applies them.

## Consequences

- Each kind of forbidden action is stopped by at least one barrier, writes and gateway bypass by two (README, barrier matrix). Exfiltration and container escape rely on one barrier each: a known limit.
- Barriers are tested one at a time (H3), so the claim "the barrier works" is measured, not assumed.
- The agent cannot fix anything by itself, by design. Remediation automation, if ever wanted, is a separate decision.
