# Restic consolidation and MinIO retirement (#190, #196)

Tracking file for the remaining work on issue #190 and the MinIO retirement in #196. Related: #194 (environment cleanup), #195 (whale backups), #157.

## Done before 2026-12-21

- `just restic` runs restic by hand against Ceph through teller (#193).
- Unused restic scripts removed, docs corrected (#193, dotfiles !1).
- Ceph repository address on HTTPS: GSM `restic-repository-ceph` v2, `s3:https://s3.verticon.com/restic-backups`; good backup confirmed 2026-12-20.
- mullet's `/etc/environment` cut to PATH only (#194); checks passed 2026-12-21. Nightly backup check pending (2026-12-22 03:00).

## Findings (research 2026-12-21)

- trout's repo: 34 snapshots, 208 GiB, all only there: mullet home 2021-12 to 2026-01, mudshark home 2021, mudshark dnsmasq config 2025-05, mullet `/etc` 2025-04.
- mullet MinIO `restic` bucket: an older copy of the same repo (same id), nothing trout lacks.
- A direct `restic copy` into `restic-backups` does not work well: different chunker polynomials (about 190 GiB added, no dedup), restic 0.16 takes only one set of S3 credentials, the PostgreSQL user's 500 GiB quota would reach about 92%, and nightly prune would delete most copied snapshots.
- One restic password opens all three repos; each repo has one key.
- The "old MinIO key" is the MinIO root login, shared by mullet and trout; `/etc/default/minio` on mullet is mode 644.
- mudshark (old ThinkPad, network DNS with ad/tracker blocking) has had no backup since 2025-05.

## Decision (user, 2026-12-21)

- Keep only mudshark's old data (and the small mullet `/etc` snapshot). Mullet's old home history is not needed.
- Retire the MinIO servers on mullet and trout; use Ceph RGW only.
- whale should be a fallback desktop for mullet.

## Plan

1. Archive: mirror trout's restic repo unchanged into a new Ceph bucket owned by `app-backup-user` (1 TiB quota, empty), run `restic check --read-data`, then `forget --prune` the mullet home snapshots, keeping mudshark + mullet `/etc` (about 71 GiB at most). Later restore mudshark's files and decide whether to keep the archive at all.
2. Retire MinIO (#196): delete the trout and mullet `restic` buckets, stop and remove MinIO on both hosts, delete GSM `access-key-minio-lab`, `secret-key-minio-lab`, `restic-repository-trout`, remove `.teller-restic-trout.yml`, `.teller-minio.yml` and the `mullet`/`trout` mc aliases from dotfiles. Until then: `sudo chmod 600 /etc/default/minio` on both hosts (user).
3. Rotate the Ceph repo password (researcher's runbook: `restic key add`/`key remove`, GSM `restic-password` v2, `.teller-restic-ceph.yml` pin to `versions/2`). The archive from step 1 opens only with `restic-password` v1 (its one key file came from trout), so rotate its key too **before** v1 is disabled, after step 1 is done (step 1 needs v1 to read trout):
   `ARCH` is the archive config (runbook shorthand below); `OFF` is the offline copy's directory from proof item 5 (skip the `OFF` steps only if no offline copy was made).
   - **3.1 USER:** new GSM secret `restic-password-trout-archive` (made in the vault), apart from the Ceph repo's password so the two can be rotated on their own. Create it from the vault on stdin, never as an argument: `gcloud secrets create restic-password-trout-archive --replication-policy=automatic --data-file=-` (pipe it from the vault CLI). If you must paste, put it all on one line so the shell cannot turn echo back on between commands (zsh resets the terminal modes before each command): `stty -echo; gcloud secrets create restic-password-trout-archive --replication-policy=automatic --data-file=-; stty echo`, then paste and end with Ctrl-D twice, no Enter (a pasted password is otherwise echoed to the terminal, its scrollback and any pane capture). If you press Ctrl-C there, run `stty echo` by hand. Check, printing no value: `gcloud secrets versions access 1 --secret=restic-password-trout-archive | wc -c` must be > 0, and `gcloud secrets versions access 1 --secret=restic-password-trout-archive | tr -dc '\r\n' | wc -c` must be 0. (restic trims whitespace from `--new-password-file`, but teller passes `RESTIC_PASSWORD` unchanged, so a trailing CR/LF would make 3.3's check fail. Length varies: check only non-empty and no CR/LF.) If a check fails, add a corrected version 2 and use it everywhere below.
   - **3.2 USER:** add the new key to the archive **and** to the offline copy, both while `ARCH` still holds `restic-password` v1 (the password never appears on a command line or in the output):
     `teller run --config $ARCH -- restic key add --new-password-file <(gcloud secrets versions access 1 --secret=restic-password-trout-archive)`
     `teller run --config $ARCH -- restic -r $OFF key add --new-password-file <(gcloud secrets versions access 1 --secret=restic-password-trout-archive)` (`-r` overrides `RESTIC_REPOSITORY`; the Ceph keys in the env are unused for a local directory)
     Then `restic --no-lock key list` and `restic --no-lock -r $OFF key list` (each under `teller run --config $ARCH --`) show two keys each.
   - **3.3 USER:** re-pin `RESTIC_PASSWORD` in `.teller-restic-trout-archive.yml` to `restic-password-trout-archive/versions/1`; `teller run --config $ARCH -- restic --no-lock snapshots` with the re-pinned config shows the 5 kept ids (proves the new password opens it alone). Only then `restic key remove <old key id>` (the key from trout), and check `snapshots` and `key list` (one key) again.
   - **3.3b USER: the offline copy.** Its `keys/` came from trout, so until this step it too opens only with v1. With the re-pinned config (new password): `teller run --config $ARCH -- restic --no-lock -r $OFF snapshots` shows the 5 kept ids (proves the new password opens it alone). Only then `teller run --config $ARCH -- restic -r $OFF key remove <old key id>` (the same trout key id as in 3.3), and check that `restic --no-lock -r $OFF key list` shows one key (the new one) and `snapshots` still works. Alternative to `key add`/`key remove` here: refresh the offline copy's `keys/` from the archive after 3.3 (the archive's `keys/` then holds only the new key) and check `key list` the same way.
   - **3.4 USER:** only then disable `restic-password` v1 (after step 2 as well). Precondition: every repo still in use opens with a password other than v1 — the Ceph repo (`restic-backups`), the Ceph archive (3.3) **and the offline copy (3.3b)**, each checked with `key list` showing no v1 key. Never destroy v1 while any repo, offline copies included, still has a key that only it opens.
4. mudshark: new issue for a nightly restic backup of its DNS config to Ceph, and a plain DNS fallback on the router.
5. Own Ceph S3 user for restic backups (mullet, whale, mudshark), apart from the PostgreSQL / Kafka Connect user.
6. whale as mullet fallback (#195): dotfiles keeps the setup the same; a scheduled job on whale restores mullet's latest Ceph snapshot (or rsyncs mullet's home); whale gets its own nightly backup.

Credential creation, data deletion and sudo steps are the user's. Workers write files and run checks.

## Status

| Step | Who | Status |
|---|---|---|
| Research: repos, quota, keys, rotation runbook | researcher | done 2026-12-21 |
| Research: MinIO versions and upstream status, mudshark DNS software | researcher | in progress |
| 1. Archive bucket, credentials, mirror, check, forget | coder (prep) + user (credentials) | runbook ready 2026-12-21; waiting for USER step 1 (GSM secrets) |
| `chmod 600 /etc/default/minio` on mullet and trout | user | not started |
| 2. Retire MinIO | user + worker | after step 1 |
| 3. Rotate the Ceph repo password and the archive's key (archive key before v1 is disabled) | user + worker | not started; after step 1 |
| 4. mudshark issue | documenter | after the mudshark research |
| 5. Restic S3 user | coder | not started |
| 6. #195 widened for the whale fallback | documenter | after the mudshark research |

## Log

- 2026-12-21: research done (task m-kshaxv3d-726dafef4a034d2c); user chose the plan above; MinIO/mudshark research delegated (task m-kshaxv3d-81c534f78106683b).
- 2026-12-21: step 1 runbook written (task m-kshaxv3d-4df8b02c8b900e63); teller config `.teller-restic-trout-archive.yml` added in dotfiles; nothing run against the archive yet.
- 2026-12-21: review fixes (task m-kshaxv3d-48245f73a89e0d6e): `--expand-environment=no` on every `systemd-run`; archive key rotation added to Plan item 3 before `restic-password` v1 is disabled; step 2 uses `user info`; three concrete restore files; protection of the only copy and the CephObjectStoreUser prune risk added to the proof list.
- 2026-12-21: second review fixes (task m-kshaxv3d-5be1f357c470f38f): Plan 3.2/3.3b rotate the offline copy's key too, and 3.4 names it in its precondition; step 8 `restore_cmp` checks both dump exit codes and non-emptiness (stop on `FAILED`); 3.1 creates the new password on stdin and checks it for CR/LF; proof item 5 says where the offline copy may sit and how to mirror it.

## Step 1 runbook: archive

Copy trout's `restic` bucket unchanged into a new Ceph bucket, prove the copy, then drop the mullet home snapshots from the copy. Nothing on trout or mullet is changed or deleted in this step.

**USER** = creates credentials, deletes data or needs sudo. **WORKER** = everything else (read-only checks, the mirror, the bucket).

### Decisions

- **Bucket:** `restic-trout-archive`, owned by RGW user `app-backup-user` (`rook-ceph/object-storage/app-user.yaml`, ArgoCD app `ceph-object-storage`; 1 TiB, 500,000 objects, 10 buckets; no buckets yet). It is made with `mc mb` and that user's keys, as the repo does elsewhere: every RGW user is a `CephObjectStoreUser`, and its buckets are made by a client (Loki, Harbor). An ObjectBucketClaim cannot be used, because it always makes its own new RGW user. The source has 39,832 objects and 210 GiB, about 8% of the quota's object count and 21% of its size.
- **Keys:** Rook keeps them in the K8s Secret `rook-ceph/rook-ceph-object-user-rook-ceph-rgw-app-backup-user` (keys `AccessKey`, `SecretKey`). They are not in GSM yet (checked 2026-12-21 by comparing the values without printing them: `access-key-ceph-lab` holds the `postgresql-backup-user` key). A copy in GSM keeps the archive readable when the cluster is down.
- **Teller config in dotfiles, not here:** `~/dotfiles/restic/restic/.teller-restic-trout-archive.yml`. `teller/` in this repo holds configs that turn GSM secrets into K8s Secrets. The restic configs that a workstation uses to run restic (`.teller-restic-ceph.yml`, `.teller-restic-trout.yml`) live in the dotfiles restic package, and this one is used the same way. The archive keeps `restic-password` v1 until Plan item 3, which must rotate the archive's key as well before v1 is disabled; otherwise the only copy of mudshark's data can no longer be opened from GSM.
- **Where to run:** on mullet, as a transient systemd user unit. teller, gcloud login, restic 0.16.4, mc and the `trout` mc alias are already set up and tested there, and mullet's desktop session keeps the user manager running. trout and whale are control-plane nodes too, and tuna (no control plane) has no tested tooling. The data goes trout → mullet → kgateway proxy (tuna) → RGW (squid, puffer). mullet's NIC carries 210 GiB each way at once, which full duplex handles. The upload is capped at **60 MiB/s**, about half of 1 GbE, to leave room for dqlite and the API server on mullet and trout: 210 GiB in about an hour. `mc` uses little memory. restic's `check --read-data` is capped with `MemoryMax` to protect mullet.
- **Keys reach mc only through an environment variable** (`MC_HOST_archive`, built inside `bash -c` under teller), never on a command line, as `scripts/freshrss.nu` does. Rook's generated RGW keys are alphanumeric, so they need no URL encoding.
- **Forget by snapshot id**, from a list made at run time, not by policy. `restic forget` with only `--host`/`--path` filters and no policy removes nothing. Ids are not secret.

Snapshots to **keep** (read-only `restic --no-lock snapshots` against trout, 2026-12-21; trout has 34: mullet 30, mudshark 4):

| Short id | Full id | Time | Host | Paths |
|---|---|---|---|---|
| `dec8aa8d` | `dec8aa8dc203b51e9f5ece071c0f87fb91b04aece126147828de25c14b801f81` | 2021-07-19 21:44 | mudshark | `/home/jconlon` |
| `cbe166d2` | `cbe166d2e92ce240d513a928210ebccd9e95aa0a73f522fdb74a815863277668` | 2021-08-04 15:01 | mudshark | `/home/jconlon` |
| `6926b33f` | `6926b33fde915567fa5dd6689d3f4cbd1613bb3d1fe117067dced4befa2b14ca` | 2021-08-08 13:21 | mudshark | `/home/jconlon` |
| `d01a7e37` | `d01a7e378fa77749b99378a5039bdb91b1d5947ff3edfb23d7267eb890950d04` | 2025-04-24 13:20 | mullet | `/etc` |
| `830e107f` | `830e107fc89017edd706c4b2a55d1d948465c2341f699926630a4c85ff946f05` | 2025-05-09 16:15 | mudshark | `/etc/dnsmasq.conf,/etc/dnsmasq.d` |

To **forget**: the 29 snapshots of host mullet with path `/home/jconlon` (2021-12-16 to 2026-01-08).

All commands run in zsh/bash on mullet, from `~/git/ops-microk8s` (devbox shell). Shorthand used below:

```bash
ARCH=~/dotfiles/restic/restic/.teller-restic-trout-archive.yml
TROUT=~/dotfiles/restic/restic/.teller-restic-trout.yml
```

### 1. USER: copy the keys and the address into GSM

Values go from kubectl to gcloud on stdin and are never shown. The address is not secret, but it lives in GSM like the other restic repositories.

```bash
S=rook-ceph-object-user-rook-ceph-rgw-app-backup-user
kubectl get secret "$S" -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d \
  | gcloud secrets create access-key-ceph-app-backup --replication-policy=automatic --data-file=-
kubectl get secret "$S" -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d \
  | gcloud secrets create secret-key-ceph-app-backup --replication-policy=automatic --data-file=-
printf %s 's3:https://s3.verticon.com/restic-trout-archive' \
  | gcloud secrets create restic-repository-trout-archive --replication-policy=automatic --data-file=-
```

Check (prints nothing when the values match; nothing secret is printed either way):

```bash
cmp <(kubectl get secret "$S" -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d) \
    <(gcloud secrets versions access 1 --secret=access-key-ceph-app-backup)
cmp <(kubectl get secret "$S" -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d) \
    <(gcloud secrets versions access 1 --secret=secret-key-ceph-app-backup)
```

New GSM secrets: `access-key-ceph-app-backup`, `secret-key-ceph-app-backup`, `restic-repository-trout-archive` (all version 1, pinned in the teller config).

Optional (**USER**, sudo): `sudo loginctl enable-linger jconlon` lets the user units in steps 4 and 6 run on even if every session of yours on mullet ends (Linger is `no` today). Without it they still survive a dropped terminal or SSH session as long as the desktop session stays logged in. Turn it off again afterwards with `sudo loginctl disable-linger jconlon`.

### 2. WORKER: checks before the mirror

```bash
mc du trout/restic                    # 2026-12-21: 210GiB, 39832 objects
mc ls trout/restic/locks/             # expect empty: nothing is writing to the repo
teller run --config $TROUT -- restic --no-lock snapshots --json \
  | jq -r '.[].id' | sort > ~/restic-trout-ids.txt
wc -l < ~/restic-trout-ids.txt         # expect 34
teller run --config $TROUT -- restic --no-lock cat config | jq -r .id   # repository id, starts 0247160f
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- radosgw-admin user info --uid=app-backup-user \
  | jq '{user_id, user_quota, bucket_quota, max_buckets}'   # no keys printed; expect 1 TiB / 500000 objects / 10 buckets
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- radosgw-admin bucket list --uid=app-backup-user   # expect []
```

Stop if the locks folder is not empty or the snapshot count is not 34. (Not `radosgw-admin user stats`: it fails with "can't read user header" on a user that has never written, and `--sync-stats` would be a write. `bucket list` showing `[]` is the emptiness check. `user info` without the `jq` filter prints the user's keys: always keep the filter.)

### 3. WORKER: create the bucket as `app-backup-user`

```bash
teller run --config $ARCH -- bash -c '
  export MC_HOST_archive="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
  mc mb archive/restic-trout-archive && mc ls archive'
kubectl exec -n rook-ceph deploy/rook-ceph-tools -- radosgw-admin bucket stats --bucket=restic-trout-archive | jq -r .owner   # expect app-backup-user
```

### 4. WORKER: mirror trout → Ceph (about an hour)

Runs as a transient systemd user unit, so a closed terminal does not stop it. Every `systemd-run` in this runbook (steps 4, 6, 7, 8) passes `--expand-environment=no`: by default systemd itself replaces `${AWS_ACCESS_KEY_ID}` etc. in the command with empty strings before teller sets them, and mc would run with no keys. Without `--overwrite` or `--remove`, `mc mirror` only adds objects that are missing on the target. restic files never change once written, and their names are their hashes, so a resumed mirror is safe.

```bash
systemd-run --user --expand-environment=no --unit=restic-trout-mirror --collect \
  --setenv=PATH="$PATH" -p Nice=10 -p MemoryMax=1G \
  teller run --config $ARCH -- bash -c '
    export MC_HOST_archive="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
    exec mc mirror --retry --summary --quiet --limit-upload 60MiB trout/restic archive/restic-trout-archive'
```

Watch:

```bash
systemctl --user status restic-trout-mirror
journalctl --user -u restic-trout-mirror -f
teller run --config $ARCH -- bash -c '
  MC_HOST_archive="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com" mc du archive/restic-trout-archive'
```

**Resume** after a failure or a stop (`systemctl --user stop restic-trout-mirror`): run the same `systemd-run` command again. `--collect` unloads the old unit even when it failed, so the name is free again, and the mirror skips what is already copied. Do not add `--overwrite` or `--remove`.

### 5. WORKER: check the copy

```bash
# Same names and sizes on both sides: no output means equal. (mc diff does not compare contents; step 6 does.)
teller run --config $ARCH -- bash -c '
  export MC_HOST_archive="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
  mc diff trout/restic archive/restic-trout-archive
  mc du trout/restic; mc du archive/restic-trout-archive'   # same size and object count (39832)

# Same repository and the same snapshots
teller run --config $ARCH -- restic --no-lock cat config | jq -r .id   # same id as in step 2
teller run --config $ARCH -- restic --no-lock snapshots --json \
  | jq -r '.[].id' | sort > ~/restic-archive-ids.txt
diff ~/restic-trout-ids.txt ~/restic-archive-ids.txt && echo "snapshot lists equal"
```

### 6. WORKER: `restic check --read-data` on the archive (about 1 hour)

Reads and verifies all 210 GiB. Run it as a unit too; memory is capped to protect mullet.

```bash
systemd-run --user --expand-environment=no --unit=restic-archive-check --collect \
  --setenv=PATH="$PATH" -p Nice=10 -p MemoryMax=3G \
  teller run --config $ARCH -- restic --no-lock check --read-data
journalctl --user -u restic-archive-check -f     # expect "no errors were found"
```

Steps 5 and 6 together are the proof that the archive is a complete, readable copy of trout's repository. Record their results in the Log below before going on.

### 7. USER: forget the 29 mullet home snapshots, then prune

This deletes data, from the archive only. trout is not touched.

```bash
teller run --config $ARCH -- restic --no-lock snapshots --json --host mullet --path /home/jconlon \
  | jq -r '.[] | select(.paths == ["/home/jconlon"]) | .id' > ~/restic-archive-forget-ids.txt
wc -l < ~/restic-archive-forget-ids.txt          # expect 29
grep -c -E '^(dec8aa8d|cbe166d2|6926b33f|d01a7e37|830e107f)' ~/restic-archive-forget-ids.txt   # expect 0

teller run --config $ARCH -- restic forget --dry-run $(cat ~/restic-archive-forget-ids.txt)   # check: 29 removed
teller run --config $ARCH -- restic forget $(cat ~/restic-archive-forget-ids.txt)
teller run --config $ARCH -- restic --no-lock snapshots                                        # expect exactly the 5 kept ids

teller run --config $ARCH -- restic prune --dry-run      # expect roughly 140 GiB to free, about 71 GiB left
systemd-run --user --expand-environment=no --unit=restic-archive-prune --collect \
  --setenv=PATH="$PATH" -p Nice=10 -p MemoryMax=3G \
  teller run --config $ARCH -- restic prune
journalctl --user -u restic-archive-prune -f
```

If the prune unit is interrupted, run it again: restic prune can be repeated safely. If a stale lock is left behind, check that no restic process is running against the archive before `restic unlock`.

### 8. WORKER: check the archive after prune

```bash
teller run --config $ARCH -- restic --no-lock snapshots --json | jq -r '.[].short_id' | sort
# expect: 6926b33f 830e107f cbe166d2 d01a7e37 dec8aa8d
systemd-run --user --expand-environment=no --unit=restic-archive-check --collect \
  --setenv=PATH="$PATH" -p Nice=10 -p MemoryMax=3G \
  teller run --config $ARCH -- restic --no-lock check --read-data
journalctl --user -u restic-archive-check -f     # expect "no errors were found"
teller run --config $ARCH -- restic --no-lock stats --mode raw-data
teller run --config $ARCH -- bash -c '
  MC_HOST_archive="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com" mc du archive/restic-trout-archive'
```

Restore test: one file from each kind of kept snapshot must match trout's copy byte for byte (`cmp` never prints contents). The files were picked read-only from `restic --no-lock ls` against trout on 2026-12-21: small, and not a credentials file, so short-lived temp files are fine. Each dump goes to a temp file and both exit codes are checked, plus that the archive's file is not empty: comparing two `<(...)` streams would ignore restic's exit codes, and two failed dumps (two empty streams) would compare equal.

```bash
restore_cmp() (   # snapshot id, path; subshell body, so the EXIT trap works in bash and zsh
  a=$(mktemp); b=$(mktemp)
  trap 'rm -f "$a" "$b"' EXIT        # temp files go even on Ctrl-C or kill
  trap 'exit 130' INT; trap 'exit 143' TERM
  teller run --config $ARCH -- restic --no-lock dump "$1" "$2" > "$a" \
    && teller run --config $TROUT -- restic --no-lock dump "$1" "$2" > "$b" \
    && [ -s "$a" ] && cmp "$a" "$b" && echo "$1 $2: equal" || echo "$1 $2: FAILED"
)
restore_cmp 830e107f /etc/dnsmasq.conf                 # mudshark dnsmasq, 547 bytes
restore_cmp d01a7e37 /etc/PackageKit/PackageKit.conf   # mullet /etc, 706 bytes
restore_cmp dec8aa8d /home/jconlon/.bashrc             # mudshark home, 4962 bytes
```

Expect three lines ending in `: equal`. **Stop if any line prints `FAILED`** (or if fewer than three `equal` lines appear): the restore test is a gate before trout's bucket may be deleted. Find out why (a restic error above the line, a wrong path, or a real difference) before going on.

Afterwards delete the id lists: `rm ~/restic-trout-ids.txt ~/restic-archive-ids.txt ~/restic-archive-forget-ids.txt`.

### What allows deleting trout's and mullet's buckets later (step 2, not part of this step)

All of these, recorded in the Log:

1. Step 5: `mc diff` gave no output, object counts and sizes were equal, same repository id, and the snapshot lists of trout and the archive were equal (34).
2. Step 6: `check --read-data` on the full copy found no errors.
3. Step 8: exactly the 5 kept snapshots remain, `check --read-data` found no errors after prune, and the restore test matched trout for a file from the dnsmasq, mullet `/etc` and a mudshark home snapshot.
4. The archive opens from GSM alone (`.teller-restic-trout-archive.yml`), without the Rook Secret or MinIO.
5. **USER decision: protect the only copy.** After step 1 the archive is the only copy of mudshark's data. Under #144 (RBAC AlwaysAllow) any pod can read the Rook Secret and delete the bucket, and the bucket has no versioning or object lock. Before trout's bucket is deleted, either:
   - **(recommended) keep a second, offline copy** of the pruned archive (about 71 GiB). It is the only option that also survives the RGW user or the whole Ceph cluster being lost. **Where:** an external or removable disk outside the cluster, or a path that mullet's nightly restic backup excludes (`~/dotfiles/restic/restic/restic-excludes.txt`). **Not** under mullet's backed-up `/home/jconlon`: the nightly backup would store 71 GiB back into the same Ceph cluster. restic already encrypts the copy, so it adds no exposure. With `OFF` set to that directory (for example `OFF=/media/jconlon/<disk>/restic-trout-archive`), the mirror uses the same env-only `MC_HOST_archive` pattern as step 4:

     ```bash
     teller run --config $ARCH -- bash -c '
       export MC_HOST_archive="https://${AWS_ACCESS_KEY_ID}:${AWS_SECRET_ACCESS_KEY}@s3.verticon.com"
       exec mc mirror --retry --summary archive/restic-trout-archive "$1"' _ "$OFF"
     ```

     (Under `systemd-run`, add `--expand-environment=no` as in step 4.) It is a complete restic repo: check it with `teller run --config $ARCH -- restic --no-lock -r $OFF check --read-data`, and `snapshots` must show the 5 kept ids. Its `keys/` holds only trout's v1 key, so Plan item 3.3b must rotate it before `restic-password` v1 is disabled; or
   - **enable versioning** (`mc version enable archive/restic-trout-archive`), only **after** the step 7 prune and the step 8 check: prune deletes packs, and with versioning on they would stay as noncurrent versions that still count against the quota and free nothing. After that nothing writes to the archive, so versions grow only if something deletes. It does not help against someone with the keys deleting specific versions, nor against the RGW user being removed.
6. If the ArgoCD app `ceph-object-storage` ever prunes the `app-backup-user` CephObjectStoreUser (manifest removed or renamed), Rook deletes the RGW user that owns the archive, and its bucket with it. Keep the manifest, or move the archive first.

mullet's MinIO `restic` bucket is an older copy of the same repository with nothing trout lacks (Findings above), so the same proof covers it.
