# 2026-12-05 — ArgoCD phantom OutOfSync on cluster-scoped resources (issue #83)

Issue: https://github.com/jconlon/ops-microk8s/issues/83

## Problem

Two apps are stuck as OutOfSync while Healthy. Each shows a "ghost" duplicate entry for a cluster-scoped resource:

| App | Ghost resource | Destination namespace |
|---|---|---|
| `gpu-operator` | `nvidia.com/ClusterPolicy cluster-policy` | `gpu-operator` |
| `strimzi-kafka-operator` | CRD `kafkas.kafka.strimzi.io` | `kafka-system` |

For strimzi-kafka-operator, the web UI Health badge also shows "Unknown".

Prior findings (issue thread):
- The tracking-id annotation carries the destination namespace.
- `ignoreDifferences` did not help (tried `jq .` → ComparisonError; also tried `managedFieldsManagers`).
- The ArgoCD v3.5.1 upgrade did not fix it: PR #22325 fixes a different bug.
- The Strimzi CRD is very large (805 KB).
- A workaround was proposed but deferred: split the cluster-scoped resources into a separate Application with no namespace.

## Goal

Both apps report Synced/Healthy, with no ghost entries, and with no change to how the workloads run.

## Acceptance criteria

- `status.sync.status == Synced` for both gpu-operator and strimzi-kafka-operator, and every `.status.resources[].status` is Synced.
  - The "ghost" row in `argocd app get` comes from the last `operationState.syncResult`, so it may persist until the next sync operation; it is not a criterion.
- The strimzi-kafka-operator Health badge in the web UI is no longer "Unknown".
- The self-heal partial syncs stop (application-controller logs show no further auto-sync of these two apps).
- Phase 2 check: grep the application-controller logs for `JQ patch execution timed out`. If it appears, raise `controller.ignore.normalizer.jq.timeout` to 5s, or fall back to the `ServerSideDiff=true` compare-option.
- GPU is still allocatable on whale, and vLLM is healthy (`just test-suite gpu`, `just test-suite vllm`).
- Kafka and Strimzi are healthy (`just test-suite kafka`, `just test-suite kafka-connect`).
- `just test` is green.

## Status

- [x] researcher (2026-12-05): the cause is NOT tracking, CRD size or a ghost object.
  - The duplicate row comes from the CLI printing both `status.resources` and the last syncResult.
  - Real cause: the chart render holds a value the API server never stores, so the structured-merge diff under ServerSideApply never converges.
  - Side effect: self-heal re-applies the object every 5-15 min (25 and 18 partial syncs per 6 h).
  - gpu-operator (chart v24.9.2): `migManager.config.name` renders as null; live has the CRD default `default-mig-parted-config`.
  - strimzi (chart 1.2.0): the kafkas CRD has `...status.properties.clusterSecurity.properties: {}`, which the API server omits. Fixed upstream in 1.3.0+.
  - Fix (option A, no ownership change, nothing pruned):
    - A1: pin `migManager.config.name: default-mig-parted-config` in `gpu-operator-gitops/helm/gpu-operator-values.yaml`.
    - A2: add a narrow `ignoreDifferences` jq path on that CRD in `argoCD-apps/kafka/kafka-operator-app.yaml`.
  - Fallback: `compare-options: ServerSideDiff=true`.
  - Follow-up: the Strimzi 1.3.x upgrade, which removes A2.
- [x] user decision: not needed (no app restructuring)
- [x] coder (2026-12-05): A1 pins `migManager.config.name: default-mig-parted-config` in the gpu-operator values (offline render matches live ClusterPolicy spec, no remaining diffs); A2 adds a single jq `ignoreDifferences` path on CRD `kafkas.kafka.strimzi.io` (with the path deleted, desired spec == live); `just lint-yaml` clean, server dry-run OK.
- [ ] reviewer + auditor
- [x] coder round 2 (2026-12-05): A1 comment corrected (pin needed through v25.x; remove on chart v26+, whose template omits an empty name and where a set name selects a custom ConfigMap); dropped the redundant `default: all-disabled` (chart default still renders it; offline v24.9.2 render of the ClusterPolicy `.spec` is byte-identical, key-sorted, to live); removed a double blank line; A2 comment now says remove on Strimzi chart 1.3.0+, see #83; acceptance criteria reworded and the Phase 2 jq-timeout check added. `just lint-yaml` clean, server dry-run OK.
- [x] documenter (2026-12-05): CLAUDE.md Troubleshooting gains "ArgoCD app OutOfSync but Healthy with an empty or near-empty diff" (cause, diagnosis, fix pattern, the two #83 workarounds and their removal triggers); no other doc mentioned OutOfSync or #83.
- [x] release Phase 1 (commit) — `2abc5cb` (local, not pushed)
- [x] user gate → release Phase 2 (push + verify), 2026-12-05. Results:
  - Push: `6439378..ac245ab` (includes `2abc5cb` fix). A hard refresh of `gpu-operator`, `kafka-apps` and
    `strimzi-kafka-operator` was used. All three are Synced/Healthy at `ac245ab`, with no out-of-sync resources and no conditions.
  - `argocd app diff strimzi-kafka-operator --exit-code`: rc 0.
  - Application-controller log since the push (23:15 UTC onward): no `JQ patch execution timed out`.
  - ClusterPolicy `cluster-policy`: generation 1 (unchanged), `config.name` `default-mig-parted-config`.
  - Kafka CRD `kafkas.kafka.strimzi.io` UID unchanged (`4ca0401c-92fc-446f-a560-5d92566f4b5d`). Kafka CR `kafka-system/kafka` present (4.3.1).
  - gpu-operator pods: restart counts identical to the pre-push baseline, no new pods. Whale `nvidia.com/gpu` allocatable is 1.
  - Self-heal partial syncs over the 28 minutes after the push: 0 for `gpu-operator`, 0 for `strimzi-kafka-operator`.
    Pre-push rate for comparison: 21 and 20 in the 6 hours before the fix.
  - Tests: `just test-suite gpu` PASS 1/1, `vllm` PASS 1/1, `kafka` PASS 1/1, `kafka-connect` PASS 1/1. `just test` PASS 18/18.
    `just pods-unhealthy`: no unhealthy pods.
  - Pending user check: the strimzi-kafka-operator Health badge in the ArgoCD web UI is no longer "Unknown".
