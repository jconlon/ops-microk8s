# Kured — Kubernetes Reboot Daemon

Automated rolling node reboots for the MicroK8s cluster. Kured safely drains and reboots one node at a time when a node needs a reboot, meaning either:

- `/var/run/reboot-required` exists (written by update-notifier during unattended-upgrades), **or**
- the running kernel (`uname -r`) is older than the newest installed kernel (`linux-version list | linux-version sort`), **or**
- the loaded NVIDIA kernel module (`/sys/module/nvidia/version`) differs from the on-disk module for the running kernel (`modinfo -F version nvidia`). In practice only whale has one.

The kernel check is required because on Livepatch nodes update-notifier deliberately **never** writes `/var/run/reboot-required` for kernel packages. It defers to Livepatch, and Livepatch's own apt hook only ever removes the flag. Without the check, Livepatch nodes stay on old kernels forever (issue #133).

The NVIDIA check (issue #171) exists because unattended-upgrades upgrades whale's apt-managed host driver (userspace libraries plus a DKMS-built module), but a driver-only DKMS upgrade never creates `/var/run/reboot-required` and does not change the kernel. Until a reboot loads the new module, every new GPU container fails with `nvml error: driver/library version mismatch`. On 2026-12-04 the driver went from 580.178.04 to 580.196.07, and vLLM went down on 2026-12-06 when #167 recreated the engine pod; the same upgrade also landed on 2026-05-21, 2026-07-25 and 2026-09-11. kured now reboots whale in the next 02:00–06:00 window after such an upgrade: about 8–10 min of vLLM downtime, roughly once a quarter. The check is fail-safe: on a node with no nvidia module loaded (every node except whale), or if `modinfo` fails or prints nothing (for example a failed DKMS build), it does not ask for a reboot.

All three checks run as a single `rebootSentinelCommand` in `helm/kured-values.yaml` (exit 0 = reboot, 1 = no reboot).

## Architecture

| Layer | Tool | Nodes |
|-------|------|-------|
| Live kernel patches (no reboot) | Livepatch via Ubuntu Pro Free | mullet, trout, whale, tuna, gold |
| Security package updates | unattended-upgrades | All 8 nodes |
| Safe rolling reboots when needed | kured | All 8 nodes |

## Deployment

Kured is deployed via ArgoCD as a Helm chart into `kube-system`. The ArgoCD Application is at `argoCD-apps/kured-app.yaml`.

Bootstrap (first time only):
```bash
kubectl apply -f argoCD-apps/kured-app.yaml
```

## Configuration

See `helm/kured-values.yaml`:
- **Reboot window**: 02:00–06:00 Eastern
- **Check period**: every 1 hour
- **Reboot trigger**: `rebootSentinelCommand` (sentinel file **or** newer installed kernel **or** NVIDIA module mismatch). This requires `useRebootSentinelHostPath: false`, otherwise the chart silently drops the command.
- **Drain timeout**: 2 hours (generous for Ceph workloads)
- **Tolerations**: runs on control plane nodes

## Alerts

`monitoring/kured-alerts.yaml` (a PodMonitor plus a PrometheusRule, rule group `kured`):

- **`KuredRebootStuck`** (warning, issue #43): `max by (node) (max_over_time(kured_reboot_required[15m])) == 1` for 48h. A node has needed a reboot through two full reboot windows. The expression drops the `pod` label: the daily 04:00 UTC rollout restart of the kured DaemonSet (#101) starts a new series per node every day, so the old `kured_reboot_required == 1` restarted the 48h timer daily and could never fire. The 15m `max_over_time` bridges the restart gap.
- **`KuredRebootLoop`** (warning, issue #171): a node booted 3 or more times in 3 days (`changes(node_boot_time_seconds[3d]) >= 3`). kured reboots a node at most once per night, so this means the sentinel keeps saying "reboot needed" after each boot (or repeated manual or crash reboots). `KuredRebootStuck` is not a reliable loop signal: each reboot takes the node's kured metric away, and if the gap is longer than its 15m bridge the 48h timer restarts. The boot time comes from node-exporter; a series only changes on a real reboot or a clock step (see the follow-up check in `docs/plans/2026-12-06-kured-nvidia-mismatch.md`). `sum by (node)` merges the series when the node-exporter pod is recreated; a boot during that recreation is not counted. The alert keeps firing for up to 3 days after a loop ends. The runbook is in the alert description: check each sentinel condition on the node; for the NVIDIA case check `lsinitramfs /boot/initrd.img-$(uname -r) | grep nvidia` (an older `nvidia.ko` in the initramfs would cause a nightly loop) and `dkms status`; stop all kured reboots meanwhile by taking the lock by hand with `kubectl -n kube-system annotate ds kured weave.works/kured-node-lock='{"nodeID":"manual"}'` and remove it afterwards with `kubectl -n kube-system annotate ds kured weave.works/kured-node-lock-`.
  - Retention: Prometheus keeps about 14-15 days (`retentionSize` 100GB, `retention` 15d, #172; it was about 4-5 days under the old 40GiB cap). The 3-day window needs at least 3 days of data; if retention ever shrinks below that, the alert undercounts.

Alerts reach you only through the desktop poller `ops alertmanager notify` (see `docs/notifications.html`).

## Node Setup (one-time, run on each node)

### 1. Unattended-Upgrades (all 8 nodes)

Copy and run on each node:
```bash
scp kured-gitops/node-setup/setup-unattended-upgrades.sh <node>:
ssh <node> sudo bash setup-unattended-upgrades.sh
```

Nodes: `mullet`, `trout`, `tuna`, `whale`, `gold`, `squid`, `puffer`, `carp`

### 2. Canonical Livepatch (5 nodes only)

Requires an Ubuntu Pro Free token from https://ubuntu.com/pro/dashboard (free for up to 5 machines).

```bash
scp kured-gitops/node-setup/setup-livepatch.sh <node>:
ssh <node> sudo bash setup-livepatch.sh <your-pro-token>
```

**Livepatch nodes** (Ubuntu Pro Free — 5 machine limit):
- `mullet` — Control Plane
- `trout` — Control Plane
- `whale` — Control Plane
- `tuna` — Worker
- `gold` — Ceph Storage

Livepatch nodes still reboot via kured when a new kernel is installed, through the kernel-version check above. Livepatch covers the gap between the kernel install and the next reboot window.

**kured-only nodes** (no Livepatch — Ceph tolerates rolling reboots):
- `squid` — Ceph Storage
- `puffer` — Ceph Storage
- `carp` — Ceph Storage

## Verification

```bash
# DaemonSet ready, all three sentinel conditions rendered, both alert rules loaded
just test-suite kured

# Check kured DaemonSet
kubectl get ds -n kube-system kured
kubectl get pods -n kube-system -l app.kubernetes.io/name=kured

# Check kured logs
kubectl logs -n kube-system -l app.kubernetes.io/name=kured --tail=50

# Check unattended-upgrades on a node
ssh <node> systemctl status unattended-upgrades

# Check Livepatch status on a Pro node
ssh mullet canonical-livepatch status

# Manually trigger a test reboot (on a non-critical node)
ssh squid sudo touch /var/run/reboot-required
```
