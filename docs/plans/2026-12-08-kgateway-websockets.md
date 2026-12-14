# 2026-12-08: enable websocket upgrades on kgateway, deny Prometheus write methods (issue #166)

Issue: https://github.com/jconlon/ops-microk8s/issues/166. Found in the #158 research (route timeouts).

## Goal
1. Envoy stops rejecting websocket handshakes (403, empty body) on every host. Grafana Live, Loki live tail (`logcli --tail`), Hasura subscriptions and the Jellyfin client socket work through `cluster-gateway`.
2. The unauthenticated `prometheus.verticon.com` route can no longer trigger the lifecycle endpoints (`POST`/`PUT` `/-/quit` and `/-/reload`), whatever the path encoding.

## Acceptance criteria (from the issue, adjusted)
- A websocket handshake through the gateway returns 101 for Grafana Live and Loki tail.
- `http.http.downstream_rq_ws_on_non_ws_route` stops increasing (manual post-deploy check, below).
- `just test-suite kgateway` asserts a 101 upgrade (Grafana Live) and that an upgraded Loki tail outlives the 15 s route timeout.
- Prometheus: `POST` outside `/api/v1` gets 403 from the gateway; `POST /api/v1/query` still works; `GET` is unchanged.
- **No HTTPRoute timeout changes** (the issue asked to consider them; the research shows they are not needed).
- Docs: kgateway skill gotcha, CLAUDE.md, `docs/networking.html` (documenter, later).

## Key facts (researcher, 2026-12-07)
- kgateway v2.3.5 / Envoy 1.37.5. No ListenerPolicy, HTTPListenerPolicy, TrafficPolicy, DirectResponse or GatewayParameters existed. Every HCM had no `upgrade_configs`.
- API: `ListenerPolicy` (`gateway.kgateway.dev/v1alpha1`), `spec.default.httpSettings.upgradeConfig.enabledUpgrades: ["websocket"]`, targeting Gateway `cluster-gateway`, same namespace. `HTTPListenerPolicy` is deprecated. `perPort` replaces `default` entirely for its port; not used.
- **No per-route switch** in v2.3.5: TrafficPolicy has no upgrade field, and `upgradeConfig` is only a list of names (no `enabled: false`), so gateway-wide is the only form.
- **No RFC 8441** (websocket over h2): the CRD's `http2ProtocolOptions` has no `allowConnect`. Browsers fall back to a separate HTTP/1.1 connection. A later kgateway upgrade can add it.
- **The route timeout does not cut upgraded streams:** Envoy arms `RouteAction.timeout` only after the full downstream request is received; an upgrade request never ends (Envoy FAQ, timeouts). Not tested live before the change; test `websocket-loki-tail-survives-15s` proves it on Loki (15 s default). Fallback if it fails (later decision, not implemented): separate per-path rules with their own timeouts.
- **Stream idle timeout (5 min default) still applies** to upgraded streams; ping/keepalive frames count as activity (Grafana Live ~25 s, Hasura 5 s). The Loki gateway nginx has `proxy_read_timeout 600`.
- Websocket users: Grafana `/api/live/ws` (anonymous Viewer; checks Origin == Host, else 400), Loki `/loki/api/v1/tail` (no auth; `query` required), Hasura `/v1/graphql` (handshake open, subscriptions need the admin secret in `connection_init`), Jellyfin `/socket` (token), pgAdmin `socket.io` (login; not probed). ArgoCD exec is off.
- **Prometheus bypass:** Envoy normalizes `%71`, `%2D`, dot segments and `//`, but keeps `%2F` unchanged (`path_with_escaped_slashes_action` unset, not exposed in v2.3.5). Go decodes it: `GET /-%2Fquit` → 405 "Only POST or PUT requests allowed" from the quit handler. So a path-only block on `/-/quit` is bypassable; the block is method-based instead.
- Prometheus: `--web.enable-lifecycle` on (operator config-reloader uses `http://127.0.0.1:9090/-/reload` inside the pod, unaffected); admin API off (`enableAdminAPI: false`); no remote-write receiver.
- DirectResponse: must be in the route's namespace, referenced only via an `ExtensionRef` filter, cannot share a rule with backendRefs (500 + route error), has no status of its own.

