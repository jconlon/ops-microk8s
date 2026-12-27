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

## Using rclone

rclone is the S3 client for this store. It replaced the MinIO client `mc`, which is no longer maintained (#196). `docs/object-storage-design.html` (`just object-storage-docs`) lists the buckets, their owners and the quotas.

### Configuration

The `rclone` recipe in the dotfiles repo reads the keys from Google Secret Manager through teller at each run. No `rclone.conf` exists, and no key is saved on disk or put on a command line. Run it from the dotfiles devbox:

```bash
cd ~/dotfiles
devbox run -- just rclone remotes      # the remotes and their buckets
devbox run -- just rclone lsd ceph:    # buckets that one key can see
```

| Remote | Ceph user | Buckets |
|---|---|---|
| `ceph` | `postgresql-backup-user` | `atom-entries`, `music-library`, `pictures`, `postgresql-backups`, `restic-backups`, `test-bucket` |
| `ceph-argo` | `argo-artifact-user` | `argo-artifacts` |
| `ceph-harbor` | `harbor-registry-user` | `harbor-registry` |

The remote `ceph` can write to and delete real backups. Check the bucket name before every `sync`, `delete`, `deletefile` or `purge`, and run it with `--dry-run` first. For a permanent job, use a separate `CephObjectStoreUser` and a teller config that holds only its two keys.

All commands below run in `~/dotfiles`. The recipe also runs there, so give local paths in full. `my-bucket` stands for a real bucket.

### Look Around

```bash
devbox run -- just rclone lsf ceph:my-bucket                   # top level
devbox run -- just rclone lsf -R --files-only ceph:my-bucket   # every object
devbox run -- just rclone size ceph:my-bucket                  # object count and total size
devbox run -- just rclone lsjson --stat ceph:my-bucket/file.txt
devbox run -- just rclone hashsum md5 ceph:my-bucket/file.txt  # empty for large multipart uploads without a stored hash

# Find by name, size or age
devbox run -- just rclone lsf -R --files-only --include "'*.jpg'" ceph:my-bucket
devbox run -- just rclone lsf -R --files-only --min-size 100M ceph:my-bucket
devbox run -- just rclone lsf -R --files-only --min-age 30d ceph:my-bucket
```

The recipe passes its arguments through a second shell, so a pattern or a path with spaces needs single quotes inside double quotes, as above.

### Copy Files

```bash
# Download a file or a folder
devbox run -- just rclone copy ceph:my-bucket/file.txt /tmp/restored
devbox run -- just rclone copy ceph:my-bucket/backup /tmp/restored --dry-run

# Upload a file or a folder
devbox run -- just rclone copy --s3-no-check-bucket /tmp/file.txt ceph:my-bucket
devbox run -- just rclone copy --s3-no-check-bucket /tmp/data ceph:my-bucket/data --dry-run

# Compare a local folder with a bucket (add --download to compare contents)
devbox run -- just rclone check /tmp/data ceph:my-bucket/data --one-way

# Limit the bandwidth to 10 MiB/s
devbox run -- just rclone copy --s3-no-check-bucket --bwlimit 10M /tmp/data ceph:my-bucket/data
```

- `--s3-no-check-bucket` stops rclone from trying to create the bucket before an upload. `postgresql-backup-user` is over its limit of 5 buckets, so that attempt could fail.
- `copy` never deletes, but it replaces files that differ.
- `sync` also deletes everything in the target that is not in the source, so an empty or unmounted source folder wipes the target. Use `--max-delete` with it.
- For the `music-library` and `pictures` buckets use `just media-sync` and `just media-check` (from this repo), never a plain `rclone sync`.

### Delete Objects

rclone does not ask for confirmation. Remove `--dry-run` only after checking its output.

```bash
devbox run -- just rclone deletefile ceph:my-bucket/file.txt --dry-run         # one object
devbox run -- just rclone delete ceph:my-bucket/old --min-age 90d --dry-run    # objects older than 90 days
devbox run -- just rclone purge ceph:my-bucket/old --dry-run                   # a folder and everything in it
```

In a bucket with versioning, a delete hides the object and keeps the old version until the lifecycle rule removes it.

### Old Versions

`music-library` and `pictures` have [versioning](#versioning) on and keep old versions for 30 days.

```bash
devbox run -- just rclone lsf -R --s3-versions ceph:pictures                       # old versions have a date in the name
devbox run -- just rclone lsf --s3-version-at 2026-12-25 ceph:pictures             # the bucket as it was on that date
devbox run -- just rclone copy --s3-version-at 2026-12-25 ceph:pictures/2008 /tmp/pictures-2008 --dry-run
```

### Scheduled Jobs

Use a systemd timer that reads the keys through teller at each run. `scripts/media.nu` with `scripts/systemd/music-sync.service` and `.timer` is the working example: it limits deletes and transfers, refuses an empty source folder, and allows one run at a time. A mirror is not a backup: a file damaged at the source replaces the good copy at the next run. Turn on versioning with a lifecycle rule to be able to undo that, or use restic for a real backup.

## Using AWS CLI

Use the AWS CLI for creating buckets and for policies, versioning and lifecycle rules. rclone has no commands for policies and lifecycle rules. `aws` comes with this repo's devbox (`awscli2`), so run these from the ops-microk8s devbox shell.

### Setup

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

This teller config holds the `postgresql-backup-user` keys (the six buckets of the remote `ceph`), and also `RESTIC_REPOSITORY` and `RESTIC_PASSWORD`. Inside the subshell `env` prints them all, and a mistake can destroy real backups: check the bucket name, and `exit` when done.

The commands below run inside that subshell.

### Create a Bucket

```bash
aws s3 mb s3://my-bucket
```

`postgresql-backup-user` already owns more buckets than its limit of 5, so it cannot create new ones. Use another `CephObjectStoreUser`.

To delete an empty bucket (a bucket with content is refused):

```bash
aws s3 rb s3://my-bucket
```

### Bucket Policies

```bash
# Show the policy (NoSuchBucketPolicy means none is set)
aws s3api get-bucket-policy --bucket my-bucket --query Policy --output text

# Example: public read of one folder. WARNING: anyone who can reach
# https://s3.verticon.com (the LAN) can then read it without keys
cat > /tmp/policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {"AWS": ["*"]},
      "Action": "s3:GetObject",
      "Resource": "arn:aws:s3:::my-bucket/public/*"
    }
  ]
}
EOF
aws s3api put-bucket-policy --bucket my-bucket --policy file:///tmp/policy.json   # replaces the whole policy

# Remove the policy (back to private)
aws s3api delete-bucket-policy --bucket my-bucket
```

### Versioning

Versioning applies to the whole bucket. Add a lifecycle rule with it, so that old versions do not pile up and use the quota.

```bash
aws s3api get-bucket-versioning --bucket my-bucket     # no output means it was never on
aws s3api put-bucket-versioning --bucket my-bucket --versioning-configuration Status=Enabled
aws s3api put-bucket-versioning --bucket my-bucket --versioning-configuration Status=Suspended
```

### Lifecycle Rules

```bash
# Show the rules. On a bucket without rules, aws fails with "argument of type 'NoneType' ..."
aws s3api get-bucket-lifecycle-configuration --bucket my-bucket

# Delete replaced and deleted versions after 30 days
cat > /tmp/lifecycle.json << 'EOF'
{
  "Rules": [
    {
      "ID": "expire-old-versions",
      "Status": "Enabled",
      "Filter": {"Prefix": ""},
      "NoncurrentVersionExpiration": {"NoncurrentDays": 30}
    }
  ]
}
EOF
aws s3api put-bucket-lifecycle-configuration --bucket my-bucket --lifecycle-configuration file:///tmp/lifecycle.json
```

`put-bucket-lifecycle-configuration` replaces all rules of the bucket, so put the existing ones you want to keep in the file too.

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

### S3 Client Connection Issues

```bash
# Test endpoint connectivity
curl https://s3.verticon.com

# Verify the Secret exists and has its keys (names only, no values)
kubectl get secret rook-ceph-object-user-rook-ceph-rgw-postgresql-backup-user -n rook-ceph -o json | jq '.data | keys'

# List the buckets with verbose output (-vv). Do not use --dump headers or --dump auth: they can print credentials
cd ~/dotfiles
devbox run -- just rclone lsd ceph: -vv
```

If teller fails before rclone starts, log in to Google Cloud again (`gcloud auth application-default login`).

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

- [Object Storage page](../../docs/object-storage-design.html) - Buckets, rclone access, quotas, design
- [Issue #11](https://github.com/jconlon/ops-microk8s/issues/11) - Implementation tracking
- [Rook Object Storage Docs](https://rook.io/docs/rook/latest/Storage-Configuration/Object-Storage-RGW/object-storage/)
- [rclone: Ceph](https://rclone.org/s3/#ceph) and [rclone commands](https://rclone.org/commands/)
- [AWS CLI s3api reference](https://docs.aws.amazon.com/cli/latest/reference/s3api/)
- [Ceph RGW S3 API](https://docs.ceph.com/en/latest/radosgw/s3/)
