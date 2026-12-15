# 2026-12-14: restrict kgateway controller xDS and metrics ports (issue #176)

## Goal
Only the `cluster-gateway` proxy pods can reach the kgateway controller's xDS port 9977; controller metrics 9092 reachable by Prometheus only (or nobody); readiness 9093 by the kubelet. Proxy keeps receiving config.

## Context
- Found while researching #174 (proxy NetworkPolicy `kgateway-system/cluster-gateway-proxy-ingress`, deployed b02237b). The controller pod (`kgateway-*`, label `kgateway=kgateway`, no gateway-name label) is not selected by that policy.
- Controller Service `kgateway` (ClusterIP): 9977 `grpc-xds`, 9092 `metrics` (not scraped), 9093 `health`. xDS auth: service-account JWT (`xds-jwt-token` in the proxy bootstrap). RBAC not enforced (#144).
- Open question first: does xDS carry the TLS private keys for the `*.verticon.com` hostnames? That sets the priority.
- A mistake cuts the proxy off from config updates (keeps serving last config; no new routes or cert renewals). Deploy at a quiet time.

## Known facts (researcher)
- xDS carries the TLS private keys of all 17 `*.verticon.com` hostnames **inline** (LDS `tls_certificates.private_key.inline_bytes`, no SDS), over a **plaintext** channel (bootstrap `xds_cluster` has no transport_socket; chart `controller.xds.tls.enabled: false`).
- xDS auth: per-stream TokenReview of a projected token, audience `kgateway`; the served config is the Gateway named after the token's SA, so a client needs a `kgateway-system/cluster-gateway` token.
- Under #144 (AlwaysAllow) any pod can read the `*-tls` Secrets or mint that token (verified by SubjectAccessReview), so the policy is defence in depth until #144 lands.
- Controller pod labels `kgateway=kgateway`, `app.kubernetes.io/component=controller`; proxies carry `kgateway=kube-gateway`. Ports 9977 grpc-xds, 9093 health (`/readyz`, kubelet), 9092 metrics (not scraped); admin 9095 binds localhost. Only inbound caller: the proxy (via ClusterIP, source = proxy pod IP). No webhooks/APIServices.
- Calico conntrack keeps the existing ADS stream through a new policy, so a wrong policy fails only at the next reconnect (latent, quiet).
- Full report: `.dot-agent-deck/work-done-researcher.md`.

## Decisions (user, 2026-12-14)
- D1: implement now as defence in depth; release forces a reconnect after the sync (`kubectl rollout restart deploy/kgateway -n kgateway-system`, human-approved).
- D2: 9092 reachable by nobody (no rule, no PodMonitor).
- D3: 9093 open to all sources; test positive control.
- D4: add xDS-health counters to the #173 proxy PodMonitor keep-list; alert `KgatewayXdsDisconnected`.
- D5: 9977 source = `kgateway: kube-gateway` pods in `kgateway-system` (same namespace only until #144).

## Implementation
- `kgateway-gitops/resources/networkpolicy-controller.yaml` (new, app `kgateway-resources`): `kgateway-controller-ingress`; 9977 from `kgateway: kube-gateway` (same ns), 9093 open, no 9092 rule; header with findings, #144 caveat, tuna host-network exception, conntrack/forced-reconnect note, new-port rule, rollback + kubectl-only emergency runbook.
- `kgateway-gitops/resources/podmonitor-gateway-proxy.yaml`: keep-list + `envoy_control_plane_connected_state`, `envoy_listener_manager_lds_update_(success|rejected)`, `envoy_cluster_manager_cds_update_(success|rejected)` (names verified on the proxy's `/stats/prometheus?usedonly`, which is what 9091 `/metrics` serves; `*_rejected` appear only after a first increment: +3 series per proxy today, +5 max; 208 → ~211).
- `monitoring/rules/kgateway-alerts.yaml` (app `cluster-rules`): `KgatewayXdsDisconnected` (warning, for 10m, D8): `connected_state == 0` or proxy scraped (`envoy_server_live`) without a `connected_state` series. No rejected-update alert (with `usedonly`, a first rejection creates a new series, which `increase()` cannot see; doing it right needs the multi-branch pattern of the websocket alert). The test prints a WARN on any rejection instead.
- `tests/kgateway/chainsaw-test.yaml`: alert steps expect 3 alerts and the empty xds-disconnected expression; new steps `kgateway-controller-service-targetports` (passes now), `kgateway-controller-networkpolicy-present`, `kgateway-controller-ports-not-reachable`, `kgateway-proxy-xds-connected`, `kgateway-xds-stream-after-policy` (after deploy; the last one only warns).
- Release note (resolved by D8): if `cluster-rules` syncs before `kgateway-resources`, branch 2 matches until the keep-list change is scraped; with `for: 10m` that window no longer fires a false `KgatewayXdsDisconnected`, so no ordered sync is needed (both apps still sync from the same push).

## Review follow-ups (coder, 2026-12-14)
Reviewer and auditor: no blocking findings. Applied:
- `kgateway-controller-ports-not-reachable`: drop vs refusal. 9092 passes only on curl exit 28 (timeout); exit 7 (refused) or any HTTP answer fails. 9977 passes only on `socket.timeout`; `ConnectionRefusedError` or a successful connect fails ("port reached but closed/open: policy not enforced or controller not listening"). Still connect-only; the 9093 positive control stays.
- `kgateway-proxy-xds-connected`: timeout 4m → 5m (worst case ~270 s), so a hung Prometheus ends in the step's own FAIL lines.
- `kgateway-controller-networkpolicy-present`: the proxy-not-selected check builds the selector from the live policy's `spec.podSelector.matchLabels` and asserts it selects no `gateway-name=cluster-gateway` / `kgateway=kube-gateway` pod and at least one controller pod (was a tautology).
- `kgateway-xds-stream-after-policy`: also compares each container's `state.running.startedAt` (a container restart opens a new stream).
- `podmonitor-gateway-proxy.yaml`: over-long comment line wrapped (comment only).
- Policy headers (comments only): the host-network exception moves with the controller pod (no nodeSelector); the emergency runbook's final `kubectl apply -f argoCD-apps/kgateway-apps.yaml` runs only once the revert is on origin/main (else the child's selfHeal re-creates the policy from HEAD) — same clause added to the #174 header in `networkpolicy-gateway-proxy.yaml`.
- Pending user decisions at the release gate (`for` of `KgatewayXdsDisconnected`; detail level of the inline-key finding): decided as D7 and D8 below.

## Follow-up decision
- D6 (user, 2026-12-14): only raise #144's priority (comment: https://github.com/jconlon/ops-microk8s/issues/144#issuecomment-7717420747). xDS TLS (`controller.xds.tls.enabled`) and restricting `pods/exec` / `pods/portforward` in kgateway-system (controller admin `localhost:9095/snapshots/xds`) are deferred; no issues opened.

- D7 (user, 2026-12-14): keep the full key-exposure detail in the policy header (`networkpolicy-controller.yaml`) and in this plan as is; no change.
- D8 (user, 2026-12-14): `KgatewayXdsDisconnected` `for: 10m` (was 5m). Avoids a false alert at deploy if the rule loads before the new `envoy_control_plane_connected_state` series is scraped; a real xDS disconnect does not stop serving, so the later alert costs little. Expression unchanged; description says 10 minutes.

## Status
- [x] researcher: xDS key exposure, xDS auth, controller inbound needs, policy and test plan
- [x] decisions (user)
- [x] coder: implement
- [x] reviewer + auditor (no blocking findings; follow-ups applied above)
- [x] documenter (CLAUDE.md, docs/networking.html, docs/notifications.html, .claude/skills/kgateway/SKILL.md)
- [x] release Phase 1 (commit ac23f90)
- [x] gate: user confirmed push and `kubectl rollout restart deploy/kgateway` (2026-12-14)
- [x] release Phase 2 (push ac23f90, sync, forced xDS reconnect, verify). `kgateway-resources` and `cluster-rules` Synced + Healthy at ac23f90, no OutOfSync resources; NetworkPolicy `kgateway-controller-ingress` present. Smoke test (GET from mullet) 200 before and after the restart. Controller restarted: `kgateway-68d8f9c495-jkm54` replaced by `kgateway-6ff8cc8b78-vbqqk` (rollout successful, Ready). Proxy `cluster-gateway-5cf94db877-cqqcp` reconnected: the proxy admin stat `control_plane.connected_state` = 1, and Prometheus shows `xds_cluster` cx_active = 1 on a fresh sample (about 10 s after the rollout). `just test-suite kgateway` PASS (1 test, 0 failed). `kgateway-xds-stream-after-policy` and `kgateway-proxy-xds-connected` PASS. `kgateway-controller-ports-not-reachable` printed WARN (skip): the controller pod is on mullet, the runner's node, so enforcement was not checked. The "PASS, not WARN" expectation did not hold. Follow-up: #144 (real fix)