## Changes (uncommitted)
- New `kgateway-gitops/resources/listenerpolicy-websocket.yaml`: ListenerPolicy `kgateway-system/cluster-gateway-listeners`, `default.httpSettings.upgradeConfig.enabledUpgrades: [websocket]`.
- New `kgateway-gitops/resources/httproutes/prometheus-deny-directresponse.yaml`: DirectResponse `monitoring/prometheus-deny-write`, status 403, short body.
- `kgateway-gitops/resources/httproutes/prometheus-httproute.yaml`: existing `/` rule unchanged (still `rules[0]`, 5m, HSTS); new rule `api-post` (PathPrefix `/api/v1` + POST → Prometheus, HSTS, 5m); new rule `deny-write` (PathPrefix `/` + POST, PathPrefix `/` + PUT → ExtensionRef DirectResponse, no backendRefs, no HSTS).
- `tests/kgateway/chainsaw-test.yaml`: steps `prometheus-write-methods-denied` (now also asserts the precondition: the Prometheus pod args have no `--web.enable-admin-api`, `--web.enable-remote-write-receiver` or `--web.enable-otlp-receiver`), `websocket-upgrade-grafana-live`, `websocket-loki-tail-survives-15s` (prints `%{time_total}`; a non-28 exit at about 15 s = gateway route timeout, at any other time = the backend closed it) and `websocket-upgrade-denied-without-auth` (unauthenticated upgrade to vLLM `/v1/realtime`, `/v1/chat/completions` and Kafka UI `/` must not get 101). The deny and websocket-positive steps fail until the change is live.
- All three manifests pass `kubectl apply --dry-run=server --server-side --field-manager=argocd-controller`, and the server returns each `.spec` unchanged (no defaults, nulls or empty maps), which is also the #83 phantom-OutOfSync evidence. All are picked up by ArgoCD app `kgateway-resources` (`path: kgateway-gitops/resources`, recurse); no Application change.

## Blast radius
- The ListenerPolicy rewrites the HTTP connection manager of **all 17 filter chains** on `listener~443` (and the one on `listener~80`). Envoy drains the replaced chains: old connections get GOAWAY / `Connection: close` and are closed at the latest after `drain_time` (600 s). New connections get the new config at once. No pod restart.
- Effect: one reconnect of every open SSE tab and keep-alive connection; any single request running longer than about 10 min (Harbor push, S3 transfer, Jellyfin stream) may be cut once. **Deploy at a quiet time.**
- Upgrades become possible on every route. New long-lived sockets on unauthenticated hosts: Loki tail (same exposure as the existing query API), Grafana anonymous. The route timeout does not bound websocket lifetime anywhere; only the 5 min idle timeout and the backend do. Acceptable on the LAN-only gateway.
- Prometheus: any external tool that POSTs/PUTs outside `/api/v1` through `prometheus.verticon.com` breaks (none known; Grafana uses the in-cluster URL). A future remote-write or OTLP receiver would need an allow rule.

## Encoded-path probe results (reviewer + auditor, 2026-12-07, GET only)
All probes were GETs through the gateway to the side-effect-free `/-/healthy` (or GET to `/-/quit`, which never acts); no POST or PUT was sent to any lifecycle path.
- `/-%2Fhealthy` → **200**; `/-%2Fquit`, `/-%2freload` → 405 from the lifecycle handler. The path-only bypass is confirmed, which is why the deny is method-based.
- `/api/v1/../../-/healthy` → 200: Envoy normalizes dot segments before routing, so a POST would match `deny-write`. `//-/healthy` → 200 (merge_slashes; a POST is denied). `/-/healthy/` → 301.
- `/api/v1/..%2f..%2f-%2fhealthy`, `/api/v1/%2e%2e%2f%2e%2e%2f-%2fhealthy`, `/api/v1/..%5c..%5c-%5chealthy`, `/api/v1/query/..%2f..%2f..%2f-%2fhealthy` → **404**: they stay in Prometheus's `/api/v1` router.
- `/api/v1%2f..%2f..%2f-%2fhealthy` (and `/api/v1%2F..%2F..%2F-%2Fquit`) → **301** to `/-/healthy` / `/-/quit`: Go's ServeMux clean-path redirect, handler not run. The path does not match the `/api/v1` path-element prefix anyway, so a POST hits `deny-write`; a client that re-POSTs the redirect gets 403.
- Lowercase `post` is not matched by `deny-write` but reaches Prometheus, whose router registers only `POST`/`PUT` (case-sensitive) → 405. Neither Envoy nor Prometheus honours `X-HTTP-Method-Override`. Case variants of the path (`/API/v1`, `/-/QUIT`) do not match `api-post`.
- `/federate` is GET-only and read-only (unchanged exposure).
- **Conclusion:** the deny is complete for `/-/quit` and `/-/reload` while the admin API and the remote-write/OTLP receivers stay off (Prometheus v3.4.2 args verified; the test now asserts it).

