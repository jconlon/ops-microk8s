# 2026-12-07: retire the vLLM plain-HTTP LoadBalancer 192.168.0.218 (issue #169)

Issue: https://github.com/jconlon/ops-microk8s/issues/169. Follows #167 (vLLM API key) and #168 (freshrss-streams sends the key).

Repos:
- `~/git/freshrss`: streams manifests, `argo/manifests/streams/` (ArgoCD app `freshrss-streams`, auto-sync + selfHeal).
- `~/git/ops-microk8s`: `vllm-gitops/helm/vllm-values.yaml`, `tests/vllm/`.

## Goal
The vLLM router Service `vllm/vllm-router-service` stops being a MetalLB LoadBalancer (`192.168.0.218`, NodePorts 31390 and 30189) and becomes ClusterIP only. No LAN-facing plain-HTTP vLLM endpoint then remains (and NodePorts 31390/30189 close). In-cluster traffic is still unencrypted pod-network traffic (Calico VXLAN, no WireGuard), as for every in-cluster service; accepted per #167 D1. The only external entry is https://vllm.verticon.com via kgateway; in-cluster callers use `http://vllm-router-service.vllm.svc.cluster.local` (port 80).

## Acceptance criteria (from the issue)
- freshrss-streams calls the in-cluster router address, not `192.168.0.218`, and summaries still work.
- `vllm-router-service` is ClusterIP: no LoadBalancer IP, no NodePort; `192.168.0.218` is free in the MetalLB pool.
- https://vllm.verticon.com keeps working (`just test-suite vllm`, `just test-suite kgateway`).
- Docs no longer describe `.218` as an entry point (documenter pass).

## Key facts (researcher, 2026-12-07)
- Chart `vllm-stack` 0.1.14: `routerSpec.serviceType` defaults to ClusterIP, `serviceAnnotations` to `{}`. Render diff of the change: ONLY the router Service changes (type, metallb annotation removed). Router and engine Deployments are identical, so no pod restarts and no GPU downtime.
- Server-side dry-run (`--field-manager=argocd-controller`): in-place patch, same clusterIP `10.152.183.85`, nodePorts / `allocateLoadBalancerNodePorts` / `externalTrafficPolicy` dropped by the API server. No `Replace=true` needed; no residual diff expected.
- The chart always renders an `lmcache-port` 9000 port (no value to turn it off). With ClusterIP it is cluster-internal only; nothing listens there (connection refused).
- The in-cluster URL already works from namespace `freshrss` (no NetworkPolicies there; the only vllm policy selects engine pods). `/health` 200. `VLLM_BASE_URL` has no `/v1`: `VllmClient` appends `/v1/chat/completions`.
- freshrss-streams gets `VLLM_BASE_URL` from ConfigMap `streams` via `envFrom`. A ConfigMap change alone does NOT roll the pod, so the freshrss change also adds a pod-template annotation `verticon.com/config-rev: "vllm-incluster-169"` to the Deployment.
- Router callers in the last 24 h (Loki): `10.1.93.0` (mullet Calico tunnel IP: the streams pod via `.218`, SNATed by kube-proxy, and `just test-suite vllm` from the mullet host), `10.1.201.209` (kgateway), the researcher's probe pod. No LAN clients.
- kgateway's HTTPRoute references the Service by name on port 80; unaffected. `tests/vllm` uses the ClusterIP or the gateway; unaffected.
- `argoCD-apps/vllm-app.yaml` does not change, so a push of the values file is enough (no manual `kubectl apply`).

## Changes
- freshrss (uncommitted):
  - `argo/manifests/streams/configmap.yaml`: `VLLM_BASE_URL: "http://vllm-router-service.vllm.svc.cluster.local"`.
  - `argo/manifests/streams/deployment.yaml`: pod-template annotation `verticon.com/config-rev: "vllm-incluster-169"` (bump on every ConfigMap change).
  - `tests/streams/chainsaw-test.yaml`: expected `VLLM_BASE_URL`.
  - `docs/architecture.html`, `.claude/CLAUDE.md`: vLLM address rows.
