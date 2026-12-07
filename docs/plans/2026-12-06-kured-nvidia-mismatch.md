# 2026-12-06: kured reboots a node when the loaded NVIDIA module differs from the installed driver (issue #171)

Issue: https://github.com/jconlon/ops-microk8s/issues/171. Refs #167 (the vLLM outage that exposed it) and #133 (the existing Livepatch kernel check).

## Goal
kured's `rebootSentinelCommand` (`kured-gitops/helm/kured-values.yaml`) also exits 0 ("reboot needed") when the loaded NVIDIA kernel module (`/sys/module/nvidia/version`) differs from the on-disk module for the running kernel (`modinfo -F version nvidia`). A driver-only DKMS upgrade by unattended-upgrades never creates `/var/run/reboot-required` and does not change the kernel, so until now nothing rebooted whale, and every new GPU container failed with `nvml error: driver/library version mismatch`.

The two existing conditions (the flag file, and running kernel older than the newest installed kernel, #133) are unchanged. On nodes with no nvidia module, or when `modinfo` fails, is missing or prints nothing, the new check falls through to exit 1 (fail safe: no reboot).

## Acceptance criteria (from the issue)
- [ ] A sentinel on whale returns "reboot needed" when the versions differ and "no reboot" when they match, shown by a dry evaluation on the node (no test reboot).
- [ ] No change on non-GPU nodes: the sentinel result there matches the current behaviour.
- [ ] The kured app is Synced and Healthy. A chainsaw or `just` check, if practical.
- [ ] Documented: CLAUDE.md, plus the memory/README notes about kured.

## Final command (rendered by chart kured 5.12.0)
```
--reboot-sentinel-command=sh -c 'test -e /var/run/reboot-required && exit 0; k=$(linux-version list 2>/dev/null | linux-version sort | tail -n1); test -n "$k" && test "$k" != "$(uname -r)" && exit 0; l=$(cat /sys/module/nvidia/version 2>/dev/null); test -n "$l" || exit 1; d=$(modinfo -F version nvidia 2>/dev/null | head -n1); test -n "$d" && test "$l" != "$d" && exit 0; exit 1'
```
kured runs it as `/usr/bin/nsenter -m/proc/1/ns/mnt -- sh -c '...'` (host mount namespace, argv split with google/shlex; exit 0 = reboot, 1 = no reboot, other = warning + no reboot, missing binary = fatal).

## Dry evaluation on a node (read-only)
Run the script from a node debug pod with `chroot /host sh -c '<script>'`, read the output with `kubectl logs`, then delete the pod (see the debug-pod recipe and the `/var/run` symlink trap in the kured memory note). Results on 2026-12-06 (coder):

| Node | Loaded | On disk | Flag file | Running / newest kernel | Full sentinel | NVIDIA part only |
|---|---|---|---|---|---|---|
| whale | 580.178.04 | 580.196.07 | absent | 6.8.0-149 / 6.8.0-149 | 0 (reboot) | 0 |
| tuna | (no module) | `modinfo` error | absent | 6.8.0-151 / 6.8.0-151 | 1 (no reboot) | 1 |

The "versions match" case cannot be seen live while whale has the mismatch; it was checked locally with stubs for the sysfs file and `modinfo` (match → 1, mismatch → 0, no module → 1, empty sysfs → 1, `modinfo` fails → 1, `modinfo` missing → 1, two lines from `modinfo` → first line used). After whale's next reboot the live result on whale should be 1.

## Reboot-loop risk: initramfs (auditor blocking item, closed)
If whale's initramfs held an older `nvidia.ko`, every boot would load it again, the sentinel would return 0 again, and kured would reboot whale every night. Checked read-only on 2026-12-06 (coder round 2) from a `kubectl debug node/whale` pod (`chroot /host`, pod deleted afterwards):

- Running kernel `6.8.0-149-generic`; loaded `580.178.04`; `modinfo -F version nvidia` = `580.196.07` from `/lib/modules/6.8.0-149-generic/updates/dkms/nvidia.ko`; `dkms status` = `nvidia/580.196.07, 6.8.0-149-generic, x86_64: installed`.
- `/boot/initrd.img-6.8.0-149-generic` was rebuilt on 2026-12-04 06:31, after the DKMS build.
- `lsinitramfs /boot/initrd.img-$(uname -r) | grep -i nvidia` lists **no `nvidia.ko`**: only `etc/modprobe.d/nvidia-graphics-drivers-kms.conf`, `usr/lib/modprobe.d/nvidia-graphics-drivers.conf` and unrelated in-tree modules (`hid-nvidia-shield.ko`, `i2c-nvidia-gpu.ko`, `forcedeth.ko`). The `framebuffer-nvidia` initramfs hook would copy `updates/dkms nvidia` if present, but none was copied.

So after a reboot the module loads from the on-disk DKMS file that `modinfo` reads, and the check returns 1. No once-per-version guard is needed. This result is recorded in the values-file comment. The alert below covers the case where this changes later.

## Reboot-loop alert: `KuredRebootLoop` (#171)
`KuredRebootStuck` (`for: 48h`) cannot see a nightly loop: each reboot restarts the kured pod and resets `kured_reboot_required`. New rule in `kured-gitops/monitoring/kured-alerts.yaml` (deployed by the `kured` ArgoCD app, source path `kured-gitops/monitoring`, rule group `kured`):

```
sum by (node) (changes(node_boot_time_seconds{job="node-exporter"}[3d])) >= 3   # severity warning, no for
```

- `node_boot_time_seconds` carries a `node` label (node-exporter, `job="node-exporter"`), one series per node; the series keeps its pod name across reboots and only changes on a real reboot or a clock step (see the follow-up below). `sum by (node)` merges the series when a node-exporter pod is recreated; a boot that happens during that recreation is not counted. The alert keeps firing for up to 3d after a loop ends.
- Evaluated on 2026-12-06: the expression returns success with no rows; with `>= 0` it returns all 8 nodes with 0 changes (the last reboots were 2026-11-25..28).
- **Caveat:** Prometheus retention is size-capped (`retention.size=40GiB`, blocks at ~39 GB, 22-33 size-based retentions in the last 7d), so it holds only ~4 days of data (oldest sample 2026-12-02 13:00Z, although `retention.time=15d`). The 3d window fits, but only just. If retention shrinks further, the alert undercounts.
- The description points to #171/#133, the `lsinitramfs`/`dkms status` checks, and kured's documented manual lock (`kubectl -n kube-system annotate ds kured weave.works/kured-node-lock='{"nodeID":"manual"}'`, removed with `kubectl -n kube-system annotate ds kured weave.works/kured-node-lock-`) to stop the loop. kured has no `--prometheus-url`, so the alert does not block reboots by itself.

## KuredRebootStuck fix (coder round 3, pre-existing bug)
The daily rollout restart of the kured DaemonSet (`kured-gitops/cronjob/kured-restart-cronjob.yaml`, `0 4 * * *`, #101) gives every node a new kured pod, and the PodMonitor adds a `pod` label, so `kured_reboot_required` starts a new series daily (live: 3 series per node over 2d). The old `kured_reboot_required == 1` with `for: 48h` could therefore never fire. New expression, `for: 48h` kept:

```
max by (node) (max_over_time(kured_reboot_required[15m])) == 1
```

Checked live 2026-12-06 (read-only, `https://prometheus.verticon.com/api/v1/query`): `== 1` returns success with no rows (no node flagged); `>= 0` returns 8 rows, one per node, all 0. Side effect: if a node in a loop comes back and is flagged again within 15 min, the timer keeps running, so `KuredRebootStuck` may also fire after 48h of a loop; `KuredRebootLoop` does not rely on that.

## Test
New chainsaw suite `tests/kured/` (`just test-suite kured`):
1. DaemonSet `kured` ready on all 8 nodes.
2. The rendered `--reboot-sentinel-command` contains all three conditions and the fail-safe fragments `test -n "$l" || exit 1` and `test -n "$d" && test "$l" != "$d" && exit 0; exit 1'` (the trailing quote anchors it as the last clause), so dropping the non-GPU guard fails the test. It is a static check; it does not evaluate the command, whose result on whale depends on live driver state.
3. Prometheus has loaded rule group `kured` with `KuredRebootStuck` and `KuredRebootLoop`, both healthy, and the `KuredRebootLoop` expression (threshold lowered to `>= 0`) returns a row for each of the 8 nodes.

Steps 2 and 3 fail until the change is pushed and ArgoCD syncs.

### Results 2026-12-06 (coder round 2, before push)
- `helm template` (chart kured 5.12.0, no repo add): renders the command above unchanged; the output parses as YAML; both new needles match the rendered arg.
- `kubectl apply --dry-run=server -f kured-gitops/monitoring/kured-alerts.yaml`: PodMonitor and PrometheusRule accepted. promtool is not installed; the expression was checked live instead.
- `just lint-yaml`: 231 files, 0 duplicate keys, 0 parse errors. `just lint-secrets`: no leaks.
- `just test-suite kured`: step 1 PASS; step 2 FAIL as expected (live DaemonSet still has the old command: the flag-file and kernel needles PASS, the 4 NVIDIA needles are missing). Chainsaw stops there, so step 3 was run on its own: `KuredRebootStuck` PASS (health ok), `KuredRebootLoop` not loaded (expected before sync), expression check PASS (8 nodes).

## Status
- [x] coder — 2026-12-06, uncommitted: `kured-gitops/helm/kured-values.yaml`, `tests/kured/chainsaw-test.yaml`, this plan
- [x] reviewer + auditor (round 1)
- [x] coder round 2 — 2026-12-06, uncommitted: initramfs check (no `nvidia.ko`, blocking item closed), `KuredRebootLoop` alert in `kured-gitops/monitoring/kured-alerts.yaml`, test needles for the fail-safe guards and the rules step, DKMS-failure note in the values comment
- [x] reviewer + auditor (round 2) — no blocking items; N1-N4 fixed in coder round 3
- [x] documenter — 2026-12-06, uncommitted (CLAUDE.md: kured entry and the `just test-suite` list gains `kured`; kured README; memory note; also `docs/kured.html`, `docs/notifications.html`, `scripts/cluster.nu` comment, gpu-operator values comment)
- [x] coder round 3 — 2026-12-06, uncommitted: `KuredRebootStuck` expression fixed (per-node, 15m bridge), comment/doc wording (series merge, clock step, `for` timer), lock-removal command in the runbook, 3d-tail note in the `KuredRebootLoop` description, clock-step follow-up below
- [x] reviewer + auditor (round 3) — skipped, 2026-12-06: the round-3 changes are non-blocking comment, runbook and alert-expression fixes, verified live by the coder
- [x] release Phase 1 (commit) — `c308b5a` (local, not pushed)
- [x] release Phase 2, pre-reboot (2026-12-06, pushed by the user; `d36f42a` on origin, local main equal). Results (UTC):
  - ArgoCD `kured` Synced/Healthy at `d36f42a`, no conditions, after a hard refresh. The DaemonSet is `kube-system/kured` (not a `kured` namespace). Rolled out 8/8 ready at 02:29.
  - Live `--reboot-sentinel-command` contains the NVIDIA clause (grep count 1).
  - `just test-suite kured`: PASS 1/1, all three steps DONE (kured-daemonset-ready, sentinel-command-has-all-conditions, kured-alert-rules-loaded).
  - Rules: `KuredRebootStuck` health=ok and `KuredRebootLoop` health=ok. `max by (node) (max_over_time(kured_reboot_required[15m])) >= 0` returns 8 rows.
  - Flagged: whale `kured_reboot_required`=1 (expected). carp, gold, mullet, puffer, squid, trout, tuna all 0. No non-GPU node was flagged.
  - `just pods-unhealthy`: vllm engine `vllm-qwen25-7b-deployment-vllm-7bbdf54d59-s4m2h` in CrashLoopBackOff (the known NVML mismatch, expected until whale reboots). Also a `freshrss-streams-8h74j-create-pr` pod in argo-workflows, from a new CI run; not investigated here.
- [x] release Phase 2, post-reboot (2026-12-07, checked by the orchestrator's task m-kshaxv3d-9b027d57bd3c8f6a):
  - whale rebooted at 2026-12-07 07:31:07 UTC (02:31 EST, inside the window); whale is schedulable (`unschedulable` empty).
  - Loaded NVIDIA module (`/proc/driver/nvidia/version` via a debug pod, deleted afterwards): 580.196.07.
  - `kured_reboot_required` = 0 on all eight nodes.
  - `changes(node_boot_time_seconds{node="whale"}[1d])` = 1 (no clock-step double count).
  - No Kured alert firing or pending. `just test-suite kured` PASS 1/1 (run before this record, from the post-reboot task).
  - vLLM engine Ready with 0 restarts; see the #167 plan for the vLLM results.
- [x] follow-up after whale's next reboot (2026-12-07): `changes(node_boot_time_seconds{node="whale"}[1d])` = 1 (no clock-step double count) (2 means a clock step double-counts; switch to `sum by (node) (resets((node_time_seconds - node_boot_time_seconds)[3d:5m]))`, see Notes)

## Notes
- **Follow-up after whale's next reboot:** `changes(node_boot_time_seconds{node="whale"}[1d])` must be 1. If it is 2, a clock step (NTP correcting the clock after boot shifts `node_boot_time_seconds`) double-counts, and `KuredRebootLoop` should switch to the step-insensitive variant `sum by (node) (resets((node_time_seconds - node_boot_time_seconds)[3d:5m]))`.
- Whale had no `/run/reboot-required` at the 2026-12-06 evaluation (the kured metric agrees: whale reboot_required=No, uptime 8d 18h), so whale is not queued for tonight's window under the current config. Once this change syncs, the NVIDIA check flags whale within one `period` (1h) and kured reboots it in the next 02:00–06:00 window.
- Holding the NVIDIA packages on whale is out of scope (dotfiles repo).
