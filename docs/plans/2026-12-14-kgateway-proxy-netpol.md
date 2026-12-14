# 2026-12-14: restrict kgateway proxy stats port 9091 to Prometheus (issue #174)

## Goal
Only the Prometheus pods in `monitoring` can reach the `cluster-gateway` proxy's port 9091 (`http-monitoring`: `/metrics`, `/stats`, `/ready`). Traffic on the gateway's serving ports (80/443 via the LB Service `cluster-gateway`, 192.168.0.224) is unchanged.

## Context
- Found by the #173 security audit; pre-existing. `kgateway-system` has no NetworkPolicy.
- #173 added PodMonitor `kgateway-system/cluster-gateway-proxy` (scrapes 9091 `/metrics` from Prometheus).
- Precedent: `vllm-gitops/manifests/` NetworkPolicy `vllm-engine-allow-router-only` (#167), with the Calico host-network exception.
- A NetworkPolicy on the gateway pods touches every HTTP(S) service: deploy at a quiet time.

## Known facts (researcher)
- Proxy pods: label `gateway.networking.k8s.io/gateway-name: cluster-gateway`, 1 replica (on tuna on 2026-12-14), not on the host network. Container ports: 80 `listener-80`, 443 `listener-443`, 9091 `http-monitoring`. Also 8082 (readiness listener, not declared), used only by the kubelet. Admin 19000 is bound to 127.0.0.1.
- LB Service `cluster-gateway` (192.168.0.224) maps 80→80 and 443→443 with `externalTrafficPolicy: Cluster`, so clients arrive SNATed from node or tunnel IPs. The serving ports must therefore be open to all sources.
- xDS is outbound only (proxy → `kgateway.kgateway-system.svc:9977`). No other inbound callers.
- Calico uses the iptables dataplane, and there are no Calico-native policies. `kgateway-system` and `monitoring` have no NetworkPolicies. Calico always allows host → local pod traffic (as in #167), so probes on 8082 need no rule.
- Prometheus pod labels: `app.kubernetes.io/name: prometheus`, `operator.prometheus.io/name: prometheus-kube-prometheus-prometheus`. Namespace label: `kubernetes.io/metadata.name: monitoring`.
- 9091 `prometheus_listener` (bootstrap ConfigMap `kgateway-system/cluster-gateway`, key `envoy.yaml`) has 3 routes: `/ready` exact, `/metrics` prefix (→ `/stats/prometheus?usedonly`) and `/stats` prefix. Each requires `:method` exact `GET` and goes to `admin_port_cluster`, so POST/PUT match no route and get 404. No POST test is needed: the config settles the issue's question. What 9091 exposes is read-only disclosure.
- Policy effect: established connections continue, with no pod restart or drain. The only outage risk is wrong serving port numbers.

## Decisions (user, 2026-12-14)
- D1: numeric ports 80/443 in the policy, plus test `gateway-service-targetports-80-443` (Service targetPorts still exactly 80 and 443).
- D2: "not reachable" is checked by curl from the chainsaw host, skipping a proxy pod on the runner's own node (as vLLM's `engine-not-reachable-directly` does). No throwaway pods.
- D3: read-only regression guard `gateway-proxy-9091-routes-get-only`: all 3 routes of the 9091 listener still require `:method` exact `GET`.
- Scope: the proxy pods only. The kgateway controller pod (9977 xDS, 9092 metrics) is not covered; a possible follow-up issue.

## Implementation (coder)
- `kgateway-gitops/resources/networkpolicy-gateway-proxy.yaml`: NetworkPolicy `kgateway-system/cluster-gateway-proxy-ingress`, Ingress only. TCP 80/443 from all sources, and TCP 9091 from monitoring/prometheus only. The header comment holds the rollback runbook. It goes to app `kgateway-resources` (recurse); no Application change.
- `tests/kgateway/chainsaw-test.yaml`, 6 new steps after the #173 steps, in this order:
  1. `gateway-service-targetports-80-443` (D1), `gateway-proxy-ready`, `gateway-proxy-9091-routes-get-only` (D3): pass before and after the deploy.
  2. `gateway-proxy-networkpolicy-present`, `gateway-proxy-9091-not-reachable` (D2): fail until the policy is deployed.
  3. `gateway-proxy-scraped-under-policy`: fresh (< 45 s) `up == 1` for every proxy pod, retried 7 × 20 s.
- #83 check: the `kubectl apply --dry-run=server --server-side` spec is identical to the source (`protocol: TCP` is set explicitly).

## Review follow-ups (coder, 2026-12-14)
- D2 positive control: per pod, GET `http://<podIP>:80/` from the same host must answer (not `000`) before 9091 is checked; a `000` control fails the step. Pre-deploy from mullet: `:80` → 404, `:9091` → 200 (step fails as expected).
- D2 skip: when every proxy pod is on the runner's node, the step prints `WARN: skipped — every proxy pod is on <host>; enforcement not checked` and exits 0. Decision: keep exit 0, as vLLM's `engine-not-reachable-directly` does; the proxy is on tuna and the suite runs on mullet today.
- New step `gateway-proxy-scraped-under-policy` replaces the "run the suite again after 60 s" note.
- `gateway-proxy-ready` is now a script (Ready count == total, total ≥ 1). Chainsaw docs (kyverno/chainsaw, `website/docs/quick-start/assertion-trees.md`): an assert without a name "will be considered valid if **at least one** [resource] matches", so the old assert could miss a NotReady pod among several.
- Pass-now steps moved above the deploy-gated ones; targetPorts failure message trimmed (`paste -sd' '`).
- Policy header (comments only, spec unchanged): label-based allow and the host-network exception only meaningful once #144 enforces RBAC; new listener ports go into rule 1 in the same change; tuna's host network today = kubelet and host processes plus hostNetwork pods calico-node, metallb speaker, node-exporter, csi-rbdplugin, csi-cephfsplugin (promtail is NOT hostNetwork, contrary to the review); emergency rollback pauses auto-sync on the parent `kgateway-apps` (selfHeal would restore the child) and on `kgateway-resources`, deletes the policy, reverts + pushes, then restores `--sync-policy automated --auto-prune --self-heal` on both, child first. **Superseded by the second round below (B1).**

## Review follow-ups, second round (coder, 2026-12-14)
- B1 (blocking): the emergency runbook used `ops argocd login` / `argocd app set`, which go through https://argocd.verticon.com on the black-holed gateway. Rewritten to kubectl against the Application CRs (API server 192.168.0.101:16443, not behind the gateway) + git to GitHub: merge-patch `automated: null` on `kgateway-apps` then `kgateway-resources`, delete the policy, revert + push, `kubectl apply -f argoCD-apps/kgateway-apps.yaml` (parent's selfHeal restores the child), then a jsonpath check of both `.spec.syncPolicy`.
  - Verified read-only: `kgateway-apps` is a root app (no tracking-id, no other Application has it in its path; managedFields `kubectl-client-side-apply` + `last-applied-configuration`), so plain client-side `kubectl apply` matches how it was created. The child carries `last-applied-configuration` + tracking-id from the parent's client-side sync, so the parent's three-way apply re-adds `automated`. Both had `automated{prune,selfHeal}` live.
  - Merge patch chosen over JSON-patch `remove`: idempotent (a JSON-patch remove fails when the path is already gone, e.g. re-running the runbook); CRDs do not support strategic merge, so `--type merge`. Both patches and the parent apply pass `--dry-run=server`.
- N2: `gateway-proxy-scraped-under-policy` curl now has `--max-time 10`.
- Nit: header's normal rollback line says the prune happens on the child's automated sync.

## Status
- [x] researcher: inbound needs of the proxy pods, Calico/policy precedent, POST behaviour question
- [x] coder: implement
- [x] reviewer + auditor
- [x] coder: review follow-ups
- [x] documenter
- [x] release Phase 1 (commit b02237b)
- [x] gate: user confirms push (2026-12-14)
- [x] release Phase 2 (push b02237b, sync, verify): `kgateway-resources` Synced + Healthy at b02237b, no OutOfSync resources; NetworkPolicy `kgateway-system/cluster-gateway-proxy-ingress` present. Smoke test right after sync (GET from mullet): grafana, argocd and prometheus `/-/healthy` all 200, `http://grafana` 301. `just test-suite kgateway` PASS, including all #174 steps (9091 not reachable from mullet, scrape still works under the policy; no WARN skip). Prometheus: target up=1 for the one proxy pod; `KgatewayProxyMetricsAbsent` and `KgatewayWebsocketUpgradeRejected` inactive. Follow-up: #176 (controller policy)
