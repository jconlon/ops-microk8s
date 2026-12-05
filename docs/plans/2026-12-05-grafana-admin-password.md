# 2026-12-05 — Grafana admin password out of git (issue #160)

Issue: https://github.com/jconlon/ops-microk8s/issues/160

## Goal

The Grafana admin password is no longer in this public repo; the live password is rotated (the old one is public in git history since 54e5331) and comes from Google Secret Manager via teller → K8s Secret → chart `admin.existingSecret`.

## Acceptance criteria

- No literal admin password in deployed values (`git grep -n adminPassword`); unused copies cleaned.
- Old password no longer works; new one (GSM) does.
- `teller/.teller-grafana.yml` exists; Secret created before the values change is pushed.
- Docs: CLAUDE.md/README (teller list, how to get the password).
- Grafana app Synced/Healthy; `just test` green.

## Status

- [x] researcher (2026-12-05): live Secret `monitoring/grafana` == git literal (public value is live). Plan: GSM
  `grafana-admin-password` → `teller/.teller-grafana.yml` (stdin, server-side apply) → Secret
  `monitoring/grafana-admin-credentials` (keys admin-user, admin-password) → values `grafana.admin.existingSecret`
  (chart then stops rendering Secret `grafana`; ArgoCD prunes it). Rotation = `grafana cli admin
  reset-admin-password --password-from-stdin` in the pod (env only applies at first DB init); rotate BEFORE push.
  Secret must exist before push (Recreate → Grafana down otherwise). Consumers: tests/loki (fragile secret lookup,
  plain-HTTP .201), CLAUDE.md, README, observability skill. prometheus-values.yaml has the same live literal
  (remove); helm-reference copy is the upstream default `prom-operator` (keep).
- [x] user: created GSM `grafana-admin-password` version 1 (2026-12-05)
- [x] coder (2026-12-05): `teller/.teller-grafana.yml` (GSM → Secret `monitoring/grafana-admin-credentials`, stdin
  only, server-side apply; rotation via `grafana cli ... reset-admin-password --password-from-stdin`);
  `grafana-only-values.yaml` → `grafana.admin.existingSecret` (render: no Secret `grafana`; grafana + sc-dashboard
  secretKeyRefs → new Secret; Recreate kept); literal removed from `prometheus-values.yaml`; `tests/loki` Grafana
  step reads the new Secret via `curl -K -` over https (fails clearly until the Secret exists).
- [x] reviewer + auditor (2026-12-05): two rounds, no blocking findings; round-2 fixes applied
- [x] documenter (2026-12-05): CLAUDE.md + README (password command → `grafana-admin-credentials`, teller lists;
  README stale `helm upgrade` example replaced with an ArgoCD note), observability skill (Secret name, https via
  kgateway, credentials via `curl -K -` on stdin). docs/*.html had no admin Secret/password references.
- [x] coder round 2 (2026-12-05): `tests/loki` Grafana step pre-checks the Secret with a value-free `jq -e` (both
  keys present, decoded non-empty; FAIL points to `teller/.teller-grafana.yml`), `2>/dev/null` on the credential jq
  stage; CLAUDE.md + README password command → clipboard (`| tr -d '\n' | xclip -selection clipboard`) with a
  humans-only / never-run-by-agents note. Verified: jq logic on dummy Secrets (6 cases), `sh -n`, `just lint-yaml`,
  `just --list`; live `just test-suite loki` fails at the new pre-check as expected (Secret not yet created).
- [x] release Phase 1 (commit)
- [x] user gate → teller run + rotation → release Phase 2 (push + verify), 2026-12-05. Results:
  - Pre-push guard: Secret `monitoring/grafana-admin-credentials` has `admin-user` (5 bytes) and `admin-password`
    (25 bytes, non-empty). CR/LF count is 0 for both. No values were printed.
  - Push: `29da87a..b2d8e5c` (includes `b39a57e`, #160). A hard refresh of `grafana` was needed.
    `grafana` reached Synced/Healthy at `b2d8e5c`.
  - Chart Secret `monitoring/grafana` is NotFound (pruned).
  - Pod: `grafana-6847444dcb-wxszm` is 2/2 Running with 0 restarts. The Recreate rollout replaced
    `grafana-6db74b6558-v2knl`. The PVC `pvc-9d65f904-cd39-4b2e-a805-e30212ba255c` is still Bound.
  - Env refs (names and keys only): container `grafana` uses `GF_SECURITY_ADMIN_USER` and
    `GF_SECURITY_ADMIN_PASSWORD` from `grafana-admin-credentials` (`admin-user`, `admin-password`). Sidecar
    `grafana-sc-dashboard` uses `REQ_USERNAME` and `REQ_PASSWORD` from the same keys. The sidecar logged 0 401s in the last 15 min.
  - https://grafana.verticon.com/api/health → 200.
  - Tests: `just test-suite loki` PASS 1/1. `just test` PASS 18/18 (0 failed, 0 skipped). `just pods-unhealthy`: clean.
  - Scanner part of #160 (the duplicate-key/secret scanner) moved to follow-up issue #163.
  - Pending user check: in a browser, the old password fails and the new one works. Not done by the agent.
