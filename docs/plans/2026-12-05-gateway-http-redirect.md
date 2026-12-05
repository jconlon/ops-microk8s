# 2026-12-05 — kgateway port-80 HTTP → HTTPS redirect for every host (issue #154)

Issue: https://github.com/jconlon/ops-microk8s/issues/154

## Goal

`http://<host>.verticon.com` returns 301 → `https://<host>.verticon.com/...` for every hostname on `cluster-gateway` (192.168.0.224), not only workflows (#152). Optionally HSTS on every HTTPS route.

## Acceptance criteria

- `curl -sI http://<host>.verticon.com/x` → 301 with `Location: https://<host>.verticon.com/x` for all 17 hostnames.
- Port-80 traffic never reaches a backend (no backendRefs).
- HTTPS routes unchanged in behaviour; `just test-suite kgateway` (extended) and `just test` pass.
- Docs updated (CLAUDE.md kgateway entry, README, docs/networking.html, docs/cluster.html) — remove the "every other hostname 404s on plain HTTP" caveat.

## Status

- [x] coder
- [x] reviewer + auditor
- [x] coder round 2 — review/audit fixes: `http` listener `allowedRoutes.namespaces.from: Same`; redirect route scoped to `*.verticon.com` (bare IP / foreign Host → 404); tests derive hosts from the Gateway's HTTPS listeners, assert only the redirect attaches to port 80 and foreign hosts get 404; Grafana/Prometheus/Alertmanager external URLs → https
- [x] documenter
- [x] release Phase 1 (commit)
- [x] user gate → release Phase 2 (push + verify), 2026-12-05: pushed 29c34e6..aa6b289.
  - Redirect route: the workflows-only redirect is pruned. `kgateway-system/http-to-https-redirect` (`*.verticon.com`)
    is Accepted and ResolvedRefs. The port-80 `http` listener has `allowedRoutes.namespaces.from: Same`.
  - All 17 HTTPS hostnames: `http://<host>/probe?x=1` → 301 to `https://<host>/probe?x=1`, and the HTTPS response
    carries `strict-transport-security: max-age=31536000`. events returns 401 to an unauthenticated POST (no token sent).
  - Port 80 on 192.168.0.224: bare IP `/` → 404, and `Host: evil.example` → 404.
  - External URLs: Prometheus `web.external-url` = https://prometheus.verticon.com; Alertmanager
    `--web.external-url=https://alertmanager.verticon.com` (pod args).
  - `just test-suite kgateway`, `argo-workflows` and `argo-events`: PASS (1/1 each).
  - Grafana Multi-Attach stall: the new pod (`grafana-6db74b6558-v2knl`) stayed in Init because the RWO volume
    `pvc-9d65f904-cd39-4b2e-a805-e30212ba255c` was still attached to the old pod. Cleared by deleting the old pod
    (`grafana-75795dc5cb-z6nnk`, done by the user). The permanent fix (Recreate strategy) is in progress.
  - After that: ArgoCD `grafana` Synced/Healthy at aa6b289; https://grafana.verticon.com/api/health → 200;
    ConfigMap `root_url = https://grafana.verticon.com/`; `just pods-unhealthy` clean.
