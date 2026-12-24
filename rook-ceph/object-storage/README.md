# Ceph Object Storage (RGW) - GitOps Configuration

This directory contains the Rook/Ceph Object Storage (RADOS Gateway) configuration managed via ArgoCD.

## Architecture

- **Storage Strategy**: Erasure Coding 2+2 (2 data chunks + 2 coding chunks)
- **Raw Capacity**: 16TB (4x 4TB drives at /dev/sdc on gold, squid, puffer, carp)
- **Usable Capacity**: ~8TB (50% efficiency)
- **Failure Tolerance**: Can lose 2 OSDs without data loss
- **RGW Instances**: 2 (HA with load balancing)
- **S3 Endpoint**: https://s3.verticon.com (kgateway); in-cluster `http://rook-ceph-rgw-rook-ceph-rgw.rook-ceph.svc:80`

## Files

```
object-storage/
├── ceph-object-store.yaml       # CephObjectStore CRD (EC 2+2 configuration)
├── rgw-service.yaml              # ClusterIP service, backend of the s3.verticon.com HTTPRoute
├── postgresql-user.yaml          # S3 user for PostgreSQL backups (500GB quota)
├── app-user.yaml                 # S3 user for application backups (1TB quota)
└── README.md                     # This file
```

## Prerequisites

1. ✅ Rook/Ceph operator installed and running (managed by ArgoCD)
2. ✅ Ceph cluster healthy (HEALTH_OK)
3. ✅ 4 clean drives at /dev/sdc on gold, squid, puffer, carp
4. ✅ kgateway running, with the `s3.verticon.com` HTTPRoute
5. ✅ ArgoCD installed and managing cluster

## Deployment (GitOps)

### Via ArgoCD

```bash
# Apply the ArgoCD Application
kubectl apply -f argoCD-apps/rook-ceph-apps/ceph-object-storage-app.yaml

# Wait for sync
devbox run -- argocd app sync ceph-object-storage

# Monitor deployment
devbox run -- argocd app get ceph-object-storage
kubectl get pods -n rook-ceph -l app=rook-ceph-rgw -w
```

## Verification

### Check RGW Pods

```bash
# Should see 2 RGW pods running
kubectl get pods -n rook-ceph -l app=rook-ceph-rgw

# Expected output:
# NAME                                     READY   STATUS    RESTARTS   AGE
# rook-ceph-rgw-rook-ceph-rgw-a-xxxxx     2/2     Running   0          2m
# rook-ceph-rgw-rook-ceph-rgw-b-xxxxx     2/2     Running   0          2m
```

### Check the Service

```bash
# ClusterIP, with no external IP (#157)
kubectl get svc rook-ceph-rgw-external -n rook-ceph

# Expected output:
# NAME                     TYPE        EXTERNAL-IP   PORT(S)
# rook-ceph-rgw-external   ClusterIP   <none>        80/TCP
```

### Test S3 Endpoint

```bash
# Should return XML (means RGW is responding)
curl https://s3.verticon.com
```

## Accessing S3 Credentials

After deployment, Rook creates one Secret per `CephObjectStoreUser` in `rook-ceph`, named `rook-ceph-object-user-rook-ceph-rgw-<user>` (keys `AccessKey`, `SecretKey`, `Endpoint`). List them by name only:

```bash
kubectl get secret -n rook-ceph -o name | grep rook-ceph-object-user
```

| User | Secret |
|---|---|
| `postgresql-backup-user` | `rook-ceph-object-user-rook-ceph-rgw-postgresql-backup-user` |
| `app-backup-user` | `rook-ceph-object-user-rook-ceph-rgw-app-backup-user` |

