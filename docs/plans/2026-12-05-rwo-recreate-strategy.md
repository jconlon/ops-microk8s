# 2026-12-05 — RWO rollout deadlock: pgadmin to Recreate, Harbor jobservice to the DB logger (issues #161, #162)

Issues: https://github.com/jconlon/ops-microk8s/issues/161, https://github.com/jconlon/ops-microk8s/issues/162

## Goal

Single-replica Deployments must not mount a ReadWriteOnce PVC under the RollingUpdate strategy. If they do, a rollout deadlocks: the new pod hangs on Multi-Attach while the old pod still holds the volume (Grafana, fixed in dadb1f7). Two Deployments remain:

- `postgresql-system/pgadmin` (PVC `pgadmin-data`) → `strategy.type: Recreate`, as for Grafana.
- `harbor/harbor-jobservice` (PVC `harbor-jobservice`, job logs) → remove the PVC instead (user decision, option B of #162). `harbor-values.yaml` had `jobservice:` twice. YAML keeps the last duplicate key, so `jobLoggers: [database]` was silently ignored and the chart used the FILE logger on the PVC. With the two blocks merged, jobservice logs to the Harbor DB, the chart renders no PVC (`emptyDir` for `job-logs`), and Harbor keeps the chart-default RollingUpdate. The registry keeps zero-downtime rollouts, and no manual strategy patch is needed.
- Duplicate-key lint (#162 asks for it either way): `ops lint yaml` / `just lint-yaml` (`scripts/lint.nu`) fails on any duplicate mapping key in a repo YAML file, so a silently ignored block like Harbor's first `jobservice:` cannot come back.

## Acceptance criteria

- pgadmin `spec.strategy` is `{"type":"Recreate"}` (no rollingUpdate) after sync.
- The live ConfigMap `harbor/harbor-jobservice` has `job_loggers` = `DB`; Deployment `harbor-jobservice` mounts `job-logs` as `emptyDir`; PVC `harbor/harbor-jobservice` is gone.
- `harbor-values.yaml` has no duplicate keys: `just lint-yaml` exits 0 on the working tree (227 files, 0 skipped) and exits 1 on HEAD's `harbor-values.yaml`, printing `harbor-values.yaml:96:jobservice`.
- `just test-suite cluster` passes, including Test `cluster-no-rollingupdate-with-rwo-pvc`.
- Apps `harbor` and `pgadmin` are Synced/Healthy; a GC or replication job log can be opened in the Harbor UI.

## Status

- [x] coder — `postgresql-gitops/pgadmin/deployment.yaml` (`strategy.type: Recreate`); `harbor-gitops/helm/harbor-values.yaml` (one merged `jobservice:` block with `jobLoggers: [database]`, no strategy change); `tests/cluster/chainsaw-test.yaml` (new Test `cluster-no-rollingupdate-with-rwo-pvc`, which fails until both apps sync); duplicate-key lint `scripts/lint.nu` (`ops lint yaml`, sourced in `ops`), `just lint-yaml`, `scripts/README.md`
- [x] reviewer + auditor (two rounds, no blocking findings; final non-blocking fixes applied)
- [x] documenter — not needed (no user-facing docs changed beyond scripts/README.md)
- [x] release Phase 1 (commit)
- [x] user gate → release Phase 2 (push + verify), 2026-12-05. Results:
  - Push: `dadb1f7..29da87a` (`29da87a` only; `b39a57e` #160 stays local, unpushed). A hard refresh of `harbor` and
    `pgadmin` was needed before they picked up `29da87a`. Both then reached Synced/Healthy at `29da87a`. No forced
    sync and no manual prune.
  - Harbor: ConfigMap `harbor-jobservice` `job_loggers` is `DB`. Deployment volume `job-logs` is `emptyDir`. The new
    jobservice pod `harbor-jobservice-86d85c5fb5-nccfq` is 1/1 Running with no Multi-Attach event. PVC
    `harbor/harbor-jobservice` was pruned by the sync, so the fallback delete was not needed.
  - pgadmin: `spec.strategy` is `{"type":"Recreate"}`.
  - PV / RBD cleanup: the guard printed exactly `Released harbor/harbor-jobservice`. The reclaim-policy patch was
    denied by the auto-mode classifier, so the user ran it by hand:
    `kubectl patch pv pvc-8d9c63fa-d836-48f6-b757-f5e1f537aae4 -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'`.
    Afterwards the PV is NotFound, no `csi-vol-5b3be6fd` image remains, `rbd ls replicapool` went 55 → 54, and the
    trash is empty (it was empty before).
  - Tests: `just test-suite cluster` passes 2/2 (includes `cluster-no-rollingupdate-with-rwo-pvc`).
    `just test-suite harbor` passes 1/1. `just lint-yaml`: 228 files, 0 duplicate keys, 0 parse errors.
    `just pods-unhealthy`: no unhealthy pods.
  - Pending user check: open a GC or replication job log in the Harbor UI (Administration → Clean Up → GC Now) and
    confirm it is read from the DB. Not triggered by the agent.

## Release notes (Phase 2)

### Harbor (app `harbor`, automated `prune: true`, ServerSideApply)

- **What the sync does.** It updates ConfigMap `harbor-jobservice` (`job_loggers` FILE → DB) and Deployment `harbor-jobservice` (`job-logs` changes from the PVC to `emptyDir`; `checksum/configmap` changes). It also prunes PVC `harbor/harbor-jobservice`, because the chart no longer renders it. Nothing else changes; the `harbor-registry` strategy and pod template stay the same.
- **The prune does happen.** The live PVC has `helm.sh/resource-policy: keep`, set from chart `persistence.resourcePolicy: keep`. Argo CD (live v3.5.1) treats that annotation like `Delete=false`, which only protects resources when the Application is **deleted**. A prune is stopped only by `argocd.argoproj.io/sync-options: Prune=false`. Sources: Argo CD docs, `operator-manual/upgrading/2.6-2.7.md` ("Support of helm.sh/resource-policy annotation"), and `user-guide/sync-options.md` ("No Prune Resources", "Resource Deletion"). This is accepted: the old job-log history on the PVC (14-day sweeper) is lost.
- **No Multi-Attach and no hang.** The new jobservice pod has no PVC, so RollingUpdate works (maxSurge 1, maxUnavailable 0): the new pod becomes Ready, then the old pod stops, so jobservice has no downtime. A job running on the old pod when it stops may be interrupted. Until the old pod is gone, the `kubernetes.io/pvc-protection` finalizer keeps the pruned PVC in `Terminating`; it then deletes on its own. The prune cannot get stuck unless the old pod fails to terminate.
- **Fallback if the prune did not happen.** If, after the sync has finished, `kubectl get pvc -n harbor` still lists `harbor-jobservice` (and it is not just `Terminating` while the old jobservice pod stops), delete it by hand — the new jobservice pod no longer uses it: `kubectl delete pvc harbor-jobservice -n harbor`. Then follow the PV cleanup steps below.
- **Manual cleanup needed.** The PV `pvc-8d9c63fa-d836-48f6-b757-f5e1f537aae4` (RBD image `replicapool/csi-vol-5b3be6fd-77f7-42dd-bd70-6b716528d79b`, 1 Gi) has `reclaimPolicy: Retain`, as does StorageClass `rook-ceph-block`. After the PVC is deleted, the PV stays `Released`. Deleting the PV object alone would leave an orphan RBD image in Ceph. Do **not** patch before the push: the PV is still Bound and in use. Steps:
  1. **Before:** record the RBD image count and the trash, so you can confirm that only this one image goes away:
     `kubectl exec -n rook-ceph deploy/rook-ceph-tools -- rbd ls replicapool | wc -l`
     `kubectl exec -n rook-ceph deploy/rook-ceph-tools -- rbd trash ls replicapool`
  2. **Guard:** run
     `kubectl get pv pvc-8d9c63fa-d836-48f6-b757-f5e1f537aae4 -o jsonpath='{.status.phase} {.spec.claimRef.namespace}/{.spec.claimRef.name}'`
     Continue **only** if it prints exactly `Released harbor/harbor-jobservice`. Anything else (`Bound`, a different claim, NotFound) → stop and investigate; do not patch.
  3. **Patch:** `kubectl patch pv pvc-8d9c63fa-d836-48f6-b757-f5e1f537aae4 -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'`
     The Ceph CSI provisioner then deletes the RBD image and the PV.
  4. **After:** `kubectl get pv pvc-8d9c63fa-d836-48f6-b757-f5e1f537aae4` returns NotFound; `kubectl exec -n rook-ceph deploy/rook-ceph-tools -- rbd ls replicapool | grep csi-vol-5b3be6fd` prints nothing; the `rbd ls replicapool | wc -l` count is exactly one lower than before; and `rbd trash ls replicapool` differs from before at most by `csi-vol-5b3be6fd-77f7-42dd-bd70-6b716528d79b` (if CSI moved it to trash). Any other image missing from `rbd ls` or new in the trash → stop and investigate.
- **Verify.**
  - `kubectl get cm harbor-jobservice -n harbor -o jsonpath='{.data.config\.yml}' | grep -A3 job_loggers` shows `name: "DB"`.
  - `kubectl get deploy harbor-jobservice -n harbor -o jsonpath='{.spec.template.spec.volumes[?(@.name=="job-logs")]}'` shows `emptyDir`.
  - `kubectl get pvc -n harbor` no longer lists `harbor-jobservice` (if it does, see the fallback above).
  - In the Harbor UI (https://registry.verticon.com), go to Administration → Clean Up and click **GC Now** (or run a replication). Then open that job's log; it is now read from the DB.

### pgAdmin (app `pgadmin`, client-side apply)

- Nothing extra to do. Deployment `strategy` uses the retainKeys patch strategy, so the apply also removes `rollingUpdate`. A server dry-run gave `{"type":"Recreate"}` with an unchanged pod template, so no pods roll.

### After both syncs

- `just test-suite cluster` passes. Before the sync, the check flags exactly `harbor/harbor-jobservice` and `postgresql-system/pgadmin`.
