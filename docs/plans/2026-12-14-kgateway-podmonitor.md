# 2026-12-14: scrape kgateway Envoy proxy metrics with a PodMonitor (issue #173)

## Goal
Prometheus scrapes the `cluster-gateway` Envoy proxy pods (port `http-monitoring` 9091, `/metrics`), so gateway metrics (websocket upgrade counters, listener and upstream request stats) are queryable in Grafana Explore.

## Scope
- PodMonitor in `kgateway-gitops/resources/` (ArgoCD app `kgateway-resources`), with a `metricRelabelings` keep-list (endpoint is ~7.9k lines).
- Prometheus must select it (check `podMonitorSelector` in `monitoring/helm/prometheus-only-values.yaml`).
- Alert: websocket upgrades refused again (`envoy_http_downstream_rq_ws_on_non_ws_route` increases) in `monitoring/rules/`.
- Test: `just test-suite kgateway` checks the target is up and the upgrade counter has data.
- Out of scope: Grafana dashboard (later, if wanted).

## Known facts (researcher, 2026-12-14)
- No ServiceMonitor/PodMonitor for kgateway; no `envoy_*` series in Prometheus. Annotations `prometheus.io/scrape` are ignored (`additionalScrapeConfigs: []`).
- Metric names: `envoy_http_downstream_rq_ws_on_non_ws_route`, `envoy_http_downstream_cx_upgrades_total`, `envoy_http_downstream_cx_upgrades_active`, label `envoy_http_conn_manager_prefix="http"` (gateway-wide; port 80 and all 443 chains share the prefix).

## Known facts (coder, 2026-12-14)
- Live Prometheus `podMonitorSelector` is `matchLabels: {release: prometheus}` (chart default; the values file sets only `serviceMonitorSelector`/`ruleSelector` to `{}`), `podMonitorNamespaceSelector: {}`. The PodMonitor carries `release: prometheus` like the existing PodMonitors (cnpg, postgresql, kured), so **no change to `monitoring/helm/prometheus-only-values.yaml`**.
- One proxy pod; no NetworkPolicy in `kgateway-system`. PodMonitor job label will be `kgateway-system/cluster-gateway-proxy`.
- Series: endpoint 7786; the issue's suggested keep-list leaves 1536 (mostly histogram buckets: upstream rq_time 360, rq_per_cx 340). Final keep-list + drops of kgateway's own admin/ingress_http/prometheus HCMs, 8082/9091 listeners and `admin_port_cluster`: **~201 series** (simulated against the live endpoint), ~10 more per new backend. Per-backend latency buckets are dropped (sum/count kept); the gateway-wide downstream `rq_time` histogram is kept.
- `envoy_http_downstream_rq_ws_on_non_ws_route` = 6933 since pod start (2026-12-10) and not increasing on 2026-12-14; it and `cx_upgrades_*` exist only after their first increment.
- `kubectl apply --dry-run=server --server-side --field-manager=argocd-controller`: `.spec` of the PodMonitor and the PrometheusRule comes back identical to the source (no #83 defaults/nulls).

## Accepted risk (user decision, 2026-12-14)
Prometheus (https://prometheus.verticon.com) has no auth, so once the PodMonitor is live anyone on the LAN can read per-backend request rates, latency and 4xx/5xx counts, including the vLLM and Argo Events webhook 401 rates. These are aggregate counts only (no hostnames, paths, client IPs or headers). Accepted; noted in the PodMonitor header.

## Review follow-ups (coder, 2026-12-14)
- `KgatewayWebsocketUpgradeRejected` now also catches the restart case: a second branch fires when the counter series exists now but not 30 min ago (`unless ... offset 30m`), limited by `and on(namespace, pod) (envoy_server_uptime < 1800 or envoy_server_live offset 30m)` so it does not fire on the first PodMonitor deploy for the existing 6933 series (or after a Prometheus data gap). `+ 0` drops `__name__` so both branches give the same alert label set. Reasoning is in the rule comment. Validated as a GET query: parses, 0 series.
- The `kgateway-alert-expressions-evaluate` test step now runs the exact rule expression (no widened threshold).
- PodMonitor header: `xds_cluster` upstream series kept on purpose; `envoy_listener_ssl_certificate_expiration_unix_time_seconds` dropped on purpose (cert expiry is #159); accepted LAN-readability risk.

## Status
- [x] coder: implement (PodMonitor `kgateway-gitops/resources/podmonitor-gateway-proxy.yaml`, rules `monitoring/rules/kgateway-alerts.yaml`, 5 new steps in `tests/kgateway/chainsaw-test.yaml`)
- [x] reviewer + auditor (no blocking findings)
- [x] documenter (CLAUDE.md, README.md, docs/networking.html, docs/notifications.html, .claude/skills/kgateway/SKILL.md)
- [x] release Phase 1 (commits 598a678, dddefb2)
- [x] gate: user confirms push (2026-12-14)
- [x] release Phase 2 (push 9260701..dddefb2, sync, verify): `kgateway-resources` and `cluster-rules` Synced + Healthy at dddefb2, no OutOfSync resources. Prometheus: target `kgateway-system/cluster-gateway-proxy` up for the one proxy pod, 207 series, `envoy_http_downstream_cx_upgrades_total` scraped, `envoy_server_live` = 1. Rules group `kgateway` loaded (health ok); `KgatewayWebsocketUpgradeRejected` and `KgatewayProxyMetricsAbsent` inactive. `just test-suite kgateway` PASS. Note: the first Prometheus check came back empty because the target had not been scraped yet; it was up after about 2.5 min. Follow-up: #174 (NetworkPolicy for port 9091)
