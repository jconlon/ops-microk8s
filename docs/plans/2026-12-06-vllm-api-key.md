# 2026-12-06: require an API key on vLLM (issue #167)

Issue: https://github.com/jconlon/ops-microk8s/issues/167 (follow-up from #158)

## Goal
https://vllm.verticon.com (the OpenAI-compatible API) accepts anonymous requests. Since #158 its route timeout is 10m, so an anonymous caller can hold the GPU on whale for up to 10 minutes per request.

Require an API key. The key comes from GSM, through teller, into a K8s Secret; it is never in git.

## Acceptance criteria (from the issue)
- A request without a key gets 401; a request with the key works.
- `just test-suite vllm` passes, reading the key from the Secret without printing it.
- No key in git; `just lint-secrets` is clean.
- CLAUDE.md is updated.

## Status
- [x] researcher: deployment shape, how auth is enforced, callers, key plumbing, test changes, rollout order
- [x] user decisions (2026-12-06): all four as recommended:
  - D1: yes; retire LB .218 as a second step, after freshrss-streams moves to the in-cluster router address (tracked in #169);
  - D2: yes; add a NetworkPolicy so only router pods can reach the engine on port 8000;
  - D3: freshrss-streams ships optional key support first; tracked in #168;
  - D4: yes; pin the chart to 0.1.14.
- [ ] #168 shipped (freshrss-streams optional key)
- [ ] human: GSM secret + teller Secrets (vllm, freshrss) + workstation file
- [x] coder (2026-12-06): values `vllmApiKey` block, chart pinned to 0.1.14, NetworkPolicy in `vllm-gitops/manifests/` (new third source of the `vllm` app), teller entry + runbook, tests, route comment. **Release note:** the `vllm` Application is not managed by any app-of-apps (applied by hand), so the pin and the new manifests source take effect only after `kubectl apply -f argoCD-apps/vllm-app.yaml`; the values change goes live on push alone.
- [x] reviewer + auditor (no blocking defects; fixes applied in coder round 2)
- [x] coder round 2 (2026-12-06): dev-mode warning in values; workstation-file `chmod 600` in the teller runbook (`project: dot` kept: every other teller file uses `dot`, and teller only uses it as a label); tests: wait for router model discovery before the 401 checks, empty/missing Secret fails the step, `vllm-models-endpoint` reworded, new valid-key-through-gateway step; release runbook + rollback below; D1 tracked in #169.
- [x] documenter (2026-12-06): CLAUDE.md (route-timeout bullet, new vLLM Key Components entry, service-access key note, `.teller-vllm.yml` file-structure line), README.md (component line, addresses, API key + examples over https with the key from the workstation file, rotation, NetworkPolicy, test description, chart pin + unmanaged-Application apply, tree, service table), docs/vllm.html (stat card, access table, API key + NetworkPolicy sections, examples, consumer note, ops commands), docs/networking.html (route timeout, hostname table), docs/index.html (endpoint rows, doc card). scripts/README.md's teller table does not list `.teller-vllm.yml`, so it was left as is.
- [x] release Phase 1 (commit) — `827b993` (local, not pushed; push held until #168 ships and the Secret exists)
- [x] release Phase 2 (verify), 2026-12-07, after whale's reboot (the outage in the pre-reboot record is over; the engine was Ready from the post-reboot start). Results:
  - Engine `vllm-qwen25-7b-deployment-vllm-7bbdf54d59-z8jp5` Running, Ready, 0 restarts. Router Ready (5 restarts recorded on it).
  - ArgoCD `vllm` Synced/Healthy, chart 0.1.14, revision `d36f42a` for the values and manifests.
  - NetworkPolicy `vllm-engine-allow-router-only` present.
  - `just test-suite vllm`: PASS 1/1, all 14 steps including api-key-secret-present, chat-completion-without-key-rejected, chat-completion-wrong-key-rejected, gateway-without-key-rejected, gateway-with-key-accepted, engine-not-reachable-directly (run from mullet, not the engine node, so the check is meaningful). The first background run was cut off; the foreground rerun is the result.
  - Gateway spot checks by hand (no key printed): wrong key with the real model → 401; no key with the real model → 401. An unknown model name with a wrong key returns 404 from the router before the key is checked (not a fault).
  - `just test-suite kgateway`: PASS 1/1. `just test`: PASS 19/19. `just pods-unhealthy`: no unhealthy pods.
  - freshrss-streams `deploy/streams` 1/1 Ready, 0 restarts, image `36fab21`. `VLLM_API_KEY` set (checked by presence only). 0 "401/unauthorized" lines and 0 vLLM error lines in its log since 07:00 UTC.
  - Cleanups (approved 2026-12-06): NOT DONE. The Bash command to delete Secret `vllm/hf-token-secret` was denied by the auto-mode permission classifier. The Secret has one key, `token`, with an empty value, and no pod, Deployment, StatefulSet, Job or repo file references it. A read-only `du` of the Qwen model caches in the engine pod gave no output, so the cache size is not measured. Nothing was deleted. Both need a user decision.
- [x] Cleanups done by the user, verified 2026-12-07 (see the note below). `vllm/vllm-secrets` and `vllm/vllm-api-key` untouched.

### Cleanups (2026-12-07)
- Deleted Secret `vllm/hf-token-secret`: created by hand, one key `token` with an empty value, referenced by no pod, Deployment, StatefulSet, Job, CronJob or repo file. Verified gone; `vllm-secrets` and `vllm-api-key` still present.
- Deleted the unused non-AWQ model cache `/data/hub/models--Qwen--Qwen2.5-7B-Instruct` and its lock `/data/hub/.locks/models--Qwen--Qwen2.5-7B-Instruct` on PVC `vllm-qwen25-7b-storage-claim` (about 15G). The engine serves only `Qwen/Qwen2.5-7B-Instruct-AWQ`; `models--Qwen--Qwen2.5-7B-Instruct-AWQ` and its lock are kept.
- Space: 30G available before; 44G available after (`df -h /data`, 5.3G used of 49G).
- Afterwards: engine Ready, 0 restarts; router Ready (its 5 earlier restarts are unchanged); `just test-suite vllm` PASS 1/1; `just pods-unhealthy` reports no unhealthy pods.

## Researcher (2026-12-06, read-only)

### Deployment shape
- vLLM production-stack Helm chart `vllm-stack` (repo `https://vllm-project.github.io/production-stack`). `argoCD-apps/vllm-app.yaml` has `targetRevision: "*"` (unpinned); the app currently renders **0.1.14**.
- Router `lmcache/lmstack-router:v0.1.11` (Deployment `vllm-deployment-router`, on trout, RollingUpdate). Engine `vllm/vllm-openai:v0.20.2` (Deployment `vllm-qwen25-7b-deployment-vllm`, on whale, already `strategy: Recreate`).
- Services in `vllm`:

  | Service | Type | Ports |
  |---|---|---|
  | `vllm-router-service` | **LoadBalancer `192.168.0.218`** | 80→8000 (NodePort 31390), 9000 lmcache (NodePort 30189) |
  | `vllm-qwen25-7b-engine-service` | ClusterIP | 80→8000, 55555 zmq, 9999 ucx |

  There is no NetworkPolicy in `vllm`.

### Where auth is enforced (verified in the running code)
- **Router: never checks the client.** `_build_backend_request_headers` forwards all request headers except hop-by-hop ones (host, connection, keep-alive, proxy-connection, transfer-encoding, content-length, upgrade, te, trailer). So the client's `Authorization` header **is passed through** to the engine. The router reads `VLLM_API_KEY` from its env for its own calls to the engine: service discovery `/v1/models` and the `/sleep`, `/wake_up` and `/is_sleeping` proxy. **The router must get the key too**, or discovery gets a 401, it lists no models, and every request fails. Its `log.py` redacts `Authorization`.
- **Engine: the `AuthenticationMiddleware` checks only paths that start with `/v1`.** It compares SHA-256 hashes in constant time and returns 401 `{"error":"Unauthorized"}`. It reads `--api-key` (a list) or else the env var `VLLM_API_KEY` (one key).
- Engine routes (from its `/openapi.json`) that need **no key**:
  - `/health`, `/metrics`, `/ping`, `/load`, `/version`;
  - `/tokenize`, `/detokenize`;
  - and, **using the GPU**: `/invocations` (SageMaker-style, takes completion payloads), `/inference/v1/generate`, `/generative_scoring`. Also `/scale_elastic_ep` and `/is_scaling_elastic_ep`.
- Through the router, only the router's own route list reaches the engine. Every path that uses the GPU through the router is `/v1/*`, so it is gated. `/tokenize` and `/detokenize` stay open (CPU only).
- **Bypass:** any pod, and any node (the chainsaw test runs from mullet), can call the engine ClusterIP or pod IP directly on `/invocations` or `/inference/v1/generate` without a key. Closing this needs a NetworkPolicy on the engine pods (decision D2).
- The router's own `/v1/models`, `/engines`, `/version` and `/health` stay open. They answer locally and only reveal information.
- Router `/v1/files` and `/v1/batches` are registered, but the batch API is not enabled (`--enable-batch-api` is off).
- `/sleep` is not served by the engine (`VLLM_SERVER_DEV_MODE` is off), so the router's key injection on `/sleep` is harmless. Never enable dev mode.
- Probes: engine startup/readiness/liveness use `/health`; router readiness/liveness use `/health`. Both stay open. **Prometheus does not scrape vLLM at all**: no ServiceMonitor, chart `serviceMonitor` is off, `up{namespace="vllm"}` is empty. The router scrapes engine `/metrics` every 15 s; that endpoint stays open. Nothing to fix for metrics.

### Chart values (rendered with `helm template` against 0.1.14 and diffed)
Add one block under `servingEngineSpec`. The chart injects `VLLM_API_KEY` from a `secretKeyRef` into **both** the engine and the router: the router falls back to `servingEngineSpec.vllmApiKey` when `routerSpec.vllmApiKey` is empty. The diff is exactly those two env entries; no Secret is rendered by the chart.
```yaml
servingEngineSpec:
  vllmApiKey:
    secretName: "vllm-api-key"
    secretKey: "token"
```
Never use the string form (`vllmApiKey: "<key>"`): it puts the key into the values file and into the chart-generated `vllm-secrets`.

### Callers (aggregate, router and engine access logs since the pods started on 2026-11-28, about 8 days)
| Caller | Path | Recent traffic | What must change |
|---|---|---|---|
| kubelet probes | router/engine `/health` | ~49k router, ~600 engine | none (stays open) |
| router → engine | engine `/metrics`, `/v1/models`, proxied `/v1/*` | ongoing | router gets `VLLM_API_KEY` from the same values block |
| kgateway (`cluster-gateway` pod 10.1.201.209) | https://vllm.verticon.com | 3× chat 200, 1× chat 400, 3× `/v1/models`, 11× `GET /` 404 | clients must send `Authorization: Bearer` |
| `tests/vllm` (from mullet, 10.1.93.0) | engine ClusterIP: `/health`, `/v1/models`, `/v1/chat/completions` | 1 run | send the key; move to the router ClusterIP if D2 adds a NetworkPolicy |
| `tests/kgateway` | `https://vllm.verticon.com/health` | — | none (`/health` is open) |
| **freshrss-streams** (`freshrss/streams` on whale; ConfigMap `VLLM_BASE_URL=http://192.168.0.218`, from `jconlon/freshrss` `argo/manifests/streams/configmap.yaml`) | LB → router `/v1/chat/completions` | **0 summaries in 7 d** (`freshrss_streams_summary_total`) | **The code has no API-key support** (`StreamsApp.java` reads only `VLLM_BASE_URL`, `VLLM_MODEL`, `VLLM_TIMEOUT_SECONDS`, `VLLM_MAX_INPUT_CHARS`). It needs an optional `VLLM_API_KEY` env var sent as `Authorization: Bearer`, plus a `secretKeyRef` to Secret `freshrss/vllm-api-key`. **Ship this before enforcement**, in the freshrss-streams and freshrss repos (`project` issue). |
| Docs and README examples | `curl http://192.168.0.218/...`, Python `api_key="none"` | — | documenter: add the key header and read the key file |

- Nothing in `devbox.json`, `scripts/` or `justfile` calls the API (`just vllm-status` uses only kubectl).
- No Argo workflow or other ConfigMap references vLLM.
- kagent was removed (#112).
- uvicorn access logs record no user agents.

### Key plumbing
- GSM secret: **`vllm-api-key`**. Generate it with `openssl rand -hex 32` (recommended). The user may use their vault instead, so lengths vary: checks are only "non-empty, no CR/LF".
- `teller/.teller-vllm.yml`: add `VLLM_API_KEY: path: projects/1000827005146/secrets/vllm-api-key/versions/latest` next to `HF_TOKEN`. **Update (2026-12-06):** the `HF_TOKEN` entry was dead (GSM `huggingface-token` never existed; added in 95f736f, #50, "for future gated model support") and teller fails the whole run when any path is missing, so it blocked every #167 teller command; it was removed. Nothing uses an HF token (the model is public and cached on the PVC). Add a comment block that mirrors `.teller-argo-events.yml`: create, verify by byte count, rotation, ordering. Fix `project: dot` → `ops-microk8s` (cosmetic, optional).
- K8s Secrets, key `token`, created out-of-band by teller and not tracked by ArgoCD, so prune leaves them alone:
  - `vllm/vllm-api-key`;
  - `freshrss/vllm-api-key`, for streams.
- Workstation copy: `~/.config/verticon/vllm-api-key`, mode 600, as with the argo-events token.
- **Rotation:** the key is an **env var**, so it is read only at startup.
  1. Add a new GSM version.
  2. Re-run teller for both namespaces and the workstation file.
  3. `kubectl rollout restart deploy -n vllm` (router and engine). The engine restart takes **~8 min of GPU downtime**.
  4. Restart `freshrss/streams`.

  There is a single key and no overlap window. Overlap is possible only with `--api-key k1 k2` in `extraArgs`, which would put the keys in the pod spec, so it is rejected.
- **Ordering:** if the change is pushed before `vllm/vllm-api-key` exists, the outcome is loud, not silent like the argo-events case:
  - Recreate kills the old engine pod first.
  - The new engine pod sits in `CreateContainerConfigError`, so the **API is fully down** for every caller.
  - The new router pod is stuck the same way; the old router keeps running but has no engine.
  - Kubelet retries, so it recovers by itself once the Secret exists.

  The Secret must still exist first.

### Rollout impact
- The values change edits the pod templates of both Deployments, so both roll in one sync.
- Engine: Recreate is already set and required (one GPU, RWO PVC). The last cold start took **~8 min** from scheduled to Ready (2026-11-28: 07:39:10 → 07:47:12, model cached on the PVC). Expect ~8–10 min of GPU/API downtime.
- Router: rolling, ~2 min.

### Test changes (`tests/vllm`)
- Read the key without printing it, passing the header on stdin:
  ```sh
  kubectl get secret vllm-api-key -n vllm -o jsonpath='{.data.token}' | base64 -d | tr -d '\r\n' \
    | { IFS= read -r K || true; [ -n "$K" ] || exit 1; printf 'Authorization: Bearer %s\n' "$K"; } \
    | curl -sf -H @- -H 'Content-Type: application/json' -d '{...}' http://$SVC/v1/chat/completions
  ```
  Never `echo` the key or use `set -x`.
- New steps:
  - no key → `401` on `POST /v1/chat/completions`, checked with `-w '%{http_code}'`;
  - a wrong key → `401`;
  - optionally the same through the gateway with `--resolve vllm.verticon.com:443:192.168.0.224`.
- If D2 is adopted:
  - switch the test target from the engine ClusterIP to the `vllm-router-service` ClusterIP (the router reaches the engine by pod IP);
  - add a bypass check: `curl --max-time 5` to engine ClusterIP `/invocations` must fail to connect.
- Keep `/health` (no key) and the chat-completion content assertions. Send `/v1/models` with the key.

### Route timeout (#158)
Keep `request: "10m"`; update only the comment. Why:
- After this change an anonymous caller is rejected before reaching the GPU.
- A finite bound still limits a leaked key or a runaway client.
- 8192-token completions finish well under 10 min on whale; freshrss-streams times out at 120 s.
- Do not switch to `0s`: the plain-HTTP LB path has no Envoy timeout anyway.

### Decisions for the user
- **D1 — LB `192.168.0.218`.** It is plain HTTP, so the key would cross the LAN in cleartext.
  - Recommended: point freshrss-streams at `http://vllm-router-service.vllm.svc.cluster.local`, then set `routerSpec.serviceType: ClusterIP` and drop the MetalLB annotation. kgateway becomes the only external entry, as in #152.
  - This frees `.218`. The README and docs use `.218` examples, which must change.
  - Can be a Phase 2 or a follow-up.
- **D2 — NetworkPolicy on the engine pods.** Allow ingress on 8000 only from router pods, which closes the `/invocations` and `/inference/v1/generate` bypass.
  - Recommended.
  - Calico allows kubelet probes from the local host; the `apicurio-registry` policy is precedent.
- **D3 — freshrss-streams.** Its code change and deploy go first, as a `project` issue in freshrss-streams/freshrss. Alternatively, accept that its summaries fail until it ships; it is idle now.
- **D4 — pin the chart.** Recommended: `targetRevision: "0.1.14"`, so a chart bump cannot silently change `vllmApiKey` handling.

## Release runbook

Order matters: the values change goes live on push, and the engine has no rollout overlap (Recreate, one GPU).

1. **#168 is live**: freshrss-streams with optional `VLLM_API_KEY` support is deployed (otherwise its summaries fail after enforcement).
2. **Human: create the key material** (never an agent; see the runbook in `teller/.teller-vllm.yml`):
   - GSM secret `vllm-api-key`;
   - K8s Secrets `vllm/vllm-api-key` and `freshrss/vllm-api-key` (key `token`);
   - workstation file `~/.config/verticon/vllm-api-key` (mode 600).

   **Done 2026-12-06, not via teller:** the dead `HF_TOKEN` entry made teller fail (`Secret [.../huggingface-token] not found`), so the two K8s Secrets and the workstation file were created directly with `gcloud secrets versions access latest --secret=vllm-api-key | kubectl create secret generic vllm-api-key ... --from-file=token=/dev/stdin` (and the same `gcloud` output to the workstation file). The entry has since been removed, so the teller runbook works again for rotation.

   Verify without printing: `wc -c` (non-zero), CR/LF count 0, and `cmp` between the vllm Secret, the freshrss Secret and the workstation file (silent = match).
3. **Push** the commit. ArgoCD syncs the values change (both Deployments get `VLLM_API_KEY`).
4. **Immediately, human:** `kubectl apply -f argoCD-apps/vllm-app.yaml`. The `vllm` Application is not managed by any app-of-apps, so the chart pin (0.1.14) and the third source (`vllm-gitops/manifests`, the NetworkPolicy) take effect only now.
5. **Wait for the engine:** Recreate strategy, ~8–10 min of GPU/API downtime until the new engine pod is Ready. The router rolls in ~2 min.
6. **Verify:** `just test-suite vllm`, then `just test-suite kgateway`.

### Rollback: `serving-pod-ready` stalls

If the engine pod never becomes Ready after the NetworkPolicy lands (suspect: the policy blocking kubelet `/health` probes on Calico v3.28.1, despite host-to-local-pod being allowed by default):

1. Disable auto-sync on the `vllm` Application (`argocd app set vllm --sync-policy none`), so ArgoCD does not re-create the policy.
2. `kubectl delete networkpolicy vllm-engine-allow-router-only -n vllm`.
3. Confirm the engine becomes Ready, then investigate (Calico Felix logs on whale, probe events) before re-enabling auto-sync.

The API key itself is independent of the NetworkPolicy and stays enforced during this rollback.

**Accepted risk:** whale's host network (and anything running with `hostNetwork` on whale) can still reach the engine pod directly, including the keyless `/invocations` and `/inference/v1/generate` paths, because Calico always allows host-to-local-pod traffic. The NetworkPolicy only closes the path from other pods and other nodes.