Never print the keys. To use them outside the cluster, pipe them straight into Google Secret Manager and read them back through teller (example for `app-backup-user`; see the #190 runbook in `docs/plans/2026-12-21-restic-consolidation.md`):

```bash
S=rook-ceph-object-user-rook-ceph-rgw-app-backup-user
kubectl get secret "$S" -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d \
  | gcloud secrets create access-key-ceph-app-backup --replication-policy=automatic --data-file=-
kubectl get secret "$S" -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d \
  | gcloud secrets create secret-key-ceph-app-backup --replication-policy=automatic --data-file=-
```

The `postgresql-backup-user` keys are already in GSM (`access-key-ceph-lab`, `secret-key-ceph-lab`). In-cluster consumers mount the Secret instead.

## Using MinIO Client (mc)

> **Use rclone instead.** `mc` is no longer maintained and is being retired (#196). See `docs/object-storage-design.html` (`just object-storage-docs`) for rclone access, the buckets and their quotas. The `mc` commands below are kept until the retirement is finished.

The MinIO client (`mc`) provides a modern, user-friendly CLI for S3-compatible storage.

### Installation

**On Ubuntu/Debian:**
```bash
# Download MinIO client
wget https://dl.min.io/client/mc/release/linux-amd64/mc
chmod +x mc
sudo mv mc /usr/local/bin/

# Verify installation
mc --version
```

**On macOS:**
```bash
brew install minio/stable/mc
```

**On Windows:**
```powershell
# Download from https://dl.min.io/client/mc/release/windows-amd64/mc.exe
# Add to PATH
```

### Configuration

Keys never go on a command line (argv is visible in `ps` and lands in shell history). Give `mc` the alias through the env-only `MC_HOST_<alias>` variable, built inside `bash -c` under teller from the GSM copies of the keys (see "Accessing S3 Credentials" above). Example with the `postgresql-backup-user` keys (`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` from `access-key-ceph-lab`/`secret-key-ceph-lab`):

```bash
teller run --config ~/dotfiles/restic/restic/.teller-restic-ceph.yml -- bash -c '
  export MC_HOST_ceph="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
  mc ls ceph'
```

Rook's generated keys are alphanumeric, so they need no URL encoding. The devbox shell sets `MC_HOST_ceph=https://s3.verticon.com` without keys (see `devbox.json`), which gives anonymous access only; for authenticated access use the teller form above, which overrides it for that one process.

No persistent alias: `mc alias set` would store both keys in plain text in `~/.mc/config.json`, and `cat ~/.mc/config.json` or `mc alias export` would print them. List aliases without their keys:

```bash
mc alias list --json | jq -c 'del(.accessKey, .secretKey)'
```

To run several commands, start a subshell under teller, so the keys never reach your interactive shell:

```bash
teller run --config ~/dotfiles/restic/restic/.teller-restic-ceph.yml -- bash
export MC_HOST_ceph="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
# ... commands below ..., then `exit`
```

Inside the subshell, `env` and plain `mc alias list` print the keys. Use the filtered `mc alias list --json | jq -c 'del(.accessKey, .secretKey)'` form above instead.

This teller config supplies the backup user's S3 keys (`postgresql-backup-user`, the same pair the restic and PostgreSQL backups use), and also `RESTIC_REPOSITORY` and `RESTIC_PASSWORD`. A mistake in the subshell can therefore destroy real backups: check the bucket name before `mc rm`, `mc rb --force` or `mc mirror --remove`, and `exit` the subshell when done. For a permanent job, use a separate `CephObjectStoreUser` and a teller config that holds only its two keys.

### Basic Operations

The commands below run inside that subshell (authenticated `ceph` alias, see [Configuration](#configuration)).

#### List Buckets

```bash
# List all buckets
mc ls ceph

# List with details (size, date)
mc ls ceph --summarize
```

#### Create Bucket

```bash
# Create a new bucket
mc mb ceph/my-bucket

# Create with region (optional, for compatibility)
mc mb ceph/my-bucket --region=us-east-1
```

#### Upload Files

```bash
# Upload single file
mc cp file.txt ceph/my-bucket/

# Upload directory (recursive)
mc cp --recursive ./backup-data/ ceph/my-bucket/backup/

# Upload a large file (progress is shown by default; --quiet turns it off)
mc cp large-file.tar.gz ceph/my-bucket/

# Upload multiple files with wildcard
mc cp *.jpg ceph/my-bucket/photos/
```

#### Download Files

```bash
# Download single file
mc cp ceph/my-bucket/file.txt ./

# Download directory (recursive)
mc cp --recursive ceph/my-bucket/backup/ ./restored-backup/
```

#### List Objects

```bash
# List objects in bucket
mc ls ceph/my-bucket

# List recursively
mc ls --recursive ceph/my-bucket

# List with totals (object count and size)
mc ls ceph/my-bucket --summarize

# List with full details
mc ls ceph/my-bucket --recursive --versions
```

#### Delete Objects

```bash
# Delete single object
mc rm ceph/my-bucket/file.txt

# Delete directory (recursive; --force is required and there is no prompt)
# Add --dry-run first to preview what would be deleted
mc rm --recursive --force ceph/my-bucket/old-backups/

# Delete bucket (must be empty)
mc rb ceph/my-bucket

# Force delete bucket with contents
mc rb --force ceph/my-bucket
```

#### Copy Between Buckets

```bash
# Copy within same RGW
mc cp ceph/source-bucket/file.txt ceph/dest-bucket/

# Mirror directory (sync); --overwrite replaces changed objects (see Scheduled Backup)
mc mirror --overwrite ceph/source-bucket/ ceph/dest-bucket/

# Copy from/to local filesystem
mc cp ./local-file.txt ceph/my-bucket/
```

#### Get Object Metadata

```bash
# Show file info
mc stat ceph/my-bucket/file.txt

# Show file hash
mc cat ceph/my-bucket/file.txt | md5sum
```

### Advanced Operations

Run these inside the authenticated subshell from [Configuration](#configuration).

#### Bucket Policies

```bash
# Get bucket policy
mc anonymous get ceph/my-bucket

# Set bucket to public read
mc anonymous set download ceph/my-bucket

# Set bucket to public read-write. WARNING: anyone who can reach
# https://s3.verticon.com (the LAN) can then read AND write it without keys
mc anonymous set public ceph/my-bucket

# Set bucket to private
mc anonymous set private ceph/my-bucket

# Custom policy (JSON)
cat > policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {"AWS": "*"},
      "Action": "s3:GetObject",
      "Resource": "arn:aws:s3:::my-bucket/public/*"
    }
  ]
}
EOF
mc anonymous set-json policy.json ceph/my-bucket
```

#### Object Versioning

```bash
# Enable versioning
mc version enable ceph/my-bucket

# Check versioning status
mc version info ceph/my-bucket

# List versions
mc ls --versions ceph/my-bucket

# Suspend versioning
mc version suspend ceph/my-bucket
```

#### Find Files

```bash
# Find files by name
mc find ceph/my-bucket --name "*.jpg"

# Find files by size
mc find ceph/my-bucket --larger 100MB

# Find files older than 30 days
mc find ceph/my-bucket --older-than 30d

# Find and delete
mc find ceph/my-bucket --name "*.tmp" --exec "mc rm {}"
```

#### Monitoring and Watch

```bash
# Watch bucket events
mc watch ceph/my-bucket

# Watch with events (put, get, delete)
mc watch ceph/my-bucket --events put,get,delete

# Monitor disk usage
mc du ceph/my-bucket

# Continuous monitoring
watch -n 10 mc du --depth 2 ceph/my-bucket
```

### Backup and Sync Workflows

Run these inside the authenticated subshell from [Configuration](#configuration).

#### Backup Local Directory to RGW

```bash
# One-time backup
mc cp --recursive /home/user/documents/ ceph/backups/documents/

# Sync (mirror) with deletion. WARNING: deletes everything in the target that is
# not in the source, so an empty or unmounted source folder wipes the backup.
# Preview with --dry-run
mc mirror --overwrite --remove /home/user/documents/ ceph/backups/documents/

# Sync without deletion. Without --overwrite, mirror skips files that already
# exist in the bucket and changed ("Overwrite not allowed") and still exits 0
mc mirror --overwrite /home/user/documents/ ceph/backups/documents/
```

#### Scheduled Backup

Use a systemd user timer, not cron with a persistent alias. The keys come from teller at each run. Put the command in a script, because systemd would expand `${AWS_ACCESS_KEY_ID}` itself (to an empty string) if it were in `ExecStart`.

`~/.local/bin/documents-backup.sh` (`chmod +x`):

```bash
#!/bin/bash
# Run under teller, which sets the two AWS_* variables
set -euo pipefail
export MC_HOST_ceph="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
exec mc mirror --overwrite /home/user/documents/ ceph/backups/documents/
```

Keep `--remove` out of unattended jobs: if the source folder is empty (for example, a disk that is not mounted), `mirror --remove` deletes the backup copy at the next run.

`--overwrite` is needed for edited files to reach the bucket: without it, mirror uploads only new files, prints "Overwrite not allowed" for changed ones and still exits 0, so the service reports success. With it, the bucket holds only the latest copy of each file: a damaged or wrongly changed source file replaces the good copy at the next run. To be able to undo a bad overwrite, turn on [versioning](#object-versioning) for the bucket (it applies to the whole bucket) with a lifecycle rule that expires old versions, so they do not pile up:

```bash
mc version enable ceph/backups
mc ilm rule add --noncurrent-expire-days 30 ceph/backups   # keep replaced versions 30 days
```

`mc mirror` decides what changed from size and modification time, not content: a file is replaced when its size differs or it is newer than the copy in the target. An edit that keeps the size and leaves the file with an older timestamp (for example, a tool that restores the original mtime) is not picked up.

`~/.config/systemd/user/documents-backup.service` (`devbox run` puts `teller` on the PATH):

```ini
[Unit]
Description=Back up documents to Ceph RGW

[Service]
Type=oneshot
ExecStart=/usr/local/bin/devbox run --config %h/git/ops-microk8s -- teller run --config %h/dotfiles/restic/restic/.teller-restic-ceph.yml -- %h/.local/bin/documents-backup.sh
```

`~/.config/systemd/user/documents-backup.timer`:

```ini
[Unit]
Description=Daily documents backup to Ceph RGW

[Timer]
OnCalendar=*-*-* 02:00:00
Persistent=true

[Install]
WantedBy=timers.target
```

```bash
systemctl --user daemon-reload
systemctl --user enable --now documents-backup.timer
journalctl --user -u documents-backup.service   # check a run
```

User timers run only while you are logged in, unless lingering is on (`loginctl enable-linger`). For units kept in this repo, see `scripts/systemd/` (`music-sync` and `pictures-sync` still use a persistent alias; do not copy that part).

#### Restore from RGW

```bash
# Restore specific file
mc cp ceph/backups/documents/important.txt /home/user/restored/

# Restore entire directory
mc mirror ceph/backups/documents/ /home/user/restored-documents/

# Restore with verification (mc diff compares names and sizes, not contents;
# no output means no differences)
mc mirror ceph/backups/documents/ /home/user/restored-documents/
mc diff ceph/backups/documents/ /home/user/restored-documents/
```

#### Database Backup Example

```bash
#!/bin/bash
# Backup PostgreSQL to RGW using mc

BACKUP_DATE=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE="postgres_backup_${BACKUP_DATE}.sql.gz"

# Create backup
pg_dump mydatabase | gzip > /tmp/${BACKUP_FILE}

# Upload to RGW
mc cp /tmp/${BACKUP_FILE} ceph/database-backups/

# Cleanup local
rm /tmp/${BACKUP_FILE}

# Keep only last 30 days of backups
mc find ceph/database-backups --older-than 30d --exec "mc rm {}"
```

### Performance Tuning

Run these inside the authenticated subshell from [Configuration](#configuration).

```bash
# Limit bandwidth
mc cp --limit-upload 10MB large-file.tar.gz ceph/my-bucket/

# Disable multipart for small files (< 5MB)
mc cp --disable-multipart small-file.txt ceph/my-bucket/
```

### Integration with Scripts

The scripts contain no keys: `mc` inherits `MC_HOST_ceph` from the environment. Start them from the authenticated subshell in [Configuration](#configuration).

**Python Example:**

```python
#!/usr/bin/env python3
import subprocess
import json

def mc_command(args):
    """Run mc command and return output"""
    result = subprocess.run(['mc'] + args, capture_output=True, text=True)
    return result.stdout.strip()

# List buckets
buckets = mc_command(['ls', 'ceph']).split('\n')
for bucket in buckets:
    print(f"Bucket: {bucket}")

# Upload file
mc_command(['cp', 'myfile.txt', 'ceph/my-bucket/'])

# Get bucket size
size = mc_command(['du', 'ceph/my-bucket'])
print(f"Bucket size: {size}")
```

**Bash Example:** `--remove` has the empty-source risk, and `--overwrite` the latest-copy-only risk, described under [Scheduled Backup](#scheduled-backup), and the age cleanup also deletes objects uploaded more than 90 days ago even if the source file is unchanged, so the next mirror uploads them again.

```bash
#!/bin/bash
# Automated backup script with mc

# Configuration
SOURCE_DIR="/data/to/backup"
BUCKET="ceph/backups"
RETENTION_DAYS=90

# Perform backup
echo "Starting backup at $(date)"
mc mirror --overwrite --remove "${SOURCE_DIR}" "${BUCKET}"

# Cleanup old backups
echo "Cleaning up backups older than ${RETENTION_DAYS} days"
mc find "${BUCKET}" --older-than "${RETENTION_DAYS}d" --exec "mc rm {}"

# Send notification with the backup size
mc du "${BUCKET}" | mail -s "Backup completed" admin@example.com
```

## Using AWS CLI

If AWS CLI is preferred over MinIO client:

Do not use `aws configure set aws_secret_access_key <SecretKey>`: it puts the key on the command line (shell history, `ps`) and stores it in plain text in `~/.aws/credentials`. The AWS CLI reads `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` from the environment (ahead of the config files) and the endpoint from `AWS_ENDPOINT_URL`, so run it under teller, which sets the keys from GSM for that one process:

```bash
# One command
teller run --config ~/dotfiles/restic/restic/.teller-restic-ceph.yml -- \
  env AWS_ENDPOINT_URL=https://s3.verticon.com AWS_DEFAULT_REGION=us-east-1 aws s3 ls

# Several commands: a subshell, so the keys never reach your interactive shell
teller run --config ~/dotfiles/restic/restic/.teller-restic-ceph.yml -- bash
export AWS_ENDPOINT_URL="https://s3.verticon.com" AWS_DEFAULT_REGION=us-east-1
# ... commands below ..., then `exit`
```

The commands below run inside that subshell:

```bash
# Create bucket
aws s3 mb s3://my-bucket

# Upload file
aws s3 cp file.txt s3://my-bucket/

# List buckets
aws s3 ls

# Download file
aws s3 cp s3://my-bucket/file.txt ./
```

## Monitoring

### ArgoCD Application Status

```bash
# Check sync status
devbox run -- argocd app get ceph-object-storage
```

### Ceph Pools

```bash
# List RGW pools
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph osd pool ls | grep rgw

# Check pool usage
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- ceph df
```

### Prometheus Metrics

Access via Grafana: https://grafana.verticon.com

Key metrics:
- `ceph_rgw_req` - Request count
- `ceph_rgw_req_latency_sum` - Request latency
- `ceph_rgw_bandwidth` - Bandwidth usage

## Troubleshooting

### RGW Pods Not Starting

```bash
# Check ArgoCD app status
devbox run -- argocd app get ceph-object-storage

# Check pod events
kubectl describe pod -n rook-ceph -l app=rook-ceph-rgw

# Check Rook operator logs
kubectl logs -n rook-ceph -l app=rook-ceph-operator --tail=100
```

### MinIO Client Connection Issues

```bash
# Test endpoint connectivity
curl https://s3.verticon.com

# Verify the Secret exists and has its keys (names only, no values)
kubectl get secret rook-ceph-object-user-rook-ceph-rgw-postgresql-backup-user -n rook-ceph -o json | jq '.data | keys'

# Check mc configuration (aliases without their keys)
mc alias list --json | jq -c 'del(.accessKey, .secretKey)'
env | grep -o '^MC_HOST_[A-Za-z0-9_]*'   # env-only aliases, names only

# Test with verbose output. WARNING: --debug prints the Authorization header (access key and signature); do not paste its output anywhere
mc --debug ls ceph

# Rebuild the env-only alias from GSM (see "Using MinIO Client (mc)" above); never `mc alias set` with keys as arguments
teller run --config ~/dotfiles/restic/restic/.teller-restic-ceph.yml -- bash -c '
  export MC_HOST_ceph="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
  mc ls ceph'
```

### Endpoint Not Reachable

```bash
# Check the route and its certificate
kubectl get httproute s3 -n rook-ceph
kubectl get certificate s3-tls -n kgateway-system

# Bypass the gateway
kubectl port-forward -n rook-ceph svc/rook-ceph-rgw-external 8081:80
curl http://localhost:8081
```

## DNS Configuration

`s3.verticon.com` resolves to the shared kgateway IP `192.168.0.224`, like every HTTP(S) service. See "Adding a New DNS Name" in the main README.

## Scaling Future Growth

To add more drives later (e.g., /dev/sdd):

1. Install drives on nodes
2. Update CephCluster (see `rook-ceph/cluster/`)
3. Rook automatically creates new OSDs
4. Ceph rebalances data
5. Usable capacity increases automatically

Example: Add 4 more drives → 32TB raw = ~16TB usable (double capacity!)

## Related Documentation

- [Design Document](../../docs/object-storage-design.md) - Architecture decisions
- [Issue #11](https://github.com/jconlon/ops-microk8s/issues/11) - Implementation tracking
- [Rook Object Storage Docs](https://rook.io/docs/rook/latest/Storage-Configuration/Object-Storage-RGW/object-storage/)
- [MinIO Client Documentation](https://min.io/docs/minio/linux/reference/minio-mc.html)
- [Ceph RGW S3 API](https://docs.ceph.com/en/latest/radosgw/s3/)
