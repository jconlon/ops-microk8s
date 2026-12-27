# PostgreSQL Backup Configuration

This directory contains the configuration for automated PostgreSQL backups using CloudNativePG and internal Ceph S3 (RGW).

## Overview

- **Backup Method**: Barman with internal Ceph S3 object storage
- **S3 Endpoint**: `http://rook-ceph-rgw-rook-ceph-rgw.rook-ceph.svc:80` (in-cluster)
- **S3 Bucket**: `postgresql-backups` (on Ceph RGW)
- **Destination Path**: `s3://postgresql-backups/production/`
- **Schedule**: Daily at 08:00 UTC (3 AM EST, 4 AM EDT)
- **Retention**: 30 days
- **Compression**: gzip for both WAL and data
- **Target**: Primary instance

## Credentials

S3 credentials are stored in Google Secret Manager and created as a Kubernetes secret
out-of-band via teller (not managed by ArgoCD).

Secret name: `ceph-s3-credentials` in `postgresql-system` namespace.

To recreate the secret (from `ops-microk8s` root directory):

```bash
teller run --config teller/.teller-postgresql.yml -- bash -c 'kubectl create secret generic ceph-s3-credentials \
  --namespace postgresql-system \
  --from-literal=ACCESS_KEY_ID="$ACCESS_KEY_ID" \
  --from-literal=ACCESS_SECRET_KEY="$ACCESS_SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -'
```

Google Secret Manager keys:
- `access-key-ceph-lab` → `ACCESS_KEY_ID`
- `secret-key-ceph-lab` → `ACCESS_SECRET_KEY`

## ArgoCD

This directory is managed by the `postgresql-backup` ArgoCD application with `prune: false`
so the teller-managed `ceph-s3-credentials` secret is not deleted on sync.

## Verification

### Check Backup Status

```bash
# Cluster backup summary
kubectl cnpg status production-postgresql -n postgresql-system

# List all backups
kubectl get backups -n postgresql-system

# Check ScheduledBackup status
kubectl get scheduledbackup production-postgresql-daily-backup -n postgresql-system
```

### Trigger Manual Backup

```bash
kubectl cnpg backup production-postgresql -n postgresql-system
```

### Verify S3 Contents

```bash
cd ~/dotfiles
devbox run -- just rclone lsf ceph:postgresql-backups/production/production-postgresql/base/   # base backups
devbox run -- just rclone lsf ceph:postgresql-backups/production/production-postgresql/wals/   # WAL folders
devbox run -- just rclone size ceph:postgresql-backups
```

## Restore Procedure

Create a new cluster from backup. The name of the external cluster is also the folder that CloudNativePG reads under the destination path, so it must be `production-postgresql`, the name of the live cluster:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: restored-cluster
  namespace: postgresql-system
spec:
  instances: 3
  imageName: ghcr.io/cloudnative-pg/postgresql:17.5  # same major version as the live cluster
  bootstrap:
    recovery:
      source: production-postgresql
  storage:
    size: 120Gi
    storageClass: rook-ceph-block
  externalClusters:
    - name: production-postgresql
      barmanObjectStore:
        destinationPath: "s3://postgresql-backups/production/"
        endpointURL: "http://rook-ceph-rgw-rook-ceph-rgw.rook-ceph.svc:80"
        s3Credentials:
          accessKeyId:
            name: ceph-s3-credentials
            key: ACCESS_KEY_ID
          secretAccessKey:
            name: ceph-s3-credentials
            key: ACCESS_SECRET_KEY
```

The example has no `backup` section, so the new cluster only reads from the bucket and archives no WAL of its own. If you add one, give its `barmanObjectStore` a different `destinationPath` or `serverName`, so that it never shares a folder with the live cluster's backups.

## Files

- `scheduled-backup.yaml` — Daily backup schedule (08:00 UTC = 3 AM EST / 4 AM EDT, with immediate trigger on creation)
- `../cluster/production-postgresql-cluster.yaml` — Cluster with barmanObjectStore configuration

## Troubleshooting

### WAL Archiving Not Working

```bash
# Check cluster status
kubectl cnpg status production-postgresql -n postgresql-system

# Check pod logs
kubectl logs -n postgresql-system production-postgresql-1 -c postgres | grep archive
```

### Backup Fails

- Verify `ceph-s3-credentials` secret exists in `postgresql-system`
- Verify bucket exists: `cd ~/dotfiles && devbox run -- just rclone lsf ceph:postgresql-backups`
- Check Ceph RGW service is reachable from postgresql pods

## References

- [CloudNativePG Backup Documentation](https://cloudnative-pg.io/documentation/current/backup/)
- [Rook/Ceph Object Storage](../../rook-ceph/object-storage/)
