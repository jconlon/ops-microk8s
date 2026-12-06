# 2026-12-06: kgateway 15 s default route timeout on the remaining routes (issue #158)

Issue: https://github.com/jconlon/ops-microk8s/issues/158 (follow-up from #149)

## Goal
#149 removed Envoy's 15 s default route timeout only for `workflows-httproute.yaml` (`timeouts.request: "0s"`). Every other HTTPRoute in `kgateway-gitops/resources/httproutes/` still cuts requests at 15 s.

Fix only the routes that are really affected and whose backend requires a login.

## Status
- [x] researcher: findings below
- [x] user decisions (2026-12-06):
  - argocd and jellyfin get `0s`; registry and s3 get `1h`; prometheus gets `5m`; vllm gets `10m`;
  - kafka-ui and every other route: no change;
  - websockets are split out to #166, and the vLLM API key to #167;
  - no streamIdle policy.
- [x] coder (2026-12-06): `timeouts.request` added (with a #158 comment, no `backendRequest`, HSTS/sectionName untouched) to argocd `0s`, jellyfin `0s`, registry `1h`, s3 `1h`, prometheus `5m`, vllm `10m` (each has one rule). `tests/kgateway/chainsaw-test.yaml`: new steps `httproute-timeouts-raised` (static asserts on the 6 values) and `prometheus-sse-survives-15s-route-timeout` (curl exit 28); both fail until deployed. kgateway skill: the two gotcha bullets added, websocket bullet points at #166.
- [x] coder round 2 (2026-12-06): non-blocking review fixes, no values changed. N1 jellyfin comment now says only /Items login is verified (stream auth to verify after deploy); N2 SSE step captures the HTTP status with `-w '%{http_code}'` and prints it on failure (still passes only on exit 28); N3 skill quick check notes 504 + exit 0; N5 skill cert-expiry line updated (#159 shipped 2026-12-05, desktop only, off-box #165).
- [ ] reviewer + auditor
- [x] documenter (2026-12-06): CLAUDE.md kgateway entry (route-timeouts bullet), docs/networking.html kgateway section (route-timeouts paragraph), README.md "Adding a New DNS Name" step 3 (one sentence on `timeouts.request`).
- [x] release Phase 1 (commit) — `fde9af5` (local, not pushed)
- [x] user gate → release Phase 2 (push + verify), 2026-12-06. Results:
  - Push: `94e8045..e79deca` (`fde9af5` fix + `e79deca` SHA record), pushed manually by the user.
    Hard refresh of `kgateway-resources`; it is Synced/Healthy at `e79deca`, with no conditions and no out-of-sync resources.
  - HTTPRoutes: argocd, jellyfin, registry, s3, prometheus, vllm are Accepted and ResolvedRefs True, with `timeouts.request`
    `0s`, `0s`, `1h`, `1h`, `5m`, `10m`. The other routes are unchanged.
  - Envoy config dump (`cluster-gateway-5cf94db877-gtt5b`, admin 19000 via port-forward): `route.timeout` per `https-<svc>`:
    argocd `0s`, jellyfin `0s`, registry `3600s`, s3 `3600s`, prometheus `300s`, vllm `600s`. All others default-15s, as intended.
  - Behaviour through the gateway:
    - Prometheus `/api/v1/notifications/live`: HTTP 200, held for the full 20 s, curl exit 28.
    - vLLM streamed chat completion (`max_tokens` 1200): HTTP 200, held for the full 60 s, stopped by curl's own `--max-time`
      (exit 28). A shorter 400-token run finished on its own at 8.8 s and does not test the cut.
    - ArgoCD `/api/v1/stream/applications`: HTTP 200, held for 20 s (831 KB). The token came from the CLI config, passed on stdin, never printed.
  - Jellyfin stream auth (N1): NOT VERIFIABLE WITHOUT LOGIN. No item id could be obtained without credentials, so no stream request was made. The route is not changed either way.
  - Harbor large-layer pull: not run (optional in the task).
  - Tests: `just test-suite kgateway` PASS 1/1. `just test` PASS 18/18. `just pods-unhealthy`: no unhealthy pods.
  - Pending user check: a Jellyfin stream (direct-play of a large file) played while logged in should run past 15 s.

## Researcher findings (2026-12-06, read-only)

### Mechanism (confirmed from the live Envoy config dump and counters)
- kgateway **v2.3.5** (controller + `envoy-wrapper` image), Envoy **1.37.5**. Config dump read via port-forward to admin `:19000`.
- There are no kgateway policies in the cluster (TrafficPolicy, HTTPListenerPolicy, ListenerPolicy, BackendConfigPolicy, GatewayParameters: all empty). The Gateway sets nothing either.
- Each `https-<svc>` RouteConfiguration has **no `route.timeout`**, so Envoy's built-in **15 s** default applies. The exception is `https-workflows` (`timeout: "0s"`).
- The HCM on every listener sets **no `stream_idle_timeout`** (Envoy default 5 min), no `request_timeout`, and **no `upgrade_configs`**.
- **Websockets are rejected at the gateway on every host**: a `Connection: Upgrade` / `Upgrade: websocket` request gets `403`, `server: envoy`, content-length 0, in about 80 ms (tested: loki `/loki/api/v1/tail`, grafana `/api/live/ws`, kafka `/`). Envoy counter `http.http.downstream_rq_ws_on_non_ws_route` = **1932** since the pod started (7d21h ago), so real clients hit this (probably Grafana Live first, then Jellyfin `/socket`, Hasura subscriptions, pgAdmin socket.io). The 15 s question for websockets is moot until upgrades are enabled. **This is out of scope for #158 and needs its own issue**. Fix: `ListenerPolicy` on `cluster-gateway`, `default.httpSettings.upgradeConfig.enabledUpgrades: [websocket]`. v2.3.5 has no `http2ProtocolOptions.allowConnect`, so browsers fall back to HTTP/1.1 for ws.
- Envoy semantics (Envoy timeouts FAQ): the route timer **starts only after the whole downstream request has been received** and runs until the upstream response has been fully received by Envoy.
  - A slow or large **upload body is not capped** by it. Only the backend's reply after the last byte must arrive within the limit.
  - An upgraded websocket never ends its request stream, so the route timeout should not apply to it. Only `stream_idle_timeout` (5 min idle) does. **Not verifiable here** because upgrades are 403'd.
  - A download is cut only if the **upstream** has not finished sending to Envoy within 15 s. kgateway's default downstream HTTP/2 window is 256 MiB, so Envoy can drain a mid-size response into the client's window first. Proof: a 15 MB Harbor layer at 500 KB/s survived to 25 s (curl exit 28), while a 136 MB layer at 1 MB/s was reset (exit 92 at 17.2 s).
- kgateway translation (`pkg/krtcollections/builtin.go`, GEP-1742): with **no `retry`** and both `request` and `backendRequest` set, kgateway uses **`backendRequest`** as `route.timeout`. With `retry`, `request` is the overall timeout and `backendRequest` becomes the per-try timeout. Only `backendRequest` + retry leaves `route.timeout` unset (15 s). A TrafficPolicy `timeouts.request` does not override a timeout already set by the HTTPRoute. `streamIdle` is TrafficPolicy-only (route `idle_timeout`); `0` disables it.

### Real-traffic evidence: Envoy cluster counters since pod start (about 7d21h)
| backend cluster | upstream_rq_total | upstream_rq_timeout | notes |
|---|---|---|---|
| prometheus `_80` | 751 | **685** | = Prometheus' own `/api/v1/notifications/live` count (686): the Prometheus 3.4.2 UI SSE stream |
| argocd-server `_80` | 643 | **24** (+9 × 504) | 1 of these is from this test |
| argo-workflows-server | 138 | 30 | before the #149 fix went live |
| harbor `_80` | 361 | 1 | this test |
| kafka-ui `_80` | 50 | 1 | this test |
| vllm-router `_80` | 24 | 2 | both from this test |
| all others (grafana, loki, jellyfin, s3, freshrss, wallabag, pgadmin, hasura, schema-registry, alertmanager, events) | — | 0 | |

### Per-route table
Exit codes: 92 = HTTP/2 stream reset (cut by Envoy); 28 = curl's own `--max-time` (the stream survived).

| Route | Affected? (evidence) | Auth on the long/streaming endpoint | Recommendation | Reason |
|---|---|---|---|---|
| argocd | **Yes.** `GET /api/v1/stream/applications` → 200, exit 92 at 15.11 s (920 KB received). 24 real timeouts | Yes (401 without a token) | **`0s`** | Authenticated UI SSE watches (app list, resource tree, follow logs) must stay open |
| prometheus | **Yes, the most-hit route.** `/api/v1/notifications/live` → 200, exit 92 at 15.08 s, 0 bytes. 685 real timeouts | **None** | **Needs a decision.** Researcher's pick: finite **`5m`** | Unauthenticated, but the stream is near-zero cost. Prometheus caps queries itself (2 min default), and the idle notification stream is ended by the 5 min stream idle anyway, so `5m` gives the same UX as `0s` with a bound. It is outside the plan goal ("requires a login"), but it is where the real breakage is |
| vllm | **Yes.** Streamed chat → exit 92 at 15.08 s. **Non-stream** 400-token completion → **504 `upstream request timeout`** at 15.09 s (generation here is slow, so most non-trivial non-stream calls fail) | **None** (no `--api-key`; anonymous POST accepted) | **Needs a decision.** Researcher's pick: finite **`10m`**, plus a follow-up issue to add a vLLM API key | Real user-facing breakage. A finite bound limits a held GPU stream, but the real exposure is anonymous GPU use, which a timeout does not fix |
| jellyfin | **Likely.** Not measured: it needs a Jellyfin login and an item id. By the mechanism, direct-play / progressive streams of large files whose upstream transfer outlasts 15 s are reset; HLS transcode segments are short. 0 timeouts in 129 requests (light use). `/socket` ws is 403 | Yes (401 on `/Items`; whether stream URLs require auth was not verified) | **`0s`** | Authenticated media; films run for hours |
| registry (Harbor) | **Yes, for large/slow downloads.** 136 MB layer at 1 MB/s → exit 92 (17.2 s); 15 MB at 500 KB/s survived. Storage is S3/RGW with `disableredirect: true`, so all blob bytes cross the gateway. Uploads: the body is not capped, but for a multi-GB layer the final PUT commit (S3 move) may exceed 15 s (not tested: no large uploads) | Pulls of the public `library` project are anonymous (anonymous token); pushes need auth | **`1h`** | Finite. Covers multi-GB layers on slow links and bounds a stuck upstream; an anonymous pull is bounded by blob size anyway |
| s3 (RGW) | **Likely, for the same reason as registry** (same Envoy behaviour). Not measured: no S3 credentials in the session (`MC_HOST_ceph` has no keys). 0 timeouts in 1473 requests | SigV4 signed; anonymous only on public-ACL buckets | **`1h`** | Large object GETs (music/pictures sync, restores). Multipart uploads are per-part requests, so they are fine |
| kafka-ui | **Yes.** Live tail SSE `/api/clusters/kafka/topics/<t>/messages?seekDirection=TAILING` → exit 92 at 15.09 s | **None.** Kafka UI also allows unauthenticated writes (produce, delete topic, reset offsets): a bigger exposure, separate issue | **No change in #158** (per the plan goal). If live tail is wanted: `10m` | Add auth first; a 15 s cut is only an annoyance |
| grafana | No direct evidence (0/127). Only `/api/ds/query` taking 15-30 s would 504 (Grafana's dataproxy timeout is 30 s). Live is a websocket → 403 (separate issue) | Login **plus anonymous Viewer enabled** (`auth.anonymous.enabled: true`) | **No change** | Revisit when websockets are enabled |
| loki | No (0/21). Long range queries over HTTPS would 504; tail is a websocket (403). logcli/`ops loki` use `192.168.0.220`, not the gateway | None | **No change** | |
| alertmanager | No (0/24); no streaming endpoints | None | **No change** | |
| pgadmin | No (0/21). socket.io falls back from ws (403) to long-polling; a long-poll held past 15 s could 504. Not observed | Login | **No change** (watch) | |
| freshrss | No (0/10421) | Login (302) | **No change** | |
| wallabag | No (0/771) | Login / OAuth (401) | **No change** | |
| hasura | No (0/20). Subscriptions are websockets → 403 | Admin secret | **No change** | |
| schema-registry | No (0/20); short REST | None | **No change** | |
| events | No (0/74); short POST | Bearer token | **No change** | |
| workflows | Already `0s` (#149) | Bearer (client mode) | keep | see the stream-idle result below |

### streamIdle
Envoy's HCM default `stream_idle_timeout` of 5 min applies to every route.

**Stream-idle check:** the workflows event stream (route `0s`) was held with `--max-time 340` on a quiet namespace. It ended with **`504`, 14-byte body, at 300.15 s** (curl exit 0). argo-server sends no response headers or bytes until the first event, so Envoy's 5 min idle timer fired, which confirms that the route `0s` setting removes only the 15 s cut.

So a quiet SSE tab reconnects every 5 min instead of every 15 s. That is acceptable. **A `streamIdle` TrafficPolicy is optional, not required for #158.** If wanted, use a TrafficPolicy on the argocd/workflows HTTPRoutes with `timeouts.streamIdle: 1h`, authenticated routes only.

### Behavioural chainsaw step (no secrets, about 20 s)
Use Prometheus `/api/v1/notifications/live`: unauthenticated, about 0 bytes, always present on Prometheus 3.x. It applies only once the prometheus route gets a timeout. Add to `tests/kgateway/chainsaw-test.yaml`:
```yaml
    - name: prometheus-sse-survives-15s-route-timeout
      # Issue #158: Envoy's 15 s default route timeout reset the Prometheus UI's
      # SSE stream. The stream must outlive 15 s: curl must hit its own
      # --max-time (exit 28), not a reset (18/92) or a 504.
      try:
        - script:
            timeout: 40s
            content: |
              curl -sN -o /dev/null --max-time 20 \
                --resolve prometheus.verticon.com:443:192.168.0.224 \
                https://prometheus.verticon.com/api/v1/notifications/live
              RC=$?
              [ "$RC" = "28" ] || { echo "Expected curl exit 28 (stream held 20 s), got $RC (18/92 = reset by the 15 s route timeout)"; exit 1; }
              echo "Prometheus SSE survived 20 s through the Gateway"
```
If prometheus is not changed, use the same pattern for the #149 regression on `https://workflows.verticon.com/api/v1/workflow-events/argo-workflows?listOptions.limit=1`. That endpoint needs a token: inside the script, read Secret `argo-workflows/argo-ui.service-account-token` and pipe `Authorization: Bearer …` to `curl -H @-`, never echoing it.

### Kgateway skill gotcha (proposed wording)
> - **Envoy's 15 s default route timeout** applies to every HTTPRoute rule that sets no `timeouts` (#149, #158). It resets SSE/streaming responses at exactly 15 s (curl: `HTTP/2 stream … INTERNAL_ERROR`, exit 92) and returns `504 upstream request timeout` for slow non-streamed replies. The timer starts after the full request has been received, so slow uploads are not cut, but large/slow downloads are. Set `rules[].timeouts.request` on routes with long-lived or streaming traffic: `"0s"` (none) only for authenticated backends, a finite value (`5m`, `1h`) otherwise. Do not also set `timeouts.backendRequest` unless intended: without `retry`, kgateway uses `backendRequest` as the route timeout instead of `request`. Envoy's 5 min stream idle timeout still applies (kgateway `TrafficPolicy` `timeouts.streamIdle` to change it). Check a live route with `curl -sN --max-time 20 …`: exit 28 = OK, 92/18 = cut.
> - **Websocket upgrades are disabled** on `cluster-gateway` (no `upgrade_configs`): any `Upgrade: websocket` request gets an Envoy `403` with an empty body. Enabling them needs a `ListenerPolicy` (`httpSettings.upgradeConfig.enabledUpgrades: [websocket]`) — tracked separately.