- ops-microk8s (uncommitted):
  - `vllm-gitops/helm/vllm-values.yaml`: `routerSpec.serviceType: ClusterIP` with a #169 comment; metallb `serviceAnnotations` block deleted.
  - `tests/vllm/chainsaw-test.yaml`: new step `router-service-cluster-ip` (type ClusterIP, no LB ingress, no nodePort). It fails until Phase 3 is pushed; that is expected. No curl to `.218` (the IP may be reused).
  - Docs (CLAUDE.md, README.md, `docs/vllm.html`, `docs/index.html`, `docs/networking.html` MetalLB paragraph): documenter, later.

## Two-phase rollout
1. **freshrss push.** Commit and push the freshrss changes. ArgoCD syncs `freshrss-streams`; the annotation change rolls the `streams` pod with the new env.
2. **Verify before going on.**
   - `kubectl get cm streams -n freshrss -o jsonpath='{.data.VLLM_BASE_URL}'` is the in-cluster URL; the new streams pod is Ready, Kafka Streams RUNNING, no vLLM connection errors.
   - Router access logs (`kubectl logs -n vllm deploy/vllm-deployment-router` or Loki `{namespace="vllm"}`) show the **streams pod IP** (e.g. `10.1.93.x`, not mullet's tunnel IP `10.1.93.0`) as the caller of `POST /v1/chat/completions`, with status 200.
   - Any remaining `10.1.93.0` callers are only test runs from the mullet host.
   - `just test-streams` in freshrss passes (its `configmap-values-correct` step now expects the in-cluster URL, so it fails until Phase 1 is live).
   - The `streams` Deployment pod template carries `verticon.com/config-rev: "vllm-incluster-169"` (`kubectl get deploy streams -n freshrss -o jsonpath='{.spec.template.metadata.annotations}'`) and the running pod was created after the sync (new name / young age).
   - Do NOT run `just test-suite vllm` during this gate window: from mullet its requests show in the router log as `10.1.93.0`, the same source as the old `.218` path, so they would muddy the caller check (and its last step fails until Phase 3 anyway).
3. **Only then, ops-microk8s push.** Commit and push the values + test change. ArgoCD patches the Service in place (no restarts). Wait until `argocd app get vllm` (or `ops argocd`) shows the new revision as synced before running the tests. Then `just test-suite vllm` (including the new step) and `just test-suite kgateway`; check `kubectl get svc -n vllm` shows no EXTERNAL-IP and the vllm app is Synced (no #83-style phantom diff).
4. Documenter pass in ops-microk8s; comment on #157 that `.218` is free (user decides on issue edits).

## Risks
- **Phase 3 before streams has rolled:** streams gets connection failures to `.218`; the client logs and continues, so summaries are lost for those entries. Gate Phase 3 on the router-log check above.
- **Summary verification may be inconclusive:** #168's verify found `freshrss_streams_summary_total` at 0 for success/failed/skipped over 24 h (open question there). If no summary request is seen after Phase 1, a 200 cannot be observed; fall back to checking that the streams pod resolves and reaches the router (e.g. no connection errors, a manual in-cluster `/health` from the namespace) and decide with the user whether to proceed.
- **Unknown rare external callers of `.218`:** none in 24 h of logs; callers less frequent than daily would be missed. Their fix is `https://vllm.verticon.com` with the key.
- **Key in cleartext in-cluster:** plain HTTP over the Calico pod network between pods. Accepted per #167 D1, same model as other in-cluster services.
- **Dead port 9000** stays on the ClusterIP (chart limitation). Harmless.
- **ArgoCD diff:** none expected (dry-run confirmed). If OutOfSync appears, treat as the #83 pattern before reaching for `Replace=true`.
- The new `router-service-cluster-ip` test step (last in the suite) fails between committing and Phase 3 push if `just test-suite vllm` is run in that window.

## Rollback
- Revert in reverse order: ops-microk8s first (router Service back to LoadBalancer), then freshrss (streams back to `.218`), so streams never points at an address that does not exist.
- After Phase 3, `.218` may be auto-assigned to another Service (MetalLB pool `autoAssign: true`), so a revert can leave the router LoadBalancer `<pending>` or on a different IP. In-cluster callers (the ClusterIP name) and gateway callers (https://vllm.verticon.com) are unaffected either way.

## Follow-ups (not #169)
- freshrss-streams repo still mentions `.218` in docs and javadoc: `README.md:59`, `.claude/CLAUDE.md:130,141`, `docs/index.html:246`, `VllmClient.java:153,168,188` (javadoc).
- Local `.claude/settings.local.json` allowlist entries for `.218` in freshrss and freshrss-streams.
- Optional NetworkPolicy for the router pods (would break `tests/vllm` run from the mullet host; needs a design).
- MetalLB `autoAssign` (#157).
- Kustomize `configMapGenerator` for streams, so a ConfigMap change rolls the pod without the manual `config-rev` annotation.

## Status
- [x] research (2026-12-07)
- [x] coder: freshrss changes + ops-microk8s values/test/plan, uncommitted (2026-12-07). Render diff: Service only. Server dry-run: in-place patch, same clusterIP, no nodePorts.
- [x] review (round 2 fixes applied; no blocking items)
- [x] release Phase 1 (commit only, 2026-12-07, not pushed): freshrss `ac3df7a` (master), ops-microk8s `341b62e` (main)
- [ ] Phase 1 push: freshrss `ac3df7a` push first (user gate); ArgoCD synced; streams pod rolled
- [x] Phase 2: verify router logs show the streams pod IP and 200s. Gate passed 2026-12-08 (UTC):
  - ArgoCD `freshrss-streams` Synced/Healthy at freshrss `ac3df7a`.
  - Streams pod `streams-8446bb5dc5-6xfj2` (IP 10.1.1.139, node whale): Running, Ready, 0 restarts. `VLLM_BASE_URL` = `http://vllm-router-service.vllm.svc.cluster.local`. `VLLM_API_KEY` set (presence only).
  - Kafka Streams `REBALANCING -> RUNNING` at 23:57:54Z. The first `just test-streams` run failed at 18 s after pod start (a startup race, not a config fault); the re-run passed 1/1.
  - Router: `10.1.1.139 POST /v1/chat/completions 200 OK` at about 00:00:00Z. Zero `10.1.93.0` chat requests since the cutover.
  - Streams: `Summary complete` at 00:00:45Z (tokens=2874, quality=full_article, bullets=5). A warning at 00:00:00Z reports the article was truncated (15310 chars, limit 12000); that is expected behaviour.
- [x] Phase 3: ops-microk8s commit + push; `just test-suite vllm` and `just test-suite kgateway` pass; `.218` released. Verified 2026-12-08 (UTC), pushed `0bb2719..b793635` by the user:
  - ArgoCD `vllm` Synced/Healthy at `b793635` (Automated prune+selfHeal; the sync finished 00:24:38Z; no conditions). The first check, before the sync finished, showed OutOfSync.
  - `vllm/vllm-router-service`: type ClusterIP, clusterIP `10.152.183.85` (unchanged), no `status.loadBalancer.ingress`, no nodePort, no MetalLB annotation. Ports 80 and 9000.
  - No pod restarts or renames: router `vllm-deployment-router-5695dfd4fd-rwdml` (5 restarts, unchanged), engine `vllm-qwen25-7b-deployment-vllm-7bbdf54d59-z8jp5` (0 restarts, unchanged). Both Ready.
  - `.218` released: no Service in the cluster holds 192.168.0.218; `curl http://192.168.0.218/health` fails to connect (curl exit 7).
  - `just test-suite vllm`: PASS 1/1, including the new `router-service-cluster-ip` step. `just test-suite kgateway`: PASS 1/1. `just test`: PASS 19/19. `just pods-unhealthy`: none.
  - freshrss `just test-streams`: PASS 1/1. Streams pod `streams-8446bb5dc5-6xfj2` (10.1.1.139): Ready, 0 restarts, 0 ERROR lines and 0 401/connection failures since 23:57Z. No chat request from the streams pod since the push (no new entries were processed in that window, so none was expected).
  - Router chat requests since the push came from the test suites: `10.1.93.0` (mullet, the suite's direct calls, including the expected 401s) and `10.1.201.209` (the kgateway proxy, the suite's gateway calls). Nothing from unknown sources.
- [x] docs (documenter); #157 note
