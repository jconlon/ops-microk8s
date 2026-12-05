# 2026-12-04 — argo-server unauthenticated on LAN (issue #152)

Issue: https://github.com/jconlon/ops-microk8s/issues/152

## Goal

argo-server is reachable only through kgateway (`https://workflows.verticon.com`), and its UI/API require authentication.

## Acceptance criteria

- `192.168.0.209:2746` no longer answers; the IP is free in MetalLB.
- An unauthenticated request to `https://workflows.verticon.com/api/v1/workflows/argo-workflows` gets 401.
- The argo CLI, `ops ci`, the chainsaw suites and `just test-build-e2e` still work (authenticated).
- `just test-suite argo-workflows`, `argo-events`, `kgateway` and `just test-build-e2e` pass.
- Docs updated (CLAUDE.md, README.md, docs/*.html, stale Caddy comment in the values file).

## Status

- [x] researcher (2026-12-04): only tests/argo-workflows and docs use .209; argo CLI, ops ci, test-build-e2e
  and the git-push Sensor run in kube mode (unaffected). No OIDC provider exists. argo CLI via kgateway needs
  ARGO_HTTP1=true. values.yaml sets --auth-mode=server twice (authModes + extraArgs).
- [x] user decisions (2026-12-04): auth mode `client` only; dedicated `argo-ui` SA + scoped Role, token via
  `kubernetes.io/service-account-token` Secret (GitOps, no GSM); keep kube-mode CLI, ship `ops argo token`
  (copies `Bearer <token>` to clipboard); one release (ClusterIP + client auth + SA + tests + docs).
- [x] coder (2026-12-04): values (client, ClusterIP), argo-ui-token.yaml, scripts/argo.nu + `ops`/justfile, tests
- [x] reviewer + auditor round 1 (2026-12-04): no blocking findings; non-blocking N1-N7 → round 2
- [x] coder round 2 (2026-12-04): reviewer/auditor non-blocking fixes: NodePort assertions + port-32056
  probe, invalid-token test, narrower argo-ui Role, read-only argo-events Role, artifact-download note
  (revisit with #144), xclip `-loops 1`, port-80 → HTTPS redirect + HSTS for workflows.verticon.com
  (port 80 404s for every other host: gateway-wide gap, follow-up). NetworkPolicy (N5) left as follow-up.
- [x] documenter (2026-12-04): CLAUDE.md, README.md, scripts/README.md, docs/cluster.html, docs/index.html, docs/networking.html, docs/ci-webhook-auth.html
- [x] coder round 3 (2026-12-04): argo-ui Role `pods: delete` (client-mode retry deletes pods), argo-events
  Role read-only intent documented (GitOps-managed; UI create/edit 403 after #144), NodePort-32056 probe uses
  curl exit codes (7 = closed, HTTP = FAIL, timeout = WARNING; ≥1 node must refuse) and skips if another
  Service owns 32056, `ops argo token` checks xclip before reading the Secret.
- [ ] release Phase 1 (commit)
- [ ] user gate → release Phase 2 (push + verify)