## Accepted risks
- **Unauthenticated long-lived resource holders** (LAN only): anyone can hold Loki's tail slots (`max_concurrent_tail_requests`, default 10 per tenant; `tail_max_duration`, default 1h) and starve `logcli --tail` and Grafana Explore Live; Loki's own frames keep the 5 min idle timeout from firing. An anonymous client can use up Grafana Live's connection cap (default 100). Envoy has no per-client connection or stream limit. No new data becomes reachable (same as the existing query APIs / Viewer role).
- **101-tunnel smuggling pattern** (informational): after an upstream 101, Envoy stops parsing HTTP on the connection, so a backend endpoint that lets the client choose a 101 response would let raw requests bypass route rules. No such endpoint is known on any backend; Prometheus has none.
- **Drain on all 18 HCMs** (17 on 443 + 1 on 80), on deploy and again on rollback: see Blast radius. Deploy at a quiet time.
- **No HSTS on the 403** from `deny-write`: harmless, HSTS is per host and set on every backend response.
- **Brief fail-closed 500 window during sync:** if ArgoCD applies the HTTPRoute before the DirectResponse, POSTs outside `/api/v1` get 500 for a few seconds; nothing reaches the backend.

## Follow-ups (not part of #166)
- Alertmanager (`alertmanager.verticon.com`, no auth) serves POST `/-/reload` and POST `/api/v2/silences`: anyone on the LAN can silence every alert (#159 cert alerts included). Candidate for the same DirectResponse method-deny pattern; open an issue.
- Check which Loki admin paths the gateway's nginx exposes through `loki.verticon.com` (`/flush`, `/ingester/shutdown`), **GET only**.
- Optional: a positive-allowlist method policy for Prometheus (GET/HEAD/OPTIONS + POST under `/api/v1`, everything else 403), defence in depth.
- Optional: set Loki `limits_config.max_concurrent_tail_requests` and Grafana `[live] max_connections` explicitly.

## Release checklist
1. Pick a quiet time (no Harbor pushes, S3 syncs or Jellyfin streams running).
2. Baseline: `kubectl port-forward -n kgateway-system deploy/cluster-gateway 19000:19000`, then:
   - `curl -s 'localhost:19000/stats?filter=ws_on_non_ws'` and note the value (optional);
   - save the HCM of one 443 filter chain from `curl -s 'localhost:19000/config_dump?resource=dynamic_listeners'` (e.g. the `prometheus.verticon.com` chain, `jq` to its `envoy.filters.network.http_connection_manager` `typed_config`) to a file in the scratchpad.
3. Commit and push. Wait for `kgateway-resources` to be Synced/Healthy at the new revision (`ops argocd`); check no #83-style phantom OutOfSync on the prometheus route.
4. `kubectl get listenerpolicy -n kgateway-system cluster-gateway-listeners -o yaml`: status/ancestors Accepted (if reported). `kubectl get httproute prometheus -n monitoring -o yaml`: Accepted and ResolvedRefs True.
5. `just test-suite kgateway`: all steps pass, including the four new ones.
5a. Compare the same 443 filter chain's HCM with the step 2 baseline (same port-forward and `jq`): the only difference is the added `upgrade_configs` (`upgrade_type: websocket`); `use_remote_address`, `normalize_path` and `merge_slashes` are still set. Anything else changed → investigate before closing (path normalization protects every other route).
6. Manual: the counter `http.http.downstream_rq_ws_on_non_ws_route` (port-forward as in step 2, `/stats?filter=ws_on_non_ws`) stops increasing: read it, use Grafana in a browser for a few minutes, read it again.
7. Manual smoke: Grafana dashboard live updates; Explore → Loki → Live; `logcli query --tail '{job="syslog"}'` against https://loki.verticon.com (optional).
8. Documenter pass: CLAUDE.md kgateway bullet, `docs/networking.html`, `.claude/skills/kgateway/SKILL.md` gotcha.
9. Comment on #166 with results; the user decides on closing.

## Rollback
Revert the commit and push. Deleting the ListenerPolicy triggers the same 17-chain drain. The Prometheus rules can be reverted independently (removing the two rules and the DirectResponse).

## Status
- 2026-12-08: research done; coder change made (uncommitted), dry-runs pass, lint clean. Review and audit: nothing blocking; round 2 fixes applied (Loki test timing, precondition guard, negative websocket probes, plan records). Awaiting release.
- [x] release Phase 1 (commit only, not pushed): `76e4c14` feat (ListenerPolicy websocket upgrades, Prometheus POST/PUT deny except POST /api/v1, tests, docs). Affected ArgoCD app: `kgateway-resources` (on push). Phase 2 (push, sync, verify, Prometheus write-method checks, Envoy HCM baseline compare) is open.
- 2026-12-14: Phase 2 state (read-only researcher check). `76e4c14` (feat) and `a43df90` (docs) are on origin/main. **They were pushed without the planned gate:** no quiet time was chosen (step 1) and no Envoy HCM baseline was taken (step 2), so step 5a could only check current values, not a diff.
  - [ ] Step 1 quiet time: skipped.
  - [ ] Step 2 baseline: skipped (no saved HCM, no counter value from before the change).
  - [x] Step 3: ArgoCD `kgateway-resources` Synced/Healthy at `a43df90`; sync finished 2026-12-13T19:15:01Z (previous deployed revision `e79deca`, 2026-12-06). No resource OutOfSync, no #83 phantom OutOfSync on the prometheus route.
  - [x] Step 4: ListenerPolicy `kgateway-system/cluster-gateway-listeners` (`enabledUpgrades: [websocket]`, target `cluster-gateway`) Accepted=True, Attached=True. HTTPRoute `monitoring/prometheus` Accepted=True, ResolvedRefs=True. DirectResponse `monitoring/prometheus-deny-write` (403) Accepted and Attached.
  - [x] Step 5: `just test-suite kgateway` PASS (63 steps), including `prometheus-write-methods-denied`, `websocket-upgrade-grafana-live`, `websocket-loki-tail-survives-15s` and `websocket-upgrade-denied-without-auth`. Full `just test`: 19/19 suites passed.
  - [x] Step 5a (current values only, no baseline to compare): the Envoy config dump has 18 HCMs (1 on listener 80, 17 filter chains on 443); all have `upgrade_configs: [{upgrade_type: websocket}]`, `use_remote_address: true`, `normalize_path: true`, `merge_slashes: true`.
  - [x] Step 6: first read ~17:11–17:14 UTC: `downstream_rq_ws_on_non_ws_route` = 6933 (cumulative since the gateway pod started, before the change), `downstream_cx_upgrades_total` = 6. Re-read by the user during the step 7 Live tail (2026-12-14, via `kubectl get --raw /api/v1/namespaces/kgateway-system/pods/<pod>:9091/proxy/metrics`): `envoy_http_downstream_rq_ws_on_non_ws_route` still 6933 (unchanged since before the ListenerPolicy attached 2026-12-13T19:15Z), `envoy_http_downstream_cx_upgrades_total` rising (6, then 13), `envoy_http_downstream_cx_upgrades_active` ≥ 1 while the tail was open. Pass. These counters are gateway-wide (port 80 and all 443 chains share stat prefix `http`), so the per-listener breakdown is not available. They are not scraped by Prometheus yet: follow-up #173 (PodMonitor).
  - [x] Step 7: user signed in to https://grafana.verticon.com as admin (the password is in GSM since #160; an old one is rejected), opened Explore → Loki → Live tail; it streamed through the gateway. Pass.
  - All release steps verified except 1 and 2 (skipped: pushed without the gate).
  - [x] Step 8: documenter pass. CLAUDE.md (kgateway bullet), `docs/networking.html` and `.claude/skills/kgateway/SKILL.md` already cover #166 (websocket ListenerPolicy, Prometheus write-method deny, accepted risks); no change needed.
  - [x] Step 9: results commented on #166. Closing the issue is the user's call.
  - Cluster otherwise healthy after mullet's scheduled kured reboot (~07:34 UTC 2026-12-14).
