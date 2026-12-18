# ops-microk8s

Infrastructure configuration for a MicroK8s cluster with 8 nodes: mullet, trout, tuna, whale, gold, squid, puffer, and carp. The cluster uses Rook/Ceph for distributed replicated storage. Monitoring is provided by Prometheus/Grafana.

## Work Scope

This repository covers **cluster infrastructure creation and management** — the platform layer that all projects run on.

**In scope:**
- Cluster provisioning, node management, and MicroK8s configuration
- Core platform services: ArgoCD, Rook/Ceph, MetalLB, Prometheus/Grafana, Loki, cert-manager
- Shared infrastructure: PostgreSQL operator, Kafka/Strimzi, Harbor registry, Argo Workflows/Events
- Cluster-wide secrets, RBAC, and networking
- Infrastructure issues raised by projects (e.g., a project needs a new secret, storage class, or service)

**Out of scope:**
- Individual machine OS configuration and tooling → [`dotfiles`](https://gitlab.com/jconlon1/dotfiles) repo
- Project-specific development and application logic → tracked in each project's own repo and tagged with the `project` label in their issues

Projects may open issues here when they need cluster-level support (secrets, storage, ingress, service accounts, etc.).

## Cluster Overview

Snapshot taken 2026-11-04. For live state, run `just node-status`, `just test-suite cluster`, or the commands below.

```bash
➜ kubectl get nodes -o wide   # (columns trimmed)
NAME     STATUS   AGE    VERSION    INTERNAL-IP     OS-IMAGE             KERNEL-VERSION
carp     Ready    338d   v1.32.13   192.168.0.137   Ubuntu 24.04.4 LTS   6.8.0-147-generic
gold     Ready    344d   v1.32.13   192.168.0.129   Ubuntu 24.04.5 LTS   6.8.0-147-generic
mullet   Ready    509d   v1.32.13   192.168.0.101   Ubuntu 24.04.5 LTS   6.8.0-147-generic
puffer   Ready    339d   v1.32.13   192.168.0.135   Ubuntu 24.04.4 LTS   6.8.0-147-generic
squid    Ready    343d   v1.32.13   192.168.0.133   Ubuntu 24.04.4 LTS   6.8.0-147-generic
trout    Ready    501d   v1.32.13   192.168.0.102   Ubuntu 24.04.5 LTS   6.8.0-147-generic
tuna     Ready    483d   v1.32.13   192.168.0.103   Ubuntu 24.04.5 LTS   6.8.0-147-generic
whale    Ready    501d   v1.32.13   192.168.0.107   Ubuntu 22.04.5 LTS   6.8.0-138-generic

➜ microk8s status   # (disabled addons omitted)
microk8s is running
high-availability: yes
  datastore master nodes: 192.168.0.101:19001 192.168.0.107:19001 192.168.0.102:19001
  datastore standby nodes: none
addons:
  enabled:
    cert-manager         # (core) Cloud native certificate management
    dns                  # (core) CoreDNS
    gpu                  # (core) Alias to nvidia add-on
    ha-cluster           # (core) Configure high availability on the current node
    helm                 # (core) Helm - the package manager for Kubernetes
    helm3                # (core) Helm 3 - the package manager for Kubernetes
    metallb              # (core) Loadbalancer for your Kubernetes cluster
    metrics-server       # (core) K8s Metrics Server for API access to service metrics
    nvidia               # (core) NVIDIA hardware (GPU and network) support
    rook-ceph            # (core) Distributed Ceph storage using Rook

➜ kubectl get nodes -l node.kubernetes.io/microk8s-controlplane=microk8s-controlplane
NAME     STATUS   ROLES    AGE    VERSION
mullet   Ready    <none>   509d   v1.32.13
trout    Ready    <none>   501d   v1.32.13
whale    Ready    <none>   501d   v1.32.13
```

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
- **Monitoring**: Prometheus stack with Grafana dashboards
- **PostgreSQL**: CloudNativePG operator managing PostgreSQL clusters
- **vLLM**: Self-hosted LLM inference on whale's RTX 2000 Ada GPU — OpenAI-compatible API at `https://vllm.verticon.com` (API key required, #167)
- **Harbor**: CNCF graduated container registry at `https://registry.verticon.com` — Ceph S3-backed image storage, Trivy vulnerability scanning, RBAC
- **Storage Classes**:
  - `rook-ceph-block` (3-way replication, default for all workloads)
    sudo vi /etc/caddy/Caddyfile

### Service Access

Fronted by kgateway (shared MetalLB IP `192.168.0.224`, real Let's Encrypt certs via DNS-01 — see "Adding a New DNS Name for a Service" below). This is now the path for all in-scope HTTP(S) cluster services — see the full hostname table below.

- **Grafana**: https://grafana.verticon.com
- **Prometheus**: https://prometheus.verticon.com
- **AlertManager**: https://alertmanager.verticon.com
- **Loki**: https://loki.verticon.com — log aggregation

## Setup Instructions

### 1. Initial Cluster Setup

Building the kubernetes cluster consists of the following steps:

1. Install node hardware/machines/os
2. Install MicroK8s on each node
3. Create the cluster by joining nodes to a master node
4. Add initial set of services to the cluster with MicroK8s addons

### 2. Node Prerequisites

No special prerequisites required for Rook/Ceph storage nodes. The Dell R320 nodes use their internal 4TB drives for Ceph OSDs.

### 3. Core Addons

```bash
# Enable core addons
microk8s enable dns

# Pihole is reserving range 192.168.0.100-192.168.0.150
# Use 192.168.0.200-192.168.0.230 for load balancer
microk8s enable metallb:192.168.0.200-192.168.0.230
```

## ArgoCD GitOps Setup

### Initial Installation

```bash
# Install ArgoCD using Helm
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm install argocd argo/argo-cd -n argocd --create-namespace

# Get admin password
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d

# Self-manage ArgoCD via GitOps
kubectl apply -f argoCD-apps/argocd-self-managed.yaml
```

### Development Tools

> **Claude Code skill — trycycle**: The `trycycle` global skill has been moved from
> `~/.claude/skills/` to `~/special-tools/.claude/skills/`. It is only available when
> launching Claude Code with: `claude --add-dir ~/special-tools`

```bash
# Use devbox for development tools
devbox shell  # Provides argocd, k9s, python, uv, and all cluster tools

# Login to ArgoCD server
devbox run -- argocd-login

# Monitor cluster with k9s
k9s

# Python environment (uv-managed, venv auto-activated)
uv venv          # create .venv on first use (gitignored)
uv pip install <package>
python script.py

# Repo lint (no cluster access)
just lint-yaml                # duplicate keys in YAML files (#162)
just lint-secrets             # gitleaks secret scan, redacted (--history for all commits)
just install-hooks            # opt-in pre-commit secret scan, once per clone
```

See `scripts/README.md` (`lint.nu`) and `scripts/hooks/README.md` for details, and the "Secret scanning" section of CLAUDE.md for how to handle a finding (rotate first, then ignore by fingerprint).

## Rook/Ceph Storage

Rook/Ceph provides distributed block storage with 3-way replication across the Dell R320 nodes (gold, squid, puffer, carp).

### Storage Resources

```bash
# Check Ceph cluster health
kubectl get cephcluster -n rook-ceph

# Check Ceph OSDs (one per node, 4 total)
kubectl get pods -n rook-ceph -l app=rook-ceph-osd

# Check storage classes
kubectl get storageclass rook-ceph-block

# Monitor Ceph status
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph status
```

### Storage Capacity

- **Total**: 16TB (4 x 4TB drives)
- **Usable**: ~5.3TB (with 3-way replication)
- **Current Usage**: ~31GB (0.20%)

## Monitoring Stack

### Prometheus and Grafana Installation

The monitoring stack is deployed by ArgoCD (`argoCD-apps/monitoring-apps.yaml`) — never run `helm` directly.

The Grafana admin password comes from Google Secret Manager (`grafana-admin-password`) via `teller/.teller-grafana.yml` into Secret `monitoring/grafana-admin-credentials`, which `monitoring/helm/grafana-only-values.yaml` references through `grafana.admin.existingSecret` (#160). Grafana keeps the password in its own DB, so changing the Secret alone does not rotate it — follow the rotation steps in the comments of `teller/.teller-grafana.yml`.

```bash
# Get Grafana admin password -- copy to the clipboard, never print
kubectl --namespace monitoring get secret grafana-admin-credentials -o jsonpath="{.data.admin-password}" | base64 -d | tr -d '\n' | xclip -selection clipboard
```

> **Humans only.** Agents must never run this, or any variant that prints the password (dropping the `xclip` stage prints it to the terminal) — no secrets in transcripts. The test suite reads the Secret without printing it.

## Kafka

Apache Kafka deployed via the Strimzi operator in KRaft mode (no ZooKeeper), managed by ArgoCD. 3 dual-role broker/controller nodes with `rook-ceph-block` persistent storage.

### Addresses

| Listener           | Address                                                     | Use                                       |
| ------------------ | ----------------------------------------------------------- | ----------------------------------------- |
| External (MetalLB) | `192.168.0.213:9094`                                        | kafkactl from workstation                 |
| Internal (cluster) | `kafka-kafka-bootstrap.kafka-system.svc.cluster.local:9092` | in-cluster clients (e.g. Schema Registry) |

> Use the IP directly rather than the DNS name. Kafka clients connect to the bootstrap address first, then reconnect to individual broker IPs (`.206`, `.207`, `.208`) — DNS only covers the bootstrap hop.

### kafkactl setup (one-time)

```bash
mkdir -p ~/.config/kafkactl
cat > ~/.config/kafkactl/config.yml <<'YAML'
contexts:
  default:
    brokers:
      - 192.168.0.213:9094
current-context: default
YAML
```

### Common commands

```bash
# List topics
devbox run -- kafkactl get topics

# Describe a topic
devbox run -- kafkactl describe topic <topic-name>

# Create a topic
devbox run -- kafkactl create topic <topic-name> --partitions 3 --replication-factor 3

# Produce a message
devbox run -- kafkactl produce <topic-name> --value "hello"

# Consume messages
devbox run -- kafkactl consume <topic-name> --from-beginning
```

Or enter `devbox shell` once and drop the `devbox run --` prefix.

---

## Harbor — Container Registry

[Harbor](https://goharbor.io) is the CNCF graduated container registry deployed in the cluster. It extends Docker Distribution with RBAC, vulnerability scanning (Trivy), image signing, audit logging, and a web UI. Image data is stored in Ceph RGW (S3-compatible), metadata in CloudNativePG.

### Addresses

| Access | Address | Use |
|---|---|---|
| Web UI | https://registry.verticon.com | Browser — projects, users, scanning |
| Docker CLI | `registry.verticon.com` | `docker login / push / pull` |
| Internal (cluster) | `harbor.harbor.svc.cluster.local:80` | Plain HTTP, pods only; image pulls use `registry.verticon.com` |

### Web UI

Open https://registry.verticon.com in a browser. Default admin credentials are set via the `harbor-credentials` K8s secret (created at deploy time via teller from Google Secret Manager).

```bash
# Retrieve admin password
kubectl get secret harbor-credentials -n harbor -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d
```

Key UI features:
- **Projects** — create projects to namespace image repositories (default `library` project is public)
- **Repositories** — browse pushed images and tags
- **Vulnerabilities** — Trivy scan results per image
- **Users / Robot accounts** — create robot accounts for CI/CD pipeline access
- **Replication** — mirror to/from external registries

### Pushing and Pulling Images

```bash
# Login
docker login registry.verticon.com

# Tag and push
docker tag myapp:latest registry.verticon.com/library/myapp:latest
docker push registry.verticon.com/library/myapp:latest

# Pull
docker pull registry.verticon.com/library/myapp:latest
```

For CI/CD pipelines, create a robot account in the Harbor UI (Administration → Robot Accounts) with push/pull permissions on the target project, then use the robot credentials:

```bash
docker login registry.verticon.com -u 'robot$ci-user' -p <robot-token>
```

### Status commands

```bash
# Show Harbor pod status
just harbor-status

# Run Harbor chainsaw health tests
just test-suite harbor
```

### ArgoCD app

- **App-of-apps**: `harbor-apps` in ArgoCD
- **Child apps**: `harbor-storage` (wave 1), `harbor-database` (wave 2), `harbor` (wave 3)
- **Chart**: `harbor` `1.15.1` from `https://helm.goharbor.io`
- **Values**: `harbor-gitops/helm/harbor-values.yaml`
- **Namespace**: `harbor`

### Storage

| Component | Backend | Details |
|---|---|---|
| Image data | Ceph RGW S3 | Bucket `harbor-registry`, user `harbor-registry-user` |
| Metadata DB | CloudNativePG | Database `harbor`, role `harbor` on `production-postgresql` |
| Redis cache | Rook/Ceph block | PVC `data-harbor-redis-0`, 1Gi |
| Trivy DB | Rook/Ceph block | PVC `data-harbor-trivy-0`, 5Gi |

### Documentation

- **Official docs**: https://goharbor.io/docs/2.11.0/
- [Working with Projects](https://goharbor.io/docs/2.11.0/working-with-projects/) — create projects, push/pull, robot accounts
- [Administration](https://goharbor.io/docs/2.11.0/administration/) — users, LDAP, webhooks, replication
- [Vulnerability Scanning](https://goharbor.io/docs/2.11.0/administration/vulnerability-scanning/) — Trivy config

### Secrets bootstrap (one-time, on fresh deploy)

See `scripts/README.md` — Harbor secrets section. Requires `harbor-role`, `harbor-admin`, and `harbor-secret-key` (exactly 16 chars) in Google Secret Manager before running teller.

The Ceph S3 credentials (`harbor-s3-credentials`) must be copied manually from the Rook-generated secret after the `CephObjectStoreUser` reconciles:

```bash
CEPH_SECRET="rook-ceph-object-user-rook-ceph-rgw-harbor-registry-user"
ACCESS_KEY=$(kubectl get secret $CEPH_SECRET -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d)
SECRET_KEY=$(kubectl get secret $CEPH_SECRET -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d)
kubectl create secret generic harbor-s3-credentials \
  --namespace harbor \
  --from-literal=REGISTRY_STORAGE_S3_ACCESSKEY="$ACCESS_KEY" \
  --from-literal=REGISTRY_STORAGE_S3_SECRETKEY="$SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -
```

---

## Argo Workflows — CI/CD Pipeline

[Argo Workflows](https://argoproj.github.io/workflows/) is the cluster's CI engine, deployed in the `argo-workflows` namespace and accessible at https://workflows.verticon.com (via kgateway, shared MetalLB IP `192.168.0.224` — see "Adding a New DNS Name for a Service").

### Logging in to the UI (issue #152)

argo-server's Service `argo-workflows-server` is ClusterIP and runs with `--auth-mode=client`. The only way in is https://workflows.verticon.com through kgateway. The old plain-HTTP LoadBalancer `192.168.0.209:2746` (and NodePort 32056 on every node) is gone, and `.209` is free in the MetalLB pool. `http://workflows.verticon.com` redirects (301) to HTTPS, and responses carry an HSTS header — as on every kgateway host (#154).

NetworkPolicy `argo-workflows/argo-server-ingress` (#155, `argo-workflows-gitops/templates/networkpolicy-argo-server.yaml`) admits TCP 2746 on the argo-server pod only from the kgateway proxy pods (`kgateway-system`, `gateway.networking.k8s.io/gateway-name: cluster-gateway`). Other pods and other nodes can no longer reach `argo-workflows-server.argo-workflows.svc:2746` or the pod IP directly; kubelet probes still work. Accepted exception: the host network of the argo-server pod's node (Calico always allows host → local pod). Rollback: git revert + push. `just test-suite argo-workflows` checks the policy, the 2746 port and that the pod IP is dropped from the test host.

Every UI/API request needs `Authorization: Bearer <K8s token>`. To log in:

```bash
ops argo token     # or: just argo-token
```

This copies `Bearer <token>` to the clipboard with xclip and never prints it. Paste it into the token box on the UI login page. After 60 s a detached job clears the clipboard if it still holds the token (compared by SHA-256 hash); a new run stops the earlier clear job, so its own 60 s apply. If the clear job cannot be started, or the copy fails, the command clears the clipboard again and fails. Clipboard history managers may keep their own copy. xclip does not use `-loops 1`: on GNOME/Wayland the XWayland clipboard bridge used up the single loop at once, so nothing could be pasted.

- **Token source**: Secret `argo-workflows/argo-ui.service-account-token` of the dedicated ServiceAccount `argo-ui` (`argo-workflows-gitops/templates/argo-ui-token.yaml`). Kubernetes fills in the token and ArgoCD manages the Secret; it is not in GSM or teller.
- **Rotate**: `kubectl delete secret argo-ui.service-account-token -n argo-workflows`. ArgoCD recreates it with a new token and the old one stops working. Run `ops argo token` again and log in again.

> **Warning:** until #144 (Kubernetes RBAC not enforced — the API server runs AlwaysAllow) is fixed, this token is effectively **cluster-admin and never expires**. Treat it like a root credential and rotate it after any suspected exposure. Client mode accepts any valid cluster token. The `argo-ui` Roles (argo-workflows: workflow/template/cron-workflow CRUD, pod logs and events read; argo-events: event sources/sensors/eventbus read; ClusterWorkflowTemplates read) only take effect once #144 lands. Artifact download from the UI may then need extra RBAC (revisit with #144).

**CLI and automation are unaffected.** The `argo` CLI, `ops ci`, `just test-build-e2e` and the git-push Sensor run in kube mode (straight to the K8s API via kubeconfig or ServiceAccount), not through argo-server; no `ARGO_SERVER` is needed. To use the CLI through the gateway instead:

```bash
ARGO_SERVER=workflows.verticon.com:443 ARGO_SECURE=true ARGO_HTTP1=true ARGO_TOKEN='Bearer <token>' argo list -n argo-workflows
```

`ARGO_HTTP1=true` is required through Envoy.

### image-build-push ClusterWorkflowTemplate

The primary CI primitive is the `image-build-push` ClusterWorkflowTemplate. It builds container images using Kaniko and pushes them to Harbor. Being cluster-scoped, it is callable from any namespace without duplication.

```bash
argo submit -n argo-workflows \
  --from clusterworkflowtemplate/image-build-push \
  -p repo-url=https://github.com/jconlon/myapp \
  -p image=registry.verticon.com/library/myapp:v1.0.0 \
  -p context=.                  `# subdirectory containing Dockerfile` \
  -p dockerfile=Dockerfile      `# path within context` \
  -p revision=main              `# branch name, or full 40-hex SHA on a branch`
```

Kaniko uses the `harbor-credentials` secret for Harbor authentication and caches `RUN` layers in `registry.verticon.com/cache/kaniko` (Harbor project `cache`, one repo shared by all images, entries reused for two weeks). The path needs both a project and a repo: with only the project, Harbor answers 400 and Kaniko just logs a warning and builds without a cache (#150). `just test-build-e2e` checks the cache.

**Hardening (issue #141, Release 1):**

- Every parameter is validated at the top of each step and the step fails closed on a bad value.
- `revision` must be a branch name or a full 40-hex SHA reachable from a branch of `repo-url`. Tags, PR refs and fork commits are rejected.
- The GitHub token reaches git only through an env-only credential helper; it is not written to any git config.
- Images are pinned by digest: `alpine/git` v2.54.1, `kaniko` v1.24.0, `ci-tools:latest@sha256:…`.
- The ServiceAccount token is not mounted into user containers. The Argo executor gets its token from Secret `argo-workflow.service-account-token` (`argo-workflows-gitops/templates/argo-workflow-executor-token.yaml`). To rotate it, delete the Secret; ArgoCD recreates it.
- Runs are capped at 1h (`activeDeadlineSeconds: 3600`), so a run stuck in FailedMount (e.g. the executor token Secret is missing) fails instead of hanging. The longest real build so far took about 37s.
- Known follow-ups: #144 (Kubernetes RBAC is not enforced), #145 (Harbor robot scope / tag immutability), #142 (kaniko is archived upstream).

### ci-tools image

A lightweight helper image used by workflow steps that need `git`, `gh` (GitHub CLI), and `yq`:

- **Image**: `registry.verticon.com/library/ci-tools:latest`
- **Source**: `images/ci-tools/Dockerfile` in this repo
- **Rebuilt via**: `image-build-push` ClusterWorkflowTemplate (see below)

To rebuild after updating the Dockerfile:

```bash
argo submit -n argo-workflows \
  --from clusterworkflowtemplate/image-build-push \
  -p repo-url=https://github.com/jconlon/ops-microk8s \
  -p image=registry.verticon.com/library/ci-tools:latest \
  -p context=images/ci-tools
```

> **After rebuilding**, update the `ci-tools:latest@sha256:` digest pin in `argo-workflows-gitops/templates/image-build-push.yaml`. Otherwise `create-pr` keeps running the old digest. #145 (D7) tracks moving to immutable tags.

### Adding a new image to Harbor via CI

Any Dockerfile in this repo (or any other repo) can be built and pushed using the ClusterWorkflowTemplate. Place the Dockerfile in a subdirectory and submit with the appropriate `context` parameter. No local Docker daemon required — Kaniko runs inside the cluster.

Builds are also triggered on `git push` via the Argo Events webhook at https://events.verticon.com/push (`git-push` Sensor → `image-build-push`), which requires a bearer token — see [CI Webhook Authentication](docs/ci-webhook-auth.html).

### just recipes

```bash
just test-build-e2e     # Full end-to-end CI pipeline test (Kaniko build → Harbor push → cleanup)
just argo-status        # Show Argo Workflows pod status
just argo-token         # Copy "Bearer <token>" for the UI login to the clipboard (never printed)
```

---

## Loki Log Aggregation

[Grafana Loki](https://grafana.com/oss/loki/) is a horizontally scalable, multi-tenant log aggregation system. It is deployed in monolithic single-binary mode in the `loki` namespace, with Ceph RGW S3 as the log chunk backend.

- **Service URL**: https://loki.verticon.com (kgateway `HTTPRoute`, shared MetalLB IP `192.168.0.224` — see "Adding a New DNS Name for a Service"; no longer Caddy-fronted as of issue #108)
- **Grafana integration**: available in the Explore tab → Loki datasource
- **Log sources**: all 8 cluster nodes (pod logs + OS syslog + systemd journal), external machines via Promtail systemd service

### LogQL query examples

```
# All logs from the harbor namespace containing "error"
{namespace="harbor"} |= "error"

# Logs from the puffer node containing "Power key"
{node="puffer"} |= "Power key"

# Syslog from gold node containing NVMe events
{job="syslog", node="gold"} |= "nvme"
```

> **Note:** Caddy's `loki.verticon.com` block previously set `request_body { max_size 0 }` to disable its body size limit for bulk Promtail log pushes. kgateway (Envoy) has its own default request body size behavior which has not yet been verified against real bulk Promtail push volume — if external Promtail agents start seeing request failures, check kgateway/Envoy buffer/body-size settings first.

### External Promtail install (mudshark/oyster/minnow)

For non-cluster Ubuntu machines, use the install script to ship syslog and journal to Loki:

```bash
# Copy scripts/promtail-external/ to the machine, then:
sudo bash scripts/promtail-external/install.sh <hostname>
# e.g.:  sudo bash install.sh mudshark
```

See `scripts/promtail-external/install.sh` for full installation details.

---

## vLLM — Self-Hosted LLM Inference

vLLM deployed via the [production-stack](https://github.com/vllm-project/production-stack) Helm chart, managed by ArgoCD. Runs `Qwen/Qwen2.5-7B-Instruct-AWQ` (INT4 quantized, ~4 GiB VRAM) on whale's RTX 2000 Ada GPU (16 GB VRAM).

### Model

| Field         | Value                             |
| ------------- | --------------------------------- |
| Model         | `Qwen/Qwen2.5-7B-Instruct-AWQ`    |
| Quantization  | AWQ INT4                          |
| Max context   | 8192 tokens                       |
| GPU           | RTX 2000 Ada (16 GB) on `whale`   |
| VRAM usage    | ~4 GiB model + ~9 GiB KV cache    |

### Addresses

| Access          | Address                                                  | Use                              |
| --------------- | -------------------------------------------------------- | -------------------------------- |
| External (kgateway, HTTPS) | `https://vllm.verticon.com/v1`                 | API calls from workstation       |
| Internal (cluster) | `http://vllm-router-service.vllm.svc.cluster.local/v1` | in-cluster clients (freshrss-streams) |

The router Service is ClusterIP (#169): kgateway is the only entry from outside the cluster. The former plain-HTTP MetalLB LB `192.168.0.218` (NodePorts 31390/30189) is gone and `.218` is free in the MetalLB pool. In-cluster traffic, streams → router included, is still unencrypted pod-network traffic (Calico VXLAN, no WireGuard), as for every in-cluster service — accepted per #167 D1.

### API Access

The API is OpenAI-compatible. Use `https://vllm.verticon.com/v1` as the base URL.

**API key (#167):** chat completions, and every other `/v1/*` route the router forwards to the engine, need `Authorization: Bearer <key>`; without it (or with a wrong key) the API answers `401`. `/health` stays open, and so does `/v1/models`: the router answers it itself without a key (through the gateway and in-cluster), so a `200` there does not prove the key works. The key lives in GSM `vllm-api-key`; teller (`teller/.teller-vllm.yml`, see its runbook comment) writes it to the K8s Secret `vllm-api-key` (key `token`) in the `vllm` and `freshrss` namespaces and to the workstation file `~/.config/verticon/vllm-api-key` (mode 600). Read the key from that file and pass the header to curl on stdin, so it never appears in argv or on screen. From outside the cluster, send the key only over HTTPS (`https://vllm.verticon.com`).

```bash
# List available models (the router answers without a key; sending it does no harm)
printf 'Authorization: Bearer %s\n' "$(cat ~/.config/verticon/vllm-api-key)" \
  | curl -s -H @- https://vllm.verticon.com/v1/models | jq .

# Health check (no key needed)
curl https://vllm.verticon.com/health

# Chat completion
printf 'Authorization: Bearer %s\n' "$(cat ~/.config/verticon/vllm-api-key)" \
  | curl -s -H @- https://vllm.verticon.com/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "Qwen/Qwen2.5-7B-Instruct-AWQ",
    "messages": [{"role": "user", "content": "What is the capital of France?"}],
    "max_tokens": 100,
    "temperature": 0.7
  }' | jq .choices[0].message.content
```

**Python (OpenAI SDK):**

```python
from pathlib import Path
from openai import OpenAI

client = OpenAI(
    base_url="https://vllm.verticon.com/v1",
    api_key=Path("~/.config/verticon/vllm-api-key").expanduser().read_text().strip(),
)

response = client.chat.completions.create(
    model="Qwen/Qwen2.5-7B-Instruct-AWQ",
    messages=[{"role": "user", "content": "What is the capital of France?"}],
    max_tokens=100,
    temperature=0.7,
)
print(response.choices[0].message.content)
```

**Rotation:** the key is an env var, read only when a container starts. Add a new GSM version, re-run the teller commands (both Secrets and the workstation file), then `kubectl rollout restart deploy -n vllm` (router and engine; the engine uses the Recreate strategy on one GPU, so expect ~8–10 min of API downtime) and `kubectl rollout restart deploy/streams -n freshrss`. There is a single key and no overlap: callers get `401` until they have the new key.

**NetworkPolicy** `vllm-engine-allow-router-only` (`vllm-gitops/manifests/`): only router pods reach the engine on TCP 8000, so the engine's keyless GPU paths (`/invocations`, `/inference/v1/generate`) are closed to other pods and nodes. Accepted exception: whale's host network can still reach the engine (Calico always allows host-to-local-pod traffic).

### Status commands

```bash
# Show vLLM pod placement and status
just vllm-status

# Run vLLM chainsaw tests (ArgoCD health, pod Ready, NetworkPolicy, key Secret, /health,
# 401 without/with a wrong key, /v1/models + chat with the key, gateway 401/200, engine not directly reachable,
# router Service ClusterIP with no LoadBalancer IP and no NodePort)
just test-suite vllm
```

### ArgoCD app

- **App**: `vllm` in ArgoCD
- **Chart**: `vllm-stack` from `https://vllm-project.github.io/production-stack`, pinned to `0.1.14` (#167)
- **Values**: `vllm-gitops/helm/vllm-values.yaml`
- **Manifests**: `vllm-gitops/manifests/` (engine NetworkPolicy)
- **Namespace**: `vllm`
- **Unmanaged Application**: `vllm` is not in any app-of-apps. After a push that changes `argoCD-apps/vllm-app.yaml`, run `kubectl apply -f argoCD-apps/vllm-app.yaml` by hand; values changes go live on push alone.

---

## Restic Backups

Automated incremental backups of `/home/jconlon` to Ceph RGW object storage using [Restic](https://restic.readthedocs.io/). Implemented in [issue #18](https://github.com/jconlon/ops-microk8s/issues/18).

### Overview

- **Repository**: `s3:http://192.168.0.204/restic-backups` (Ceph RGW). This is the `rook-ceph-rgw-external` MetalLB IP, used directly rather than `https://s3.verticon.com`; the restic config is owned by the dotfiles repo, so change it there if it ever moves
- **Source**: `/home/jconlon` (excludes Music, Downloads, caches, build artifacts)
- **Secrets**: Injected at runtime via teller from Google Secret Manager — no credentials on disk
- **Teller config**: `~/dotfiles/restic/restic/.teller-restic-ceph.yml`

### Schedule

| Operation  | Schedule                | Purpose                                   |
| ---------- | ----------------------- | ----------------------------------------- |
| **Backup** | Daily at 3:00 AM        | Incremental backup                        |
| **Prune**  | Sunday at 4:00 AM       | Remove old snapshots, reclaim space       |
| **Verify** | 1st of month at 5:00 AM | Repository integrity check (5% data read) |

All timers have `Persistent=true` — if the machine was off at the scheduled time, the job runs shortly after boot.

### Retention Policy

```
--keep-hourly 24    # last 24 hours
--keep-daily 7      # last 7 days
--keep-weekly 4     # last 4 weeks
--keep-monthly 6    # last 6 months
--keep-yearly 2     # last 2 years
```

### Installation

```bash
cd scripts/restic/systemd
sudo ./install-restic.sh
```

### Verification and Management

```bash
# Check timer schedule and next run times
systemctl list-timers restic-*

# Check service status
systemctl status restic-backup.service

# View logs
tail -f /var/log/restic-backup.log
tail -f /var/log/restic-prune.log
tail -f /var/log/restic-verify.log

# Manual runs
sudo systemctl start restic-backup.service
sudo systemctl start restic-prune.service
sudo systemctl start restic-verify.service

# List recent snapshots
cd ~/dotfiles
devbox run -- teller --config restic/restic/.teller-restic-ceph.yml run -- restic snapshots --latest 5

# Check repository size
devbox run -- teller --config restic/restic/.teller-restic-ceph.yml run -- restic stats --mode restore-size
```

See [`scripts/restic/systemd/README-restic.md`](scripts/restic/systemd/README-restic.md) for full documentation including troubleshooting and uninstall.

## Project Structure

```
ops-microk8s/
├── README.md                        # This documentation
├── CLAUDE.md                        # Claude Code instructions and guidance
├── justfile                         # Task runner (just test, just harbor-status, etc.)
├── devbox.json                      # Dev environment (argocd, k9s, kafkactl, kcat, chainsaw, python, uv)
├── ops                              # Nushell script wrapper (ops argocd / freshrss / kafka / cluster)
│
├── scripts/                         # See scripts/README.md for full details
│   ├── README.md                    # Scripts index and usage guide
│   ├── argocd.nu                    # ArgoCD management commands
│   ├── cluster.nu                   # Cluster health/uptime via Prometheus
│   ├── freshrss.nu                  # FreshRSS DB access and feed generation
│   ├── kafka.nu                     # Kafka Schema Registry commands
│   ├── sync-music-to-ceph.sh        # Sync ~/Music to Ceph RGW
│   ├── sync-pictures-to-ceph.sh     # Sync ~/Pictures to Ceph RGW
│   ├── systemd/                     # Systemd units for sync jobs
│   └── restic/                      # Restic backup scripts and systemd units
│
├── teller/                          # Teller configs — pull secrets from GSM → K8s
│   ├── .teller-freshrss.yml
│   ├── .teller-grafana.yml
│   ├── .teller-harbor.yml
│   ├── .teller-hasura.yml
│   ├── .teller-pgadmin.yml
│   ├── .teller-postgresql.yml
│   ├── .teller-vllm.yml
│   └── .teller-wallabag.yml
│
├── tests/                           # Chainsaw e2e tests (run via: just test)
│   ├── argocd/
│   ├── cluster/
│   ├── gpu/
│   ├── harbor/
│   ├── postgresql/
│   ├── storage/
│   └── vllm/
│
├── argoCD-apps/                     # ArgoCD application definitions
│   ├── argocd-self-managed.yaml
│   ├── cosmo-apps.yaml
│   ├── freshrss-apps.yaml
│   ├── gpu-operator-app.yaml
│   ├── harbor-apps.yaml
│   ├── hasura-apps.yaml
│   ├── kafka-apps.yaml
│   ├── kured-app.yaml
│   ├── monitoring-apps.yaml
│   ├── postgresql-apps.yaml
│   ├── rssbridge-app.yaml
│   ├── vllm-app.yaml
│   ├── wallabag-apps.yaml
│   ├── cosmo/
│   ├── freshrss/
│   ├── harbor/                      # harbor-storage, harbor-db, harbor (sync-waves 1-3)
│   ├── hasura/
│   ├── kafka/
│   ├── monitoring/
│   ├── postgresql/
│   ├── rook-ceph-apps/
│   └── wallabag/
│
├── harbor-gitops/                   # Harbor container registry
│   ├── helm/harbor-values.yaml      # Helm values (Ceph S3, external PG, ClusterIP)
│   ├── database/harbor-database.yaml
│   └── storage/harbor-registry-user.yaml  # CephObjectStoreUser
│
├── kafka-gitops/                    # Strimzi Kafka
│   ├── helm/                        # Strimzi operator Helm values
│   ├── cluster/                     # KafkaNodePool + Kafka cluster manifests
│   └── schema-registry/             # Schema Registry Helm values
│
├── cosmo-gitops/                    # Cosmo GraphQL router
│   ├── app/
│   └── config/
│
├── hasura-gitops/                   # Hasura GraphQL engine
│   ├── app/
│   └── database/
│
├── freshrss/                        # FreshRSS RSS reader
│   ├── helm/
│   └── database/
│
├── vllm-gitops/                     # vLLM inference server
│   ├── helm/vllm-values.yaml
│   └── manifests/                   # engine NetworkPolicy (#167)
│
├── gpu-operator-gitops/             # NVIDIA GPU operator
│
├── kured-gitops/                    # Kured automated node reboots
│   ├── helm/
│   └── node-setup/
│
├── rssbridge-gitops/                # RSS-Bridge
│
├── wallabag-gitops/                 # Wallabag read-later
│
├── monitoring/                      # Prometheus/Grafana/AlertManager Helm values
│   └── helm/
│       ├── prometheus-only-values.yaml
│       ├── grafana-only-values.yaml
│       └── alertmanager-only-values.yaml
│
├── rook-ceph/                       # Rook/Ceph storage
│   ├── cluster/                     # CephCluster + toolbox
│   ├── helm/                        # Rook operator Helm values
│   ├── monitoring/
│   ├── object-storage/              # CephObjectStore + CephObjectStoreUsers
│   └── storageclasses/
│
└── postgresql-gitops/               # CloudNativePG
    ├── cluster/                     # Cluster definition + managed roles
    ├── backup/                      # ScheduledBackup to Ceph S3
    ├── monitoring/
    └── networking/                  # LoadBalancer services (primary + readonly)
```

## Adding a New DNS Name for a Service

**As of issue #108, HTTP(S) services are exposed via kgateway (Gateway API), not Caddy.** kgateway fronts all HTTP(S) traffic behind a single shared MetalLB IP (`192.168.0.224`), routed by hostname (SNI/HTTP Host) instead of one dedicated IP + Caddyfile block per service. Real Let's Encrypt certs are issued automatically per hostname via cert-manager's DNS-01 solver (Cloudflare) — see `docs/plans/2026-07-05-migrate-to-kgateway.md` for the full architecture and rationale (HTTP-01 cannot work here: `*.verticon.com` resolves to private LAN IPs, unreachable from the public internet for ACME validation).

### For a new HTTP(S) service (current procedure)

1. **Add a `Certificate`** in `cert-manager-gitops/resources/certificates/<service>-certificate.yaml`:
   ```yaml
   apiVersion: cert-manager.io/v1
   kind: Certificate
   metadata:
     name: <service>-tls
     namespace: kgateway-system
   spec:
     secretName: <service>-tls
     dnsNames:
       - <service>.verticon.com
     issuerRef:
       name: letsencrypt-http01
       kind: ClusterIssuer
   ```
2. **Add a per-hostname HTTPS listener** to the shared `Gateway` in `kgateway-gitops/resources/gateway.yaml`:
   ```yaml
   - name: https-<service>
     protocol: HTTPS
     port: 443
     hostname: "<service>.verticon.com"
     tls:
       mode: Terminate
       certificateRefs:
         - name: <service>-tls
     allowedRoutes:
       namespaces:
         from: All
   ```
3. **Add an `HTTPRoute`** in `kgateway-gitops/resources/httproutes/<service>-httproute.yaml`, in the **same namespace as the backend Service** (avoids needing a `ReferenceGrant`) — confirm the real Service name/namespace/port with `kubectl get svc -A | grep <service>` first, don't assume:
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
   `sectionName: https-<service>` is required: a route without it would also try to attach to the port-80 `http` listener, which only accepts routes from `kgateway-system`. The HSTS filter (#154) is required on every HTTPS route — `just test-suite kgateway` checks it on every Gateway HTTPS hostname. No redirect route is needed: the catch-all `http-to-https-redirect` already covers the new host. If the backend streams (SSE, long API calls, large downloads), also set `timeouts.request` on the rule: Envoy's default route timeout cuts every request at 15 s (#158; `0s` only for backends that require a login, otherwise a finite value such as `5m` or `1h`). Websocket backends need nothing extra: upgrades are enabled gateway-wide by ListenerPolicy `cluster-gateway-listeners`, and the route timeout does not cut an upgraded stream (#166).
4. **Add a Cloudflare A record** pointing at `192.168.0.224` (DNS only, not proxied) — same as before, just a different target IP.
5. Commit and push — ArgoCD auto-syncs `kgateway-resources-app` and `cert-manager-resources-app` (both watch subdirectories, `directory.recurse: true` required). Verify: `kubectl get httproute,certificate -A` and `curl --resolve <service>.verticon.com:443:192.168.0.224 https://<service>.verticon.com/`.

Gotchas (the first and last were found the hard way during the migration — see the plan doc's Task 5 guidance):
- kgateway routes HTTPS listeners by **TLS SNI**, not just the HTTP `Host` header — `curl -H "Host: ..."` against the raw Gateway IP gets a TLS-level connection reset; use `--resolve <host>:443:192.168.0.224` instead.
- The shared port-80 `http` listener has one route: the catch-all `http-to-https-redirect` in `kgateway-system` (`hostnames: ["*.verticon.com"]`, #154), which sends every `http://<host>.verticon.com/<path>?<query>` a 301 to the same `https://` URL. Port-80 traffic never reaches a backend; a Host outside `*.verticon.com`, or the bare IP, gets 404 (any `*.verticon.com` name is redirected, even one with no HTTPS listener). The listener has `allowedRoutes.namespaces.from: Same`, so routes from other namespaces cannot attach to port 80.
- HSTS (`max-age=31536000`, no includeSubDomains/preload) means a failed cert renewal becomes a hard browser error with no click-through, for up to a year. To undo HSTS for a host, have its route send `max-age=0` for a while before removing the filter. Cert-expiry alerting is in place ([#159](https://github.com/jconlon/ops-microk8s/issues/159)): PrometheusRule `cert-manager-alerts` (`monitoring/rules/cert-manager-alerts.yaml`) fires `CertificateExpiringSoon` (< 14 d), `CertificateExpiryCritical` (< 3 d), `CertificateExpired`, `CertificateRenewalOverdue` (> 2 d past renewal time), `CertificateNotReady` (1h) and `CertManagerCertificateMetricsAbsent`; `just test-suite cert-manager` checks them. Gateway alerting (#173): PodMonitor `kgateway-system/cluster-gateway-proxy` scrapes the Envoy proxy, and PrometheusRule `kgateway-alerts` (`monitoring/rules/kgateway-alerts.yaml`) fires `KgatewayWebsocketUpgradeRejected` (any refused websocket upgrade in 30 min — the ListenerPolicy no longer applies) and `KgatewayProxyMetricsAbsent` (30 min); `just test-suite kgateway` checks them. Alerts reach you only through the desktop poller `ops alertmanager notify`; an off-box channel is [#165](https://github.com/jconlon/ops-microk8s/issues/165).
- NetworkPolicy `cluster-gateway-proxy-ingress` (#174, `kgateway-gitops/resources/networkpolicy-gateway-proxy.yaml`) opens only TCP 80 and 443 on the proxy pods to all sources (plus 9091 to Prometheus). A new hostname on the existing 443 listener needs no change, but a **new listener port** must be added to the policy's 80/443 rule in the same change, or its traffic is dropped.
- This machine's local DNS resolver caches the old A record for its TTL after a Cloudflare change — a `curl`/`dig` run here right after a cutover may show a stale answer for up to ~1-2 minutes. Public resolvers (`dig @1.1.1.1`) reflect the change immediately; real end users are unaffected since their own resolvers aren't warmed with the stale answer.

### For a non-HTTP(S) / raw TCP service

Services that aren't plain HTTP(S) — PostgreSQL and Kafka's external broker listener are the remaining examples — are out of scope for kgateway `HTTPRoute`; they keep their own dedicated MetalLB IP, with DNS (if any) pointing directly at that IP. No Caddy or Gateway is involved. Gateway API has an experimental `TCPRoute`/`TLSRoute` channel for this; adopting it is a separate, future decision. (Ceph RGW/S3 is HTTP-based and has already been migrated to kgateway — see the table below.)

Caddy no longer fronts any cluster service — it's kept running only for mullet's own static-file sites (`mullet.verticon.com`, `mullet.verticon.lab`). This is intentionally out of scope, not pending work: these sites never consumed a MetalLB IP (so they were never part of the IP-exhaustion problem this migration solved), and there's no Kubernetes Service for them to route to — moving them to kgateway would mean standing up a new in-cluster static-file service for no operational benefit.

### Existing service hostnames

**Via kgateway** (shared MetalLB IP `192.168.0.224`, SNI-routed) — all in-scope HTTP(S) services:

| Service        | Hostname                          |
| -------------- | ---------------------------------- |
| pgAdmin        | https://pgadmin.verticon.com       |
| Prometheus     | https://prometheus.verticon.com    |
| AlertManager   | https://alertmanager.verticon.com  |
| Grafana        | https://grafana.verticon.com       |
| Loki           | https://loki.verticon.com          |
| Harbor (registry) | https://registry.verticon.com   |
| Argo Workflows | https://workflows.verticon.com — UI/API need a bearer token from `ops argo token` (#152); `http://` redirects to HTTPS (every kgateway host does, #154) |
| Argo Events    | https://events.verticon.com/push — git-push webhook, `Authorization: Bearer <token>` required (401 without; #141); payload, token and hook: `scripts/hooks/README.md`; why and token lifecycle: [CI Webhook Authentication](docs/ci-webhook-auth.html) |
| ArgoCD         | https://argocd.verticon.com        |
| FreshRSS       | https://freshrss.verticon.com      |
| Wallabag       | https://wallabag.verticon.com      |
| Hasura         | https://hasura.verticon.com        |
| Kafka UI       | https://kafka.verticon.com         |
| Ceph RGW (S3)  | https://s3.verticon.com            |
| Apicurio (schema-registry) | https://schema-registry.verticon.com |
| vLLM (OpenAI API) | https://vllm.verticon.com — net-new, never had a Caddy entry; API key required (#167) |
| Jellyfin | https://jellyfin.verticon.com — media server, net-new (#116), never had a Caddy entry |

**Via Caddy on mullet** (mullet's own static sites — intentionally out of scope, not a cluster service):

| Hostname                | Purpose |
| ------------------------ | ------- |
| mullet.verticon.com      | Static site (`/var/caddy/site`) |
| mullet.verticon.lab      | Static site (`/var/caddy/html`, local-only) |

**Raw MetalLB, no hostname** (non-HTTP protocols — Gateway API's experimental `TCPRoute` could handle these, not yet adopted):

| Service               | MetalLB IP    |
| --------------------- | ------------- |
| PostgreSQL (primary)  | 192.168.0.210 |
| PostgreSQL (readonly) | 192.168.0.211 |
| Kafka (external broker) | 192.168.0.213 |

---

## Troubleshooting

### Common Issues

#### Ceph Health Checks

```bash
# Check Ceph cluster health
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph status

# Check OSD status
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph osd status

# Check PG status
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph pg stat
```

### Useful Commands

```bash
# Check cluster status
microk8s status
kubectl get nodes

# Check Ceph storage status
kubectl get cephcluster -n rook-ceph
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph status
kubectl get pods -n rook-ceph

# Monitor storage
kubectl get pv,pvc --all-namespaces
kubectl get storageclass

# Check monitoring stack
kubectl get pods -n monitoring
kubectl get servicemonitors,prometheusrules --all-namespaces

# Check PostgreSQL cluster
kubectl get cluster -n postgresql-system
kubectl get pods -n postgresql-system

# ArgoCD operations
devbox run -- argocd app list
devbox run -- argocd app sync <app-name>
```

### Development Environment

```bash
# Enter development shell with tools
devbox shell

# Available tools:
# - argocd: ArgoCD CLI
# - k9s: Kubernetes cluster management
# - kubectl: Kubernetes CLI
# - python / uv: Python runtime + package manager (venv auto-activated)
# - nu: Nushell for ops scripts
# - psql / barman: PostgreSQL CLI tools
# - teller: Secret injection from Google Secret Manager
# - kafkactl / kcat: Kafka CLI tools
# - chainsaw: Kyverno e2e test runner
```
