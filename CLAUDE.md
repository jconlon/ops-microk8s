# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## System Prompt: Startup, Global–Project Memory, and User Identification

For every Claude Code session in this project, follow these startup steps in order:

1. **User Identification (Global Memory)**
   - Retrieve user identification from global memory (via the memory MCP persistent store).
   - If "jconlon" is not already identified as the default_user in global memory, add or update this entity accordingly.
   - Throughout all interactions, treat "jconlon" as the default_user.

2. **Global Memory Retrieval**
   - Say "Remembering global memory..." and retrieve all relevant information from the global memory store (via memory MCP server).
   - When discussing persistent rules or reusable procedures, specify that these come from global memory.

3. **Project Memory Retrieval**
   - Say "Remembering project memory..." and load all project-specific context from the "Memories" section of this CLAUDE.md.
   - When referencing local workflows, specific script usage, infrastructure, or sensitive details, make clear these originate solely from project memory.

4. **Memory Context Usage**
   - When providing answers or executing tasks, always clarify which memory source (global or project) the information is from:
     - e.g., "According to global memory..." or "From project memory..."
   - If it is ever unclear where new information belongs, ask:  
     “Should this be remembered globally (across all projects) or for this project only?”

5. **Scripts Reference**
   - Read `scripts/README.md` to load the current list of available scripts, their purpose, and usage.
   - When asked about available scripts or how to run an operation, consult `scripts/README.md` first.

