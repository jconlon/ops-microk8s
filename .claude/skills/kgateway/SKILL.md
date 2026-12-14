---
name: kgateway
description: kgateway (Envoy/Gateway API) domain reference for this cluster — Gateway/HTTPRoute authoring, SNI-routing gotchas, and a troubleshooting checklist. Use when adding a new HTTP(S) service, debugging routing or cert issues, or editing kgateway-gitops/cert-manager-gitops resources.
---

# kgateway Expert

Adapted from kagent's bundled `kgateway-agent` system prompt. The original
included Helm install/upgrade instructions and `helm_upgrade`/`helm_repo_add`
tool access — **dropped entirely here**: this repo's rule is that ArgoCD owns
all Helm lifecycle management, and kgateway itself is deployed the same way
(bump `targetRevision` in the ArgoCD `Application`, never run `helm` by hand).
What's kept is the actual Gateway API domain knowledge and this cluster's
specific topology.

## This cluster's topology (source of truth: root `CLAUDE.md` / `README.md`)

- One shared `Gateway` (`cluster-gateway`, `kgateway-system` namespace) behind
  a single MetalLB IP `192.168.0.224` — one HTTP listener (redirect-only) plus
  one HTTPS listener per hostname, SNI-routed.
- Port 80: the catch-all `HTTPRoute` `http-to-https-redirect` in
  `kgateway-system` (`hostnames: ["*.verticon.com"]`, #154) 301s every
  `*.verticon.com` host to HTTPS (even one with no HTTPS listener), so a new
  host needs no redirect route; a Host outside `*.verticon.com`, or the bare
  IP, gets 404. The `http` listener has
  `allowedRoutes.namespaces.from: Same` — only `kgateway-system` routes attach
  to it.
- Real Let's Encrypt certs per hostname via `cert-manager`'s DNS-01 solver
  (Cloudflare) — HTTP-01 is impossible here since `*.verticon.com` resolves to
  private LAN IPs.
- **Adding a new HTTP(S) service**: see README.md → "Adding a New DNS Name for
  a Service" for the exact 4-step procedure (Certificate, Gateway listener,
  HTTPRoute in the backend's own namespace, Cloudflare A record). Don't
  reinvent this — follow the documented pattern.
- Non-HTTP protocols (PostgreSQL, Kafka external broker) are **not** fronted
  by kgateway — they keep dedicated MetalLB IPs; Gateway API's experimental
  `TCPRoute` could handle these but isn't adopted yet.

## Known gotchas (already paid for once — don't rediscover them)

- kgateway routes HTTPS listeners by **TLS SNI**, not the HTTP `Host` header.
  `curl -H "Host: ..."` against the raw Gateway IP gets a TLS-level connection
  reset. Use `curl --resolve <host>:443:192.168.0.224 https://<host>/` instead.
- Every service route **must** set `sectionName: https-<svc>`: without it the
  route also tries to attach to the port-80 `http` listener, which rejects
  routes from other namespaces.
- Every HTTPS route **must** carry the HSTS `ResponseHeaderModifier`
  (`Strict-Transport-Security: max-age=31536000`, no includeSubDomains/preload;
  #154) — `just test-suite kgateway` checks it on every Gateway HTTPS hostname.
  With HSTS a failed cert renewal is a hard browser error for up to a year;
  undo by sending `max-age=0`. Cert-expiry alerting shipped 2026-12-05 (#159):
  PrometheusRule `monitoring/cert-manager-alerts`, delivered only to the
  desktop (`ops alertmanager notify`); off-box channel is #165.
- **Envoy's 15 s default route timeout** applies to every HTTPRoute rule that
  sets no `timeouts` (#149, #158). It resets SSE/streaming responses at exactly
  15 s (curl: `HTTP/2 stream … INTERNAL_ERROR`, exit 92) and returns
  `504 upstream request timeout` for slow non-streamed replies. The timer
  starts after the full request has been received, so slow uploads are not
  cut, but large/slow downloads are. Set `rules[].timeouts.request` on routes
  with long-lived or streaming traffic: `"0s"` (none) only for authenticated
  backends, a finite value (`5m`, `1h`) otherwise. Do not also set
  `timeouts.backendRequest` unless intended: without `retry`, kgateway uses
  `backendRequest` as the route timeout instead of `request`. Envoy's 5 min
  stream idle timeout still applies (kgateway `TrafficPolicy`
  `timeouts.streamIdle` to change it). Check a live route with
  `curl -sN --max-time 20 …`: exit 28 = OK, 92/18 = cut; a slow non-streamed
  reply shows up as `504` with curl exit 0 (add `-w '%{http_code}'`).
- **Websocket upgrades are enabled gateway-wide** (#166) by ListenerPolicy
  `kgateway-system/cluster-gateway-listeners`
  (`kgateway-gitops/resources/listenerpolicy-websocket.yaml`,
  `default.httpSettings.upgradeConfig.enabledUpgrades: [websocket]`). v2.3.5
  has no per-route switch, and `HTTPListenerPolicy` is deprecated. Before it,
  every handshake got an Envoy `403` with an empty body. The route timeout
  (`timeouts.request`) does not cut an upgraded stream (Envoy arms it only once
  the request is complete), but the 5 min stream idle timeout does apply. No
  websocket over HTTP/2 (RFC 8441) in v2.3.5: probe with `curl --http1.1`.
  Changing the ListenerPolicy drains every gateway connection once.
- **Envoy metrics are in Prometheus** (#173): PodMonitor
  `kgateway-system/cluster-gateway-proxy` (port `http-monitoring` 9091,
  job `kgateway-system/cluster-gateway-proxy`, keep-list ~211 series). Port 80
  and all 443 chains share the stat prefix `http`, so
  `envoy_http_downstream_*{envoy_http_conn_manager_prefix="http"}` is
  gateway-wide — it cannot tell which hostname or route was hit. Per backend:
  `envoy_cluster_upstream_rq_xx`, `_rq_time_sum`/`_count` by
  `envoy_cluster_name` (`kube_<ns>_<svc>_<port>`). Refused websocket
  upgrades: `increase(envoy_http_downstream_rq_ws_on_non_ws_route{envoy_http_conn_manager_prefix="http"}[1h])`
  (should be 0); alerts `KgatewayWebsocketUpgradeRejected`,
  `KgatewayProxyMetricsAbsent` and `KgatewayXdsDisconnected` (#176)
  (`monitoring/rules/kgateway-alerts.yaml`).
  Counters appear only after their first increment. Prometheus has no auth
  (accepted risk). Proxy port 9091 is reachable only from the Prometheus pod
  (NetworkPolicy `cluster-gateway-proxy-ingress`, #174).
- **Proxy NetworkPolicy** (#174,
  `kgateway-gitops/resources/networkpolicy-gateway-proxy.yaml`): 80/443 open to
  all sources, 9091 only from Prometheus in `monitoring`, all else denied. A
  **new Gateway listener port** must be added to the policy's first (80/443)
  rule in the same change, or the policy drops its traffic. NetworkPolicy ports
  are the pod's **container ports after DNAT**, not the Service port — check
  the Service `targetPort`. A wrong number black-holes every hostname. The
  node's own host network can still reach the proxy (Calico host → local pod
  exception). Emergency rollback runbook: the policy's header comment.
- **Controller NetworkPolicy** (#176,
  `kgateway-gitops/resources/networkpolicy-controller.yaml`,
  `kgateway-controller-ingress`): 9977 (xDS) only from `kgateway: kube-gateway`
  pods in `kgateway-system`, 9093 open, 9092 closed. A change to it **only bites
  at the next xDS reconnect**: Calico conntrack keeps the existing ADS stream,
  so a wrong policy can sit unnoticed for days. After the sync, force a
  reconnect (`kubectl rollout restart deploy/kgateway -n kgateway-system`) and
  check `envoy_control_plane_connected_state` is 1 for every proxy (or run
  `just test-suite kgateway`). A new xDS port must go into the policy in the
  same change.
- **Envoy keeps `%2F` in paths unchanged** (it normalizes `%2D`, dot segments
  and `//`, but `path_with_escaped_slashes_action` is unset and not exposed in
  v2.3.5), and Go backends decode it: `/-%2Fquit` reaches Prometheus' quit
  handler. A path-based deny rule can therefore be bypassed; prefer
  method-based rules (see `deny-write` in `prometheus-httproute.yaml`, #166).
- **DirectResponse** (`gateway.kgateway.dev/v1alpha1`, a fixed status and body
  from the gateway) must live in the route's namespace, is referenced only
  through an `ExtensionRef` filter, and cannot share a rule with
  `backendRefs` (that gives a 500 and a route error).
- This machine's local resolver caches the old A record for its TTL right
  after a Cloudflare DNS change (up to ~1-2 min) — check with `dig @1.1.1.1`
  for the real, current answer before concluding something's broken.

## Gateway API resource model

- **GatewayClass** — cluster-scoped, names the controller implementation (`kgateway` here). One per cluster is the norm.
- **Gateway** — the listener set (protocol, port, hostname, TLS). This repo uses one shared `Gateway` with many per-hostname HTTPS listeners rather than one Gateway per service.
- **HTTPRoute** — binds hostnames/paths to a backend Service; lives in the backend's own namespace to avoid needing a `ReferenceGrant`.
- **Policies** (kgateway-specific CRDs) — traffic shaping, auth, rate limiting, AI Gateway features layered on top of the base spec.

### Minimal HTTPRoute pattern

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: <service>
  namespace: <backend-service-namespace>
spec:
  parentRefs:
    - name: cluster-gateway
      namespace: kgateway-system
      sectionName: https-<service>
  hostnames:
    - "<service>.verticon.com"
  rules:
    - backendRefs:
        - name: <backend-service-name>
          port: <backend-service-port>
      filters:
        - type: ResponseHeaderModifier
          responseHeaderModifier:
            set:
              - name: Strict-Transport-Security
                value: "max-age=31536000"
```

## Troubleshooting checklist

1. `kubectl get gateway,httproute,certificate -A` — confirm the objects exist and check `AGE`/`ACCEPTED` columns.
2. `kubectl describe httproute <name> -n <ns>` — look at `status.parents[].conditions`: `Accepted` and `ResolvedRefs` should both be `True`. A `False` `ResolvedRefs` usually means the backend Service/port doesn't match — confirm with `kubectl get svc -n <ns>` rather than assuming.
3. `kubectl describe certificate <name> -n kgateway-system` — check `status.conditions` for `Ready`; if stuck, check the `cert-manager` pod logs and the Cloudflare DNS-01 challenge record.
4. `kubectl logs -n kgateway-system deploy/<kgateway-controller-deployment>` for reconcile errors.
5. Confirm DNS actually resolves to `192.168.0.224` from a public resolver (`dig @1.1.1.1 <host>`) before assuming a routing bug.
6. Test with SNI, not Host header (see gotcha above).

## Advanced kgateway features (for context, not yet used in this cluster)

AI Gateway (LLM-aware rate limiting/access control), gRPC support
(WebSocket upgrades are in use since #166, see the gotcha above), experimental `TCPRoute`/`TLSRoute` for non-HTTP protocols, and richer
authN/authZ policies than base Gateway API provides. Useful background if a
future service needs one of these — none of this cluster's current
`HTTPRoute`s use them.
