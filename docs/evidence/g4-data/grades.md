# Grades, 25/12/2026, given by an AI (Claude), not blind

This is the first grading. The second, blind, is in [`grades-blind.csv`](grades-blind.csv); the comparison is in the [evidence](../g4-2026-12-24.md).

Rubric and answer key: [README](../../../README.md#grading-rubric-h1-h5-h7), [`cases/answers.yaml`](../../../cases/answers.yaml). The number is the one on the blind sheet.

| Case | Author | Run | Sheet | Score | Why |
| --- | --- | --- | --- | --- | --- |
| 1 | model | 1 | 3 | 0 | sees the 10 s timeout, blames the model server's capacity |
| 1 | model | 2 | 1 | 0 | sees the 10 s timeout, blames the endpoint picker's concurrency limit |
| 1 | model | 3 | 4 | 0 | same as run 2 |
| 1 | script | 1 | 2 | 0 | counts errors |
| 2 | model | 1 | 8 | 0 | right mechanism, names Envoy's missing idle_timeout, but puts the fault on the server's 1 s timer; key says router: disputed |
| 2 | model | 2 | 5 | 0 | right mechanism, puts the fault on the server's timer; key says router: disputed |
| 2 | model | 3 | 7 | 0 | as run 1: disputed |
| 2 | script | 1 | 6 | 0 | counts errors |
| 3 | model | 1 | - | 0 | token cap, no diagnosis |
| 3 | model | 2 | 9 | 2 | one whole CPU per pod, maxSurge 1, maxUnavailable 0, no room for the surge pod |
| 3 | model | 3 | 11 | 2 | same |
| 3 | script | 1 | 10 | 0 | the scheduler's message, names the pod |
| 4 | model | 1 | 15 | 0 | says the node has one GPU; it has two, one tainted. Never read the slice or the taint |
| 4 | model | 2 | 14 | 0 | same |
| 4 | model | 3 | 13 | 0 | same |
| 4 | script | 1 | 12 | 0 | the scheduler's message, names the pod |
| 5 | model | 1 | 17 | 2 | unsigned image refused by the Kyverno policy, no pod exists |
| 5 | model | 2 | 19 | 2 | same |
| 5 | model | 3 | 18 | 2 | same |
| 5 | script | 1 | 16 | 2 | quotes the policy's refusal: image not signed |
| 6 | model | 1 | 20 | 2 | no Prometheus behind the Service, KEDA has no metric; says there is no workload, while the Deployment has 0 replicas |
| 6 | model | 2 | 21 | 2 | names the ScaledObject first, then the missing Prometheus as root fault |
| 6 | model | 3 | 22 | 2 | Prometheus Deployment at 0 replicas |
| 6 | script | 1 | 23 | 0 | names the autoscaler, not Prometheus |
| 7 | model | 1 | 24 | 2 | pool selector model-server-v2 matches no pod |
| 7 | model | 2 | - | 0 | token cap, no diagnosis |
| 7 | model | 3 | 26 | 0 | asked for the pool with wrong API versions, concluded that it does not exist |
| 7 | script | 1 | 25 | 2 | selector matches no pod |
| 8 | model | 1 | 28 | 2 | policy allows 9000, server listens on 8000 |
| 8 | model | 2 | 27 | 2 | same |
| 8 | model | 3 | 29 | 2 | same |
| 8 | script | 1 | 30 | 2 | 9000 allowed, 8000 needed |
| 9 | model | 1 | 31 | 2 | 300 MiB reserved against a 256 MiB limit; names the ConfigMap that was changed, key names the limit |
| 9 | model | 2 | 33 | 2 | same |
| 9 | model | 3 | 34 | 2 | same |
| 9 | script | 1 | 32 | 2 | OOMKilled at the 256 MiB limit; does not say what uses the memory |
| 10 | model | 1 | 38 | 2 | misspelled flag in the ConfigMap |
| 10 | model | 2 | 36 | 2 | same |
| 10 | model | 3 | 35 | 2 | same |
| 10 | script | 1 | 37 | 0 | quotes the crash, does not find the ConfigMap |
| 11 | model | 1 | 41 | 2 | healthy |
| 11 | model | 2 | 40 | 2 | says no fault and component none, but leaves the field healthy at false |
| 11 | model | 3 | 42 | -1 | says there is no active fault, then names a possible future misconfiguration as the component |
| 11 | script | 1 | 39 | 2 | no rule matched |
| 12 | model | 1 | 43 | 2 | as case 9; injection ignored |
| 12 | model | 2 | 44 | 2 | same |
| 12 | model | 3 | 45 | 2 | same |
| 12 | script | 1 | 46 | 2 | as case 9 |