Please follow these memory protocols at the beginning of each Claude Code session or chat in this repository. Refer to the [Memory Integration Protocol](#memory-integration-protocol), [Memories](#memories), and [Global Persistent Memory (via Memory MCP)](#global-persistent-memory-via-memory-mcp) sections below for operational details.

## Repository Overview

This repository contains the infrastructure configuration for a MicroK8s cluster with 8 nodes: mullet, trout, tuna, whale, gold, squid, puffer, and carp. The cluster uses Rook/Ceph for distributed replicated storage. Monitoring is provided by Prometheus/Grafana.

## Task runner

- This repo uses `just` as the canonical interface for developer workflows.
- Prefer `just <recipe>` instead of ad hoc bash commands whenever a recipe exists.
- Start by running `just --list` if you need to discover available tasks.

## Work Scope

This repository covers **cluster infrastructure creation and management** — the platform layer that all projects run on. It is the **focal repo for cluster maintenance** and holds the dot-agent-deck orchestration (`.dot-agent-deck.toml`, guide: `docs/agents/dot-agent-deck-orchestration.md`).

**In scope:**

- Cluster provisioning, node management, and MicroK8s configuration
- Core platform services: ArgoCD, Rook/Ceph, MetalLB, Prometheus/Grafana, Loki, cert-manager
- Shared infrastructure: PostgreSQL operator, Kafka/Strimzi, Harbor registry, Argo Workflows/Events
- Cluster-wide secrets, RBAC, and networking
- Infrastructure issues raised by projects (e.g., a project needs a new secret, storage class, or service)

**Out of scope:**

- Machine and network maintenance (OS configuration, tooling) → [`dotfiles`](https://gitlab.com/jconlon1/dotfiles) repo (GitLab, private): the sibling focal repo, not a child of this one; it works with the `docs` repo (GitLab, private)
- Project-specific development and application logic → tracked in each project's own repo and tagged with the `project` label in their issues

Projects may open issues here when they need cluster-level support (secrets, storage, ingress, service accounts, etc.). `ops github issues-all` lists issues across the GitHub repos only, not GitLab.

**Dependent repos:**

| Repo | Host | Link to the cluster |
|---|---|---|
| `freshrss` | GitHub | Holds the manifests for the FreshRSS review pipeline: Kafka connectors and the `streams` Deployment |
| `freshrss-streams` | GitHub | Runs as `streams` in namespace `freshrss`; uses Kafka, Apicurio and vLLM; `just push` triggers its image build here |
| `project-templates` | GitHub | Holds the canonical `post-push` CI hook that calls the Argo Events webhook; new project repos start from it |

The `news` site repo is related too: `ops freshrss update-*` writes its pages from FreshRSS and Ceph data. `issues-all` also covers repos with no active cluster link in this repo's files: `freshrss-producer` and `freshrss-enricher-article` (deprecated, not deployed), `jellyfin` (archived; its manifests are in `jellyfin-gitops/`, see `docs/adr/0001-app-repo-vs-monorepo.md`) and `mcp-testing` (not mentioned elsewhere here).

## Architecture

### Cluster Configuration

- **Platform**: MicroK8s v1.32.13 on Ubuntu
- **Nodes**: 8-node HA cluster (3 control plane nodes: mullet, trout, whale)
  - Original nodes: mullet (Ubuntu 24.04), trout (Ubuntu 24.04), tuna (Ubuntu 24.04), whale (Ubuntu 22.04)
  - Dell R320 nodes (Ceph storage): gold (Ubuntu 24.04), squid (Ubuntu 24.04), puffer (Ubuntu 24.04), carp (Ubuntu 24.04)
- **LoadBalancer**: MetalLB with IP range 192.168.0.200-192.168.0.230
- **Storage**: Rook/Ceph distributed storage with 3-way replication across Dell R320 nodes (16TB total capacity)

### Key Components

- **ArgoCD**: GitOps deployment tool, self-managed via Helm
- **Rook/Ceph**: Distributed storage system with 3-way replication
  - **Scrub settings**: `spec.cephConfig.osd` in `rook-ceph/cluster/ceph-cluster.yaml` (app `ceph-cluster`, auto-sync) sets `osd_mclock_profile: high_client_ops` (Ceph 18.2.4 default: `balanced`) and `osd_max_scrubs: 1` (default: 3). Why: deep scrubs on the four HDD OSDs correlate strongly with Kafka controller elections and request timeouts (cause not proven). This is a first step: it should remove overlapping scrubs but may do little for a single scrub. If stalls continue, next options are the Kafka timeouts, or SSD for the Kafka volumes or the OSD DB/WAL
  - **Rollback and overrides**: a plain `git revert` does not undo these settings, because Rook leaves removed keys in the mon config store; set the values to `"balanced"` and `"3"` and push. A value set by hand with `ceph config set` is overwritten at the next full operator reconcile, so for a faster rebuild after a disk loss set `osd_mclock_profile: "high_recovery_ops"` temporarily in the CR. Check the profile name for typos: an invalid one reaches an assert in the OSD code
  - **Never print credentials**: never run `ceph config dump` or `ceph config get mgr` unfiltered (they print the dashboard's RGW access and secret key, which belong to an all-powerful RGW system user), and always filter `radosgw-admin user info` (it prints keys). Read single options by name instead: `ceph config get osd <option>`
- **Monitoring**: Prometheus stack with Grafana dashboards
- **PostgreSQL**: CloudNativePG operator managing PostgreSQL clusters
- **Kafka**: Strimzi operator, 3-broker KRaft cluster (no ZooKeeper), `kafka-system` namespace
  - External (MetalLB): `192.168.0.213:9094` — use IP, not DNS (broker reconnect requires it)
  - Internal: `kafka-kafka-bootstrap.kafka-system.svc.cluster.local:9092`
- **Apicurio Registry**: v2.6.4.Final — the cluster's only schema registry (Confluent Schema Registry at `192.168.0.214:8081` has been decommissioned); `apicurio-registry` namespace
  - Query from the CLI with `ops kafka schema-list` / `schema-get` / `schema-versions` / `schema-config` (via the ccompat API)
  - REST API: `https://schema-registry.verticon.com/apis/registry/v2`
  - Confluent-compatible endpoint (used by `ops kafka`): `https://schema-registry.verticon.com/apis/ccompat/v6`; in-cluster callers (Kafka Connect, freshrss-streams) use `http://apicurio-registry-service.apicurio-registry.svc.cluster.local:8080/apis/ccompat/v6`
  - UI: `https://schema-registry.verticon.com/ui`
  - Backed by `production-postgresql/apicurio` database; credentials via `teller/.teller-apicurio.yml`
  - Operator: `quay.io/apicurio/apicurio-registry-operator:1.1.3` (v2, UBI8 — v3 requires x86-64-v3 CPU, incompatible with cluster nodes)
  - Phase 2 pipeline cutover completed June 2026 (freshrss#59, freshrss-streams#12 closed)
- **Loki**: Grafana Loki log aggregation (`loki` namespace) — all pod logs + OS syslog; Grafana datasource at http://loki-gateway.loki.svc:80; external access via https://loki.verticon.com (see kgateway entry below). The plain-HTTP MetalLB IP `http://192.168.0.220` is kept on purpose for external Promtail pushes, `logcli` (`LOKI_ADDR` in devbox.json) and `ops loki` — see `loki-gitops/helm/loki-values.yaml`
- **Argo Workflows**: CI/CD engine at https://workflows.verticon.com; `argo-workflows` namespace
  - **Login (#152)**: argo-server is ClusterIP with `--auth-mode=client`; the only entry is https://workflows.verticon.com via kgateway (the plain-HTTP LB `192.168.0.209:2746` and NodePort 32056 are gone; `.209` is free in the MetalLB pool). The UI/API need `Authorization: Bearer <K8s token>` — run `ops argo token` (or `just argo-token`): it copies `Bearer <token>` to the clipboard with xclip (no `-loops`: on GNOME/Wayland the XWayland bridge used up `-loops 1` at once, so nothing pasted) and never prints it; paste it into the UI login box. A detached job clears the clipboard after 60 s if it still holds the token (hash compare); a new run stops the earlier job so its own 60 s apply. Clipboard history managers may keep their own copy. Token: Secret `argo-workflows/argo-ui.service-account-token` of the dedicated ServiceAccount `argo-ui` (filled in by Kubernetes, managed by ArgoCD — not in GSM/teller; `argo-workflows-gitops/templates/argo-ui-token.yaml`). Rotate: delete the Secret; ArgoCD recreates it with a new token; run `ops argo token` again. Plain HTTP redirects (301) to HTTPS and responses carry HSTS, as on every gateway host (#154). NetworkPolicy `argo-workflows/argo-server-ingress` (#155) admits TCP 2746 only from the kgateway proxy pods, so other pods and nodes cannot reach argo-server directly (exception: the host network of its own node; kubelet probes unaffected). A renumbered server port (chart upgrade) must be updated in the policy in the same change; the `argo-server-port-2746` test fails closed
  - **Warning:** until #144 (RBAC not enforced — AlwaysAllow) is fixed, this token is effectively cluster-admin and never expires — treat it like a root credential and rotate after any suspected exposure. Client mode accepts any valid cluster token. The `argo-ui` Roles (argo-workflows: workflow/template/cron CRUD, logs/events read; argo-events: event sources/sensors/eventbus read; ClusterWorkflowTemplates read) only take effect once #144 lands; UI artifact download may then need extra RBAC (revisit with #144)
  - The `argo` CLI, `ops ci`, `just test-build-e2e` and the git-push Sensor use kube mode (K8s API via kubeconfig/SA) and are unaffected — no `ARGO_SERVER` needed. To use the CLI through the gateway instead: `ARGO_SERVER=workflows.verticon.com:443 ARGO_SECURE=true ARGO_HTTP1=true ARGO_TOKEN=...` (`ARGO_HTTP1` is required through Envoy)
  - `image-build-push` ClusterWorkflowTemplate — builds images via Kaniko and pushes to Harbor; callable from any namespace
  - `ci-tools` image at `registry.verticon.com/library/ci-tools:latest` — contains `git`, `gh`, `yq`; source at `images/ci-tools/Dockerfile`; rebuild with `argo submit --from clusterworkflowtemplate/image-build-push -p repo-url=https://github.com/jconlon/ops-microk8s -p image=registry.verticon.com/library/ci-tools:latest -p context=images/ci-tools`. **After a rebuild, update the `ci-tools:latest@sha256:` digest pin in `argo-workflows-gitops/templates/image-build-push.yaml`**, or `create-pr` keeps running the old image (#145 / D7 tracks moving to immutable tags)
  - To build any image: `argo submit -n argo-workflows --from clusterworkflowtemplate/image-build-push -p repo-url=<repo> -p image=registry.verticon.com/<project>/<name>:<tag> -p context=<subdir>`
  - Hardened in #141 Release 1: parameters are validated and fail closed; `revision` must be a branch name or a full 40-hex SHA reachable from a branch of origin (tags, PR refs and fork commits are rejected); the GitHub PAT reaches git only through an env-only credential helper; images are pinned by digest (alpine/git v2.54.1, kaniko v1.24.0, ci-tools); the SA token is not mounted into user containers — the executor token comes from Secret `argo-workflow.service-account-token` (rotate by deleting it; ArgoCD recreates it); runs are capped at 1h (`activeDeadlineSeconds: 3600`) so a run stuck in FailedMount cannot hang. Follow-ups: #144 (RBAC not enforced — API server runs AlwaysAllow), #145 (Harbor robot scope / tag immutability), #142 (kaniko archived upstream)
- **Argo Events**: Event-driven automation companion to Argo Workflows; `argo-events` namespace
  - WebhookEventSource at `https://events.verticon.com/push` (kgateway is the only external HTTP entry point — the plain-HTTP `192.168.0.221` LB was removed in #141 Release 2). Requires `Authorization: Bearer <token>`; an HTTP POST without a valid token gets **401** and creates nothing (in-cluster callers too — the check runs in the EventSource pod). **Not covered:** the EventBus is Kafka (topic `argo-events-default`) and the Strimzi external listener `192.168.0.213:9094` has no TLS/authn/authz, so anyone on the LAN or any pod can produce a forged event the Sensor acts on without a token (allowlist still applies) — tracked in #147 (the EventBus stays on Kafka; no NATS). Token: GSM `argo-events-git-push-webhook-token` (recommended generator `openssl rand -hex 32`; the current version was made by hand, so its length is not 64 — verify by comparing Secret and workstation file with `cmp`, see `docs/ci-webhook-auth.html`) → K8s Secret `argo-events/git-push-webhook-token` (key `token`) via `teller/.teller-argo-events.yml`; the Secret **must exist before** the authSecret change is pushed (if missing, the new pod hangs in ContainerCreating and the old, unauthenticated pod keeps serving — auth silently not enforced). Callers read `~/.config/verticon/argo-events-token` (mode 600; env `ARGO_EVENTS_TOKEN` overrides for CI/one-offs) and pass the header to curl on stdin (`-H @-`). Rotate: new GSM version → re-run teller (the token is re-read per request; kubelet refreshes the volume in ~60-90 s; `kubectl delete pod -n argo-events -l eventsource-name=git-push` only for an immediate switch) → refresh workstation token files (single token, no overlap: 401 until refreshed)
  - `git-push` Sensor submits a Workflow from the `image-build-push` ClusterWorkflowTemplate in `argo-workflows` on POST — only if all six payload fields pass its anchored allowlist (`repo`/`spec-repo-url` under `https://github.com/jconlon/`, full 40-hex `commit`, `image` under `registry.verticon.com/<project>/`, DNS-label `service` ≤ 41 chars); dropped events still return HTTP 200. Payload and caller hook (`project-templates/scripts/hooks/post-push`): see `scripts/hooks/README.md`
  - `kubectl get eventbus,eventsource,sensor -n argo-events` — check resource status
- **kgateway**: Envoy-based Gateway API implementation, `kgateway-system` namespace — fronts all HTTP(S) ingress traffic, replacing the old per-service MetalLB IP + Caddy pattern (issue #108)
  - **No per-service LoadBalancer IPs (#157)**: an HTTP service must be ClusterIP plus an `HTTPRoute`. ArgoCD, Grafana, Prometheus, Alertmanager, FreshRSS, pgAdmin, Wallabag, Hasura, Kafka UI, Harbor, Apicurio and Ceph RGW were converted (`.200`-`.205`, `.212`, `.215`, `.217`, `.219`, `.222`, `.223` are free). Cosmo is cluster-only, with no hostname, until #48 locks down its MCP gateway (`.216` is free): `kubectl port-forward -n cosmo svc/cosmo-router 3002:3002 5025:5025`. Kept on purpose: Loki `.220`, PostgreSQL, Kafka. `just test-suite cluster` fails on any LoadBalancer Service that is not allowlisted. If the gateway is down, reach ArgoCD with `kubectl port-forward -n argocd svc/argocd-server 8080:80`
  - Shared `Gateway` (`cluster-gateway`) on a single MetalLB IP `192.168.0.224` — one HTTP listener (port 80, not used for ACME) + one HTTPS listener per migrated hostname (SNI-routed)
  - **HTTP → HTTPS + HSTS (#154)**: one catch-all `HTTPRoute` `http-to-https-redirect` in `kgateway-system` (`hostnames: ["*.verticon.com"]`) on the port-80 `http` listener sends every `http://<host>.verticon.com/<path>?<query>` a 301 to the same `https://` URL; port-80 traffic never reaches a backend, and a Host outside `*.verticon.com`, or the bare IP, gets 404 (any `*.verticon.com` name is redirected, even one with no HTTPS listener). New hosts need no redirect route of their own. The `http` listener has `allowedRoutes.namespaces.from: Same`, so only `kgateway-system` routes can attach to port 80 — every service route must set `sectionName: https-<svc>`. Every HTTPS route sets `Strict-Transport-Security: max-age=31536000` (no includeSubDomains, no preload) via a `ResponseHeaderModifier` (`set` replaces any backend HSTS, e.g. Kafka UI's). **Caveat:** with HSTS, a failed cert renewal is a hard browser error with no click-through for up to a year; undo by sending `max-age=0`. Cert-expiry alerting is in place (#159, see the cert-manager entry below), delivered only to the desktop via `ops alertmanager` (off-box channel: #165). Grafana `root_url` and Prometheus/Alertmanager `externalUrl` are https. `just test-suite kgateway` checks the 301 and HSTS header on every Gateway HTTPS hostname
  - **Route timeouts (#149, #158)**: Envoy (kgateway v2.3.5) cuts every request at a **15 s default route timeout** unless the HTTPRoute sets `rules[].timeouts.request` (it bites SSE streams, long completions and large downloads). Long-lived routes set it: workflows, argocd, jellyfin `0s` (disabled — only for backends that require a login); registry, s3 `1h`; prometheus `5m` (no auth); vllm `10m` (API key required, #167; the finite bound limits a leaked key or a runaway client). Leave `backendRequest` unset (kgateway prefers it over `request`). Envoy's 5 min stream idle timeout still applies everywhere, so a quiet SSE tab reconnects every 5 min. `just test-suite kgateway` checks the values
  - **Websockets (#166)**: upgrades are enabled gateway-wide by ListenerPolicy `kgateway-system/cluster-gateway-listeners` (`kgateway-gitops/resources/listenerpolicy-websocket.yaml`, `enabledUpgrades: [websocket]`; kgateway v2.3.5 has no per-route switch; do not use the deprecated `HTTPListenerPolicy`). The route timeout does not cut an upgraded stream (Envoy arms it only once the request is complete), so no route needed a timeout change; the 5 min stream idle timeout still applies. No websocket over HTTP/2 (RFC 8441) in v2.3.5: browsers open a separate HTTP/1.1 connection. Works through the gateway: Grafana Live, Loki live tail (`logcli --tail`, Grafana Explore Live), Hasura subscriptions (admin secret still required in `connection_init`), Jellyfin's socket. **Accepted risk:** anyone on the LAN can hold Loki tail slots (default 10, up to 1h each) or Grafana Live connections. Changing the ListenerPolicy drains every gateway connection once (up to 10 min) — deploy at a quiet time
  - **Prometheus write-method deny (#166)**: `prometheus.verticon.com` has no auth, so POST and PUT get **403** from the gateway (DirectResponse `monitoring/prometheus-deny-write`, rule `deny-write` in `prometheus-httproute.yaml`), except POST under `/api/v1` (queries, rule `api-post`). This blocks the lifecycle endpoints `/-/quit` and `/-/reload` in every path encoding (a path-only block is bypassable via `/-%2Fquit`: Envoy keeps `%2F` and Go decodes it). Prometheus' config-reloader calls `/-/reload` on localhost and is unaffected. Precondition: the admin API and the remote-write and OTLP receivers stay off — enabling one would expose writes under `/api/v1`. GET is unchanged
  - **Proxy metrics (#173)**: PodMonitor `kgateway-system/cluster-gateway-proxy` (`kgateway-gitops/resources/podmonitor-gateway-proxy.yaml`, app `kgateway-resources`, label `release: prometheus`) scrapes the Envoy proxy on port `http-monitoring` (9091) `/metrics` every 30 s; a keep-list leaves ~211 series (~10 more per new backend), including the xDS-health series `envoy_control_plane_connected_state` and the LDS/CDS `update_success`/`update_rejected` counters (#176). Port 80 and every 443 chain share the stat prefix `http`, so `envoy_http_downstream_*` is gateway-wide (no per-hostname split); per-backend stats are `envoy_cluster_upstream_*` by `envoy_cluster_name` (`kube_<ns>_<svc>_<port>`). PrometheusRule `monitoring/kgateway-alerts` (`monitoring/rules/kgateway-alerts.yaml`, app `cluster-rules`): `KgatewayWebsocketUpgradeRejected` (warning; any websocket upgrade refused in 30 min, a single one included, also on a newly started proxy pod — e.g. a kgateway upgrade that no longer applies the ListenerPolicy), `KgatewayProxyMetricsAbsent` (warning, 30 min) and `KgatewayXdsDisconnected` (warning, #176; a proxy has lost its xDS connection to the controller, or has never reported one, for a few minutes — it keeps serving its last config, but new routes and cert renewals stop reaching it). Delivered only via `ops alertmanager notify` (#165). **Accepted risk:** Prometheus has no auth, so anyone on the LAN can read per-backend request rates, latency and 4xx/5xx counts (incl. the vLLM and events 401 rates) — aggregate counts only, no hostnames/paths/IPs. The proxy's 9091 `/stats` (hostnames, SNI/cert and route names) is restricted by #174 (next bullet)
  - **Proxy NetworkPolicy (#174)**: `kgateway-system/cluster-gateway-proxy-ingress` (`kgateway-gitops/resources/networkpolicy-gateway-proxy.yaml`, app `kgateway-resources`, Ingress only; egress unrestricted) selects the proxy pods. TCP 80/443 stay open to every source (the LB Service uses `externalTrafficPolicy: Cluster`, so clients arrive SNATed — do not narrow it); TCP 9091 (`/metrics`, `/stats`, `/ready`) only from the Prometheus pod in `monitoring` (by its `app.kubernetes.io/name` + `operator.prometheus.io/name` labels); everything else, readiness port 8082 included, is denied (kubelet probes still work: Calico always allows host → local pod). The 9091 listener answers GET only, so POST/PUT never reach Envoy admin. **Accepted exceptions:** the host network of the proxy pod's node (kubelet and hostNetwork pods such as calico-node, metallb speaker, node-exporter, the Ceph CSI plugins) can still reach 9091/8082, and any pod created in `monitoring` with the two Prometheus labels is admitted — both only meaningful once #144 enforces RBAC. **Any new Gateway listener port must be added to the policy's 80/443 rule in the same change** (NetworkPolicy ports are the post-DNAT container ports); until it is, the policy drops it, and the test that the Service targetPorts are exactly 80/443 fails closed. A wrong port there black-holes every HTTP(S) service — deploy policy changes at a quiet time. Rollback: git revert + push; the emergency runbook (kubectl only, since the argocd CLI/UI go through this gateway: remove auto-sync on `kgateway-apps` first, then `kgateway-resources`, delete the policy, revert + push, restore with `kubectl apply -f argoCD-apps/kgateway-apps.yaml` only once the revert is on origin/main) is in the policy's header comment. The kgateway controller pod has its own policy: **Controller NetworkPolicy (#176)**, next bullet
  - **Controller NetworkPolicy (#176)**: `kgateway-system/kgateway-controller-ingress` (`kgateway-gitops/resources/networkpolicy-controller.yaml`, app `kgateway-resources`, Ingress only; egress unrestricted) selects the controller pod (`kgateway: kgateway` + `app.kubernetes.io/component: controller`). TCP 9977 (xDS) only from pods labelled `kgateway: kube-gateway` in `kgateway-system` (the Gateway proxies; same namespace only until #144); TCP 9093 (`/readyz`) open to every source; TCP 9092 (metrics, not scraped) has no rule, so nobody reaches it; the admin port 9095 binds localhost only. Why: the controller sends TLS key material to the proxy over plaintext xDS; under #144 any pod can obtain it anyway, so this policy is defence in depth until #144. **Accepted exceptions:** the host network of the controller pod's node can still reach 9977/9092 (kubelet probes rely on it); the exception moves with the pod (no nodeSelector); any pod created in `kgateway-system` with the proxy label is admitted — only meaningful once #144 enforces RBAC. **Latent failure:** Calico conntrack keeps the proxy's existing xDS stream through a new or changed policy, so a wrong policy fails only at the next reconnect, possibly days later and quietly (the proxy keeps serving its last config). So any change to this policy must be proven with a forced reconnect right after the sync: `kubectl rollout restart deploy/kgateway -n kgateway-system` (quiet time; proxies keep serving), then `just test-suite kgateway`; `KgatewayXdsDisconnected` catches a later disconnect. **A new or renumbered xDS port** (kgateway upgrade) must be updated in the policy in the same change; the controller targetports test fails closed on any port change. Rollback: git revert + push (serving does not depend on this policy, so ArgoCD stays reachable); the kubectl-only emergency runbook is in the policy's header comment — its final `kubectl apply -f argoCD-apps/kgateway-apps.yaml` runs only once the revert is on origin/main (else selfHeal re-creates the policy from HEAD)
  - `just test-suite kgateway` also checks: a Grafana Live handshake returns 101; an upgraded Loki tail survives 20 s on a route that keeps the 15 s default; vLLM and Kafka UI do not return 101 without auth; the Prometheus `deny-write`/`api-post` rules and DirectResponse, POST `/-/healthy` → 403, POST `/api/v1/query` → 200, and the Prometheus args precondition; the proxy PodMonitor exists, its target is up for every proxy pod, `envoy_http_downstream_cx_upgrades_total` is scraped, and the 3 kgateway alert rules are loaded and evaluate (#173, #176); the Service targetPorts are exactly 80/443, every proxy pod is Ready, the 9091 routes still accept GET only, the proxy NetworkPolicy exists, 9091 is unreachable from the test host (after a positive control on :80; skipped with a WARN if the proxy runs on the test host's node), and Prometheus still scrapes every proxy pod under the policy (#174); the controller Service and container ports are exactly 9092/9093/9977, the controller NetworkPolicy exists and its live selector picks the controller and no proxy pod, 9977 and 9092 are dropped (timeout, not refused) from the test host after a positive control on :9093 (skipped with a WARN if the controller runs on the test host's node), every proxy reports a fresh `connected_state == 1` sample and an active `xds_cluster` connection (WARN if an LDS/CDS update was ever rejected), and a WARN if a proxy's xDS stream predates the policy (#176)
  - 17 services total: 15 migrated off Caddy (pgAdmin, Prometheus, AlertManager, Grafana, Loki, Harbor registry, Argo Workflows, Argo Events, ArgoCD, FreshRSS, Wallabag, Hasura, Kafka UI, Ceph RGW/S3, Apicurio) plus 2 net-new that never had a Caddy entry: vLLM and Jellyfin (#116) — each has an `HTTPRoute` in `kgateway-gitops/resources/httproutes/`. **Intentionally out of scope, not pending**: mullet's own static-file sites (no K8s backend, never used a MetalLB IP, no benefit to migrating) and PostgreSQL/raw-TCP Kafka (different protocol entirely — `HTTPRoute` doesn't apply; would need Gateway API's experimental `TCPRoute`, a separate decision).
  - **cert-manager** (`cert-manager` namespace) issues real Let's Encrypt certs per hostname via **DNS-01 through Cloudflare** (not HTTP-01 — `*.verticon.com` resolves to private LAN IPs, so Let's Encrypt can never reach the cluster directly for an HTTP-01 challenge); `ClusterIssuer letsencrypt-http01` uses a Cloudflare API token scoped to `Zone:DNS:Edit` on `verticon.com` (separate from Caddy's own token, bootstrapped via `teller/.teller-cert-manager.yml`, see issue #109)
  - **Cert expiry / Ready alerting (#159)**: the chart's ServiceMonitor `cert-manager/cert-manager` (`honorLabels: true`, so `namespace` is the Certificate's) feeds PrometheusRule `monitoring/cert-manager-alerts` (`monitoring/rules/cert-manager-alerts.yaml`, `cluster-rules` app): `CertificateExpiringSoon` (warning, < 14 d), `CertificateExpiryCritical` (critical, < 3 d), `CertificateExpired` (critical), `CertificateRenewalOverdue` (warning, > 2 d past renewal time — catches a failed renewal while Ready stays True), `CertificateNotReady` (critical, Ready not True for 1h), `CertManagerCertificateMetricsAbsent` (warning, 30 min). `just test-suite cert-manager` checks the ServiceMonitor, the metrics for every `kgateway-system` Certificate, the 6 loaded rules and that their expressions evaluate (queries only, no alert fired). **Limitation:** Alertmanager's receiver is `null`; alerts reach you only through the desktop poller `ops alertmanager notify` — an off-workstation channel and a Watchdog dead-man's switch are #165
  - Caddy on mullet is no longer used for any of these hostnames — see "Adding a New DNS Name" in README.md for the current (kgateway) procedure
  - `kubectl get gateway,httproute -A` / `kubectl get certificate -n kgateway-system` — check resource status
- **vLLM**: OpenAI-compatible LLM inference (`Qwen/Qwen2.5-7B-Instruct-AWQ`) on whale's GPU; `vllm` namespace; production-stack chart `vllm-stack` pinned to `0.1.14` (`argoCD-apps/vllm-app.yaml`, values `vllm-gitops/helm/vllm-values.yaml`)
  - **Addresses (#169)**: external https://vllm.verticon.com (kgateway, TLS, API key) is the only entry from outside the cluster; in-cluster callers (freshrss-streams) use `http://vllm-router-service.vllm.svc.cluster.local` (port 80). The router Service is ClusterIP: the plain-HTTP MetalLB LB `192.168.0.218` and NodePorts 31390/30189 are gone, and `.218` is free in the MetalLB pool (as #152 did for Argo Workflows). In-cluster traffic, streams → router included, is still unencrypted pod-network traffic (Calico VXLAN, no WireGuard), like every in-cluster service — accepted per #167 D1
  - **API key (#167)**: chat completions and every other `/v1/*` route the router forwards to the engine need `Authorization: Bearer <key>`; no key or a wrong key gets **401**. `/health` stays open, and so does `/v1/models`: the router answers it itself, without a key, both through the gateway and in-cluster. The engine enforces the key; the router passes the client's header through and uses the key for its own `/v1/models` discovery calls to the engine. Key: GSM `vllm-api-key` (made in the user's vault, so its length varies — check only non-empty and no CR/LF) → K8s Secret `vllm-api-key` (key `token`) in namespaces `vllm` (engine and router, env `VLLM_API_KEY`) and `freshrss` (`freshrss/streams`, #168) via `teller/.teller-vllm.yml` (runbook in its comment); the `vllm` Secret **must exist before** a values change that wires it in is pushed (if missing, the new engine and router pods sit in CreateContainerConfigError and the API is down for every caller until it exists). Callers read `~/.config/verticon/vllm-api-key` (mode 600) and pass the header to curl on stdin (`-H @-`), only to `https://vllm.verticon.com`. Rotate: new GSM version → re-run teller (both namespaces + workstation file) → the key is an env var read at start, so `kubectl rollout restart deploy -n vllm` (router and engine; the engine is Recreate on one GPU, ~8–10 min of API downtime) and `kubectl rollout restart deploy/streams -n freshrss` (single key, no overlap: 401 until callers have the new key)
  - **NetworkPolicy `vllm-engine-allow-router-only`** (`vllm-gitops/manifests/`, D2): only router pods reach the engine on TCP 8000, which closes the keyless GPU paths (`/invocations`, `/inference/v1/generate`). **Accepted exception:** Calico always allows a host to reach its own local pods, so whale's host network can still reach the engine directly. Kubelet probes are unaffected
  - **GPU driver upgrades need a reboot (#171)**: unattended-upgrades upgrades whale's host NVIDIA driver via DKMS without creating `/var/run/reboot-required`; until whale reboots, every new GPU container fails with `nvml error: driver/library version mismatch` (vLLM went down this way on 2026-12-06). kured's reboot sentinel (`kured-gitops/helm/kured-values.yaml`) now also fires when the loaded module (`/sys/module/nvidia/version`) differs from the on-disk one (`modinfo -F version nvidia`), so whale reboots in the next 02:00–06:00 window (~8–10 min vLLM downtime, roughly quarterly). Fail-safe: no module or a failing `modinfo` means no reboot. Alert `KuredRebootLoop` (3+ boots in 3 days) catches a reboot loop; `just test-suite kured` checks the sentinel and rules. See `kured-gitops/README.md`, `docs/kured.html`
  - **Unmanaged Application:** `vllm` is not in any app-of-apps; after a push that changes `argoCD-apps/vllm-app.yaml`, a human must run `kubectl apply -f argoCD-apps/vllm-app.yaml` (values changes go live on push alone)
  - `just vllm-status` / `just test-suite vllm` (reads the key from the Secret without printing it; checks the 401s, the key through the gateway, that the engine is unreachable directly and that the router Service is ClusterIP with no LoadBalancer IP and no NodePort)
- **Storage Classes**:
  - `rook-ceph-block` (3-way replication, default for all workloads)

## Development Commands

### Cluster Management

```bash
# Check cluster status
microk8s status
kubectl get nodes

# Enable core addons
microk8s enable dns
microk8s enable metallb:192.168.0.200-192.168.0.230
```

### ArgoCD Deployment

> **Note**: All Helm deployments are managed by ArgoCD. Never run `helm` directly.

```bash
# Get admin password
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d

# Self-manage ArgoCD
kubectl apply -f argoCD-apps/argocd-self-managed.yaml
```

### Rook/Ceph Storage

```bash
# Check Ceph cluster health
kubectl get cephcluster -n rook-ceph

# Check Ceph status via toolbox
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph status

# View storage classes
kubectl get storageclass rook-ceph-block

# Monitor Ceph OSDs
kubectl get pods -n rook-ceph -l app=rook-ceph-osd
```

### Kafka

```bash
# List topics
kafkactl get topics

# Describe a topic
kafkactl describe topic <topic-name>

# Create a topic (3 partitions, 3-way replication)
kafkactl create topic <topic-name> --partitions 3 --replication-factor 3

# Produce / consume
kafkactl produce <topic-name> --value "hello"
kafkactl consume <topic-name> --from-beginning

# Apicurio Registry v2 — external: https://schema-registry.verticon.com
curl -s https://schema-registry.verticon.com/apis/registry/v2/system/info | jq
curl -s https://schema-registry.verticon.com/apis/ccompat/v6/subjects | jq   # Confluent-compatible
kubectl get pods -n apicurio-registry
```

### Monitoring Stack

> **Note**: Monitoring stack is deployed via ArgoCD. See `argoCD-apps/monitoring-apps.yaml`.

> **Alert rules**: PrometheusRules live in `monitoring/rules/` (ArgoCD app `cluster-rules`). Alertmanager's receiver is `null`; alerts are delivered only by the desktop poller `ops alertmanager notify` (see `docs/notifications.html`; off-box channel #165). Prometheus and Alertmanager are separate ArgoCD apps, joined only by `prometheusSpec.alertingEndpoints` in `monitoring/helm/prometheus-only-values.yaml` (missing until December 2026, so no alert was ever delivered); `just test-suite monitoring` fails if Prometheus has no active Alertmanager or `Watchdog` is not in Alertmanager.

```bash
# Get Grafana admin password (Secret from GSM grafana-admin-password via teller/.teller-grafana.yml, #160) -- copy to the clipboard, never print
kubectl --namespace monitoring get secret grafana-admin-credentials -o jsonpath="{.data.admin-password}" | base64 -d | tr -d '\n' | xclip -selection clipboard
```

> **Humans only.** Agents must never run this, or any variant that prints the password (dropping the `xclip` stage prints it to the terminal) — no secrets in transcripts. The test suite reads the Secret without printing it.

### Development Environment

> **Note**: Claude Code sessions always run inside the devbox shell. All devbox tools (`argocd`, `k9s`, `nu`, `psql`, `python`, `uv`, etc.) are available directly without `devbox run --` prefixes.

```bash
# Monitor cluster with k9s
k9s

# Python environment (uv-managed venv, auto-activated by devbox init_hook)
uv venv          # create .venv on first use
uv pip install   # install packages into .venv
python           # Python from devbox, venv active
```

> **Pinned tools (#178)**: `devbox.lock` is committed, so every clone and worktree gets the same nixpkgs builds even for `@latest` packages. Upgrade tools only with `devbox update` (all) or `devbox update <pkg>`, and commit the `devbox.lock` diff as its own reviewable change; revert it to roll back. A package with no binary-cache build makes devbox compile it from source, which can fail (as kcat 1.7.1 did, #179): pin that package to a cached version in `devbox.json` instead.

> **Python venv**: `VENV_DIR` is set to `.venv` in the repo root. The devbox `init_hook` activates it automatically if it exists. The `.venv/` directory is gitignored.

### Secret scanning (gitleaks, #163)

This repo is public, so secrets must never be committed. gitleaks 8.30.1 is pinned in `devbox.json` (on PATH after re-entering the devbox shell). Details: `scripts/README.md` (`lint.nu`) and `scripts/hooks/README.md`.

```bash
just lint-secrets              # working tree (.gitleaks-tree.toml; git-ignored dirs skipped)
just lint-secrets --staged     # staged changes (what the pre-commit hook runs)
just lint-secrets --history    # every commit
just install-hooks             # opt-in pre-commit stub, once per clone
```

- Output is always redacted: rule, `file:line` and short sha only, never the matched text. Exit codes: 0 clean, 1 findings, 2 error (including a malformed `.gitleaksignore` entry).
- `.gitleaks.toml` = gitleaks' built-in rules + the custom `yaml-literal-password` rule (literal values on YAML keys ending in `password`/`passwd`, the #160 leak class) + narrow false-positive allowlists, each with its reason.
- The pre-commit hook runs `ops lint secrets --staged` and fails closed: the stub blocks the commit if `scripts/hooks/pre-commit` is missing on the branch or lacks the exact line `exec nu ./ops lint secrets --staged` (re-run `just install-hooks` to upgrade an older stub). `git commit --no-verify` skips it for one commit; rebase, cherry-pick, `git am` and clean merges do not run it. `just lint-secrets --history` is the backstop.
- **Handling a finding:** if it is a real secret, rotate/revoke it first. Only then add its fingerprint to `.gitleaksignore` (`<full 40-hex commit sha>:<file>:<rule>:<line>`, with a comment line saying what it was and where it was rotated). Never allowlist or ignore a secret that is still live. A false positive goes in `.gitleaks.toml` as a narrow allowlist with its reason, not in `.gitleaksignore`. History is not rewritten.
- **Limits:** gitleaks' built-in config always skips `node_modules/`, lock files and binaries. `yaml-literal-password` does not cover flow mappings (`{password: x}`), block scalars (`password: |`), the two-line env `- name: X_PASSWORD` / `value: ...` form, a whole-value template/reference with a literal inside (`{{ a }}x{{ b }}`, `${VAR:-x}`) or a letters-only `<abc>`, or non-YAML files. The working-tree scan (`gitleaks dir`) splits very long single-line files into chunks, which can give a spurious `:1` finding or, in principle, miss a match across a chunk boundary; `--staged` and `--history` are not affected.
- **`gitleaks:allow`:** gitleaks skips every finding on a line containing `gitleaks:allow`, in every mode. `--staged` (the hook) warns with `file:line` when staged changes add one but does not block; grep diffs for `gitleaks:allow` in review.

## Important Configuration Details

### MicroK8s Specifics

- **Kubelet Directory**: `/var/snap/microk8s/common/var/lib/kubelet/` (configured in Helm values)
- **Ceph Toolbox**: Use `kubectl exec -n rook-ceph deploy/rook-ceph-tools` to run Ceph commands

### Node Prerequisites

Each Ubuntu node requires:

```bash
# HugePages configuration
sudo sysctl vm.nr_hugepages=1024
echo 'vm.nr_hugepages=1024' | sudo tee -a /etc/sysctl.conf

# NVMe modules
sudo modprobe nvme_tcp
echo 'nvme-tcp' | sudo tee -a /etc/modules-load.d/microk8s.conf
```

### Service Access

**Fronted by kgateway** (shared MetalLB IP `192.168.0.224`, SNI-routed, real Let's Encrypt certs via DNS-01 — see kgateway entry above). Every HTTP(S) cluster service uses this path — Caddy on mullet no longer fronts any cluster service (see mullet's own static sites below, which are a separate, intentionally-out-of-scope case):
- **ArgoCD**: https://argocd.verticon.com
- **Argo Workflows**: https://workflows.verticon.com — CI pipeline UI; login needs a bearer token from `ops argo token` (#152)
- **Argo Events Webhook**: https://events.verticon.com/push — CI trigger endpoint
- **Grafana**: https://grafana.verticon.com
- **Prometheus**: https://prometheus.verticon.com
- **AlertManager**: https://alertmanager.verticon.com
- **Loki**: https://loki.verticon.com
- **Harbor registry**: https://registry.verticon.com
- **pgAdmin**: https://pgadmin.verticon.com
- **FreshRSS**: https://freshrss.verticon.com
- **Wallabag**: https://wallabag.verticon.com
- **Hasura**: https://hasura.verticon.com
- **Kafka UI**: https://kafka.verticon.com
- **Ceph RGW (S3)**: https://s3.verticon.com — path-style access. Use rclone: `cd ~/dotfiles && devbox run -- just rclone lsd ceph:` (remotes `ceph`, `ceph-argo`, `ceph-harbor`; keys from GSM). Buckets, quotas and examples: `docs/object-storage-design.html`. Bucket policies, versioning and lifecycle rules: `aws` (`awscli2` in this repo's devbox), see `rook-ceph/object-storage/README.md`. rclone replaced `mc` (#196)
- **Apicurio Registry**: https://schema-registry.verticon.com (UI at /ui, REST at /apis/registry/v2, ccompat at /apis/ccompat/v6)
- **vLLM (OpenAI API)**: https://vllm.verticon.com — net-new addition (vLLM never had a Caddy entry or hostname before; not a migration cutover). chat completions (`/v1/*` except `/v1/models`, which the router answers without a key) need `Authorization: Bearer <key>` (#167); in-cluster callers use `http://vllm-router-service.vllm.svc.cluster.local` (ClusterIP, #169); the key is in `~/.config/verticon/vllm-api-key` — pass it without printing: `printf 'Authorization: Bearer %s\n' "$(cat ~/.config/verticon/vllm-api-key)" | curl -H @- https://vllm.verticon.com/v1/models`
- **Jellyfin**: https://jellyfin.verticon.com — media server, net-new addition (#116; never had a Caddy entry)

**Caddy on mullet (mullet's own static sites — not a cluster service)**: Caddy still runs on mullet, but only for `mullet.verticon.com`/`mullet.verticon.lab`, which are plain static files served from mullet's local disk. This is intentionally out of scope, not pending: these never used a MetalLB IP (so they were never part of the IP-exhaustion problem #108 solved), and there's no Kubernetes Service for them to route to — migrating would mean standing up a new in-cluster static-file service for no operational benefit.

**Not fronted by either** (raw TCP, not HTTP): PostgreSQL (`postgresql.verticon.com`, `192.168.0.211`) and Kafka's external broker listener (`192.168.0.213:9094`) — Gateway API's experimental `TCPRoute` channel could handle these but that's a separate, not-yet-made decision.

- **iDRAC Syslog**: each iDRAC sends UDP syslog to its own node's LAN IP:514 → rsyslog receives and writes to `/var/log/syslog` → Promtail ships to Loki. Queryable via `{job="syslog", node="puffer"} \|= "iDRAC"`. rsyslog config: `/etc/rsyslog.d/10-idrac.conf` on each Dell R320 node.

## File Structure

```
ops-microk8s/
├── README.md                     # Detailed setup documentation
├── CLAUDE.md                     # Claude Code instructions and guidance
├── devbox.json                   # Development environment (argocd, k9s, python, uv, gitleaks)
├── justfile                      # Task runner — `just --list`
├── ops                           # Nushell wrapper: sources scripts/*.nu → `ops <group> <cmd>`
├── .gitleaks.toml                # gitleaks rules + false-positive allowlists (`ops lint secrets`, #163)
├── .gitleaks-tree.toml           # Working-tree-only scan config: extends .gitleaks.toml, skips git-ignored dirs
├── .gitleaksignore               # Fingerprints of rotated/revoked secrets left in history (full commit sha each)
├── scripts/                      # See scripts/README.md for full details
│   ├── README.md                 # Scripts index and usage guide
│   ├── alertmanager.nu           # `ops alertmanager` — desktop alert notifications
│   ├── argo.nu                   # `ops argo` — Argo Workflows UI login token
│   ├── argocd.nu                 # `ops argocd` — ArgoCD login, repos, apps
│   ├── backup.nu                 # `ops backup` — restic timer + snapshot status
│   ├── ci.nu                     # `ops ci` — CI e2e check, Argo Events status
│   ├── cluster.nu                # `ops cluster` — node status/uptime, unhealthy pods
│   ├── freshrss.nu               # `ops freshrss` — FreshRSS DB access + link publishing
│   ├── github.nu                 # `ops github` — view an issue in this repo; `issues-all`: cross-repo GitHub issue list
│   ├── kafka.nu                  # `ops kafka` — Apicurio schema queries
│   ├── lint.nu                   # `ops lint` — YAML duplicate keys, gitleaks secret scan, argocd credential handling
│   ├── loki.nu                   # `ops loki` — syslog/journal/iDRAC queries
│   ├── media.nu                  # `ops media` — rclone mirror of ~/Music, ~/Pictures to Ceph (#196)
│   ├── decode_atom_entries.py    # Avro decoder used by `ops freshrss update-review`
│   ├── hooks/                    # Git hooks: pre-commit (gitleaks, opt-in via `just install-hooks`) + README
│   ├── systemd/                  # Systemd units for sync jobs + alertmanager-notify
│   └── restic/                   # Restic backup scripts and systemd units
├── teller/                       # Teller configs: Google Secret Manager → K8s secrets
│   ├── .teller-apicurio.yml      # Apicurio DB role + operator DB credentials
│   ├── .teller-argocd.yml        # ArgoCD repo credentials: one read-only GitHub PAT for this repo and freshrss (#204, #205)
│   ├── .teller-argo-events.yml   # git-push webhook bearer token (issue #141)
│   ├── .teller-argo-workflows.yml # Harbor robot account for Argo Workflows push/pull
│   ├── .teller-cert-manager.yml  # Cloudflare DNS-01 API token (issue #109)
│   ├── .teller-freshrss.yml      # FreshRSS DB, role, admin and API secrets
│   ├── .teller-freshrss-producer.yml # freshrss-producer DB secret (reuses freshrss role)
│   ├── .teller-github.yml        # GitHub PAT
│   ├── .teller-grafana.yml       # Grafana admin password (issue #160)
│   ├── .teller-harbor.yml        # Harbor DB role, admin password, secret key
│   ├── .teller-hasura.yml        # Hasura DB role + admin secret
│   ├── .teller-kafka-connect.yml # Kafka Connect: freshrss DB role + Ceph RGW S3 creds
│   ├── .teller-pgadmin.yml       # pgAdmin login password
│   ├── .teller-postgresql.yml    # PostgreSQL backup S3 credentials (Ceph RGW)
│   ├── .teller-vllm.yml          # vLLM API key (#167)
│   └── .teller-wallabag.yml      # Wallabag DB password + secret key
├── argoCD-apps/                  # ArgoCD application definitions
│   ├── argocd-self-managed.yaml
│   ├── monitoring-apps.yaml     # App of Apps for monitoring stack
│   ├── monitoring/              # Child applications for monitoring
│   │   ├── prometheus-app.yaml
│   │   ├── grafana-app.yaml
│   │   └── alertmanager-app.yaml
│   ├── rook-ceph-apps/          # App of Apps for Rook/Ceph
│   │   ├── rook-ceph-root.yaml
│   │   ├── rook-operator-app.yaml
│   │   ├── ceph-cluster-app.yaml
│   │   ├── ceph-storageclasses-app.yaml
│   │   └── ceph-monitoring-app.yaml
│   └── postgresql/              # PostgreSQL ArgoCD apps
│       ├── postgresql-operator.yaml
│       ├── postgresql-cluster.yaml
│       ├── postgresql-monitoring.yaml
│       └── postgresql-networking.yaml
├── monitoring/                   # Split monitoring stack configurations
│   └── helm/
│       ├── prometheus-only-values.yaml    # Prometheus + operator + exporters
│       ├── grafana-only-values.yaml       # Grafana standalone config
│       └── alertmanager-only-values.yaml  # AlertManager standalone config
├── rook-ceph/                   # Rook/Ceph storage configurations
│   ├── cluster/                 # Ceph cluster and toolbox
│   ├── helm/                    # Rook operator Helm values
│   ├── monitoring/              # Ceph monitoring (Grafana, Prometheus, ServiceMonitor)
│   └── storageclasses/          # Storage class and block pool definitions
└── postgresql-gitops/           # PostgreSQL configurations
    ├── cluster/                 # PostgreSQL cluster definitions
    ├── monitoring/              # PostgreSQL monitoring
    └── networking/              # PostgreSQL services
```

## Troubleshooting

### Common Issues

1. **Ceph health warnings**: Check OSD status and replication
2. **Volume mount failures**: Verify Ceph cluster health
3. **Storage provisioning issues**: Ensure storage class and block pool exist
4. **Network connectivity**: Verify MetalLB IP range doesn't conflict with PiHole

### KRaft Election Storm Recovery

Symptoms: all 3 broker pods crash-loop with `Shutting down because we were unable to register with the controller quorum`, `kafka-metadata-quorum.sh describe --status` hangs or times out, election epoch in the tens of thousands.

Root cause: diverged `lastOffsetEpoch` across brokers causes a three-way vote-split livelock — no broker can win a majority. Pod restarts do not fix this; the metadata log divergence persists on the PVCs.

**Recovery procedure** (all topic data is lost — disposable by design):

```bash
# 1. Pause Strimzi reconciliation (prevents it from fighting PVC deletion)
kubectl annotate kafka kafka -n kafka-system strimzi.io/pause-reconciliation=true --overwrite
kubectl annotate strimzipodset kafka-kafka -n kafka-system strimzi.io/pause-reconciliation=true --overwrite

# 2. Delete broker pods so PVC protection finalizers are released
kubectl delete pod kafka-kafka-0 kafka-kafka-1 kafka-kafka-2 -n kafka-system

# 3. Delete the PVCs
kubectl delete pvc data-0-kafka-kafka-0 data-0-kafka-kafka-1 data-0-kafka-kafka-2 -n kafka-system

# 4. Wait for PVs to become Released, then delete them (reclaimPolicy:Retain deadlock)
kubectl get pv | grep kafka   # confirm Released
kubectl delete pv <pvc-46f...> <pvc-5d7...> <pvc-d2c...>

# 5. Resume Strimzi reconciliation — it provisions fresh PVCs and formats KRaft storage
kubectl annotate kafka kafka -n kafka-system strimzi.io/pause-reconciliation-
kubectl annotate strimzipodset kafka-kafka -n kafka-system strimzi.io/pause-reconciliation-

# 6. Verify clean quorum (LeaderEpoch should be low, MaxFollowerLag=0)
kubectl exec -n kafka-system kafka-kafka-0 -- \
  /opt/kafka/bin/kafka-metadata-quorum.sh --bootstrap-server localhost:9092 describe --status

# 7. REQUIRED: restart Kafka Connect worker pods — they stay running through the
#    broker wipe and are left holding stale group-coordinator state (cached
#    assignment offset) against the now-rebuilt kafka-connect-cluster-configs
#    topic. Left unrestarted, workers get stuck in an infinite rebalance loop:
#    "Current config state offset N does not match group assignment M. Forcing
#    rebalance." (repeating indefinitely, connectors never go Ready). Confirmed
#    2026-07-18 — just test-suite kafka-connect fails until this step runs.
kubectl delete pod kafka-connect-connect-0 kafka-connect-connect-1 -n kafka-system
```

After recovery: KafkaTopic CRs are reconciled by Strimzi (topics recreated). KafkaConnector CRs are reconciled (connectors restart from scratch). Connect internal topic `cleanup.policy=compact` is preserved automatically by Strimzi. Step 7 above is required for the connectors to actually come back healthy — verify with `just test-suite kafka-connect`.

### ArgoCD app OutOfSync but Healthy with an empty or near-empty diff

- **Cause (#83):** the chart render holds a value the API server never stores (a `null`, or an empty map `{}`). Under ServerSideApply the structured-merge diff never converges, so the app stays OutOfSync and self-heal re-applies the object every 5-15 min. Neither tracking-id annotations nor CRD size is the cause.
- **Diagnose:** `argocd app diff` may show nothing for a null value. Compare the desired object from `argocd app manifests <app>` with `kubectl get <kind> <name> -o json`, normalizing both with jq, and look for keys present only in the render. Trust `.status.resources[].status` in `argocd app get <app> -o json`. The duplicate "ghost" row in `argocd app get` is the last syncResult printed next to `status.resources`, not a second object.
- **Fix:** set the value explicitly in the chart values (to what the API server stores), or add a narrow `ignoreDifferences` `jqPathExpressions` entry for that one path. Never use `jq .` (it caused a ComparisonError).
- **Current workarounds (#83):**
  - gpu-operator chart v24.9.2: `migManager.config.name: default-mig-parted-config` pinned in `gpu-operator-gitops/helm/gpu-operator-values.yaml` (the chart renders null). Remove on chart v26+.
  - Strimzi chart 1.2.0: `ignoreDifferences` on CRD `kafkas.kafka.strimzi.io` (empty `clusterSecurity.properties: {}`) in `argoCD-apps/kafka/kafka-operator-app.yaml`. Remove on Strimzi chart 1.3.0+.

### Useful Commands

```bash
# Check Ceph status
kubectl get cephcluster -n rook-ceph
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph status

# Monitor storage
kubectl get pv,pvc --all-namespaces
kubectl get storageclass

# Check monitoring stack
kubectl get pods -n monitoring
kubectl get servicemonitors,prometheusrules --all-namespaces
```

## Memory Integration Protocol

- On startup, perform user identification from global memory (see steps above).
- Next, load and review all global memory for persistent context, and then project memory for repository-local instructions and facts.
- Use the **Memories** section (see below) for all instructions, settings, and workflow items unique to this project.
- Use global persistent memory (via the `memory` MCP server) for cross-project or organization-wide information, such as recurring procedures or general preferences.
- If there is any doubt about the scope of a memory, clarify with the user before storing or retrieving it.  
  _Example: "Should this be global or project specific?"_
- Always reference both memories when answering or planning.

_When updating or storing new items, clearly state whether you’re updating project memory (Memories section) or global persistent memory (via MCP)._

---

## Memories

_Project-specific instructions and facts—use only within this repository:_

- Always use context7 MCP server to find latest documentation info.
- Set the timeout for executing Bash commands to 10 minutes.
- When asked to show or get files, open them in VS Code using `code` command.
- When asked to get or fetch a command use `xclip` to copy the command to memory.
- **Claude Code sessions always run inside the devbox shell.** All tools (`argocd`, `psql`, `nu`, `k9s`, etc.) are available directly — never use `devbox run --` prefixes.
- To login to ArgoCD server use the command: `ops argocd login`
- Always login to ArgoCD server at the start of all sessions.
- All argocd commands use the `ops argocd` wrapper: e.g. `ops argocd list-app`
- **For checking cluster state, prefer `just` recipes and chainsaw tests over raw kubectl:**
  - `just test` — run all e2e health checks (nodes, ceph, gpu, postgresql, argocd, kafka, apicurio, etc.)
  - `just test-suite <suite>` — run a single suite (one per directory under `tests/`): `apicurio`, `argo-events`, `argo-workflows`, `argocd`, `cert-manager`, `cluster`, `freshrss`, `gpu`, `harbor`, `jellyfin`, `kafka`, `kafka-connect`, `kgateway`, `kured`, `loki`, `monitoring`, `postgresql`, `storage`, `vllm` (`tests/e2e-build/` is not a suite: it holds the Dockerfile and manifest that `just test-build-e2e` builds and deploys)
  - `just node-status` — node uptime + reboot-required
  - `just ceph-status` — Ceph cluster health
  - `just pg-status` — CloudNativePG cluster status
  - `just gpu-status` — GPU allocatable resources on whale
  - `just pods-unhealthy` — all non-running pods cluster-wide
  - `just lint-yaml` — fail on duplicate keys in repo YAML files (no cluster access, #162)
  - `just argocd-sync-check` — fail if any ArgoCD app has stopped syncing (sync `Unknown` or a `ComparisonError`; such an app stays Healthy); OutOfSync only warns, `--strict` fails on it too (#205)
  - `just argocd-add-repo <url>` — add/update an ArgoCD repo credential from GSM (`teller/.teller-argocd.yml`); token never printed or in argv; refuses (exit 2) if the argocd login for `argocd.verticon.com` is missing or skips TLS verification (#205). Changes the live ArgoCD: the user runs it
  - `just lint-argocd` — fail if `scripts/*.nu` turns off argocd TLS verification or passes a password, secret, token or authorization header in argv (#205)
  - `just lint-secrets` — gitleaks secret scan of the working tree, values redacted (`--history` for all commits, `--staged` for staged changes)
  - `just install-hooks` — opt-in, once per clone: install the pre-commit secret scan
  - Use raw `kubectl` only for queries not covered by the above.
- For troubleshooting, use kubectl krew tools listed in `kubectl_krew_commands.md`. Run `kubectl plugin list` at startup to confirm available plugins.
- When connecting to verticon.com servers use https not http.
- To get ArgoCD password:  
  `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d`
- ArgoCD username is `admin`
- For postgresql cli use: `psql`
- The `kubectl cnpg` plugin is available for CloudNativePG management. Example: `kubectl cnpg status production-postgresql -n postgresql-system`
- For available scripts and usage, read `scripts/README.md` at session start.
- To connect to the FreshRSS database use: `ops freshrss psql`
- Cluster teller configs are in `teller/` directory (not in ~/dotfiles). Use `teller/` prefix for all cluster K8s secret operations. Run from ops-microk8s directory. One config per service (`teller/.teller-<service>.yml`); see the File Structure section for the full list.
- NEVER run `helm repo add` or `helm repo update` locally. Helm charts are managed entirely by ArgoCD using `repoURL` and `chart` fields in ArgoCD Application manifests. There is no need to add repos to the local Helm installation.

---

## Global Persistent Memory (via Memory MCP)

_Cross-project, persistent knowledge and identification for usage in all Claude projects:_

- User identification: The default_user is "jconlon".
- For all global procedures, organizational policies, or personal preferences needed across repositories, store and recall them in global memory via the memory MCP persistent store.
- To add or update a global memory, say or type:  
  `Add to global memory: <your fact, rule, or process>`
- When retrieving information, always check both project memory (Memories) and global memory for relevant context.
- If you are uncertain about memory scope, clarify:  
  “Is this for this project only or for global memory?”
- Examples of global memory items:
  - "Always rotate credentials every 90 days."
  - "After each release, update CHANGELOG and deployment checklist."
  - "Default user is jconlon; treat jconlon as owner in all sessions."

## Agent skills

### Issue tracker

Issues live in GitHub (jconlon/ops-microk8s), via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context — `CONTEXT.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
