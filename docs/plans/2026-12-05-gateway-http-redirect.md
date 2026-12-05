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
- [ ] user gate → release Phase 2 (push + verify)
