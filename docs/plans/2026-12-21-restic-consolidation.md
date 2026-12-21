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
3. Rotate the Ceph repo password (researcher's runbook: `restic key add`/`key remove`, GSM `restic-password` v2, `.teller-restic-ceph.yml` pin to `versions/2`). Disable `restic-password` v1 after step 2.
4. mudshark: new issue for a nightly restic backup of its DNS config to Ceph, and a plain DNS fallback on the router.
5. Own Ceph S3 user for restic backups (mullet, whale, mudshark), apart from the PostgreSQL / Kafka Connect user.
6. whale as mullet fallback (#195): dotfiles keeps the setup the same; a scheduled job on whale restores mullet's latest Ceph snapshot (or rsyncs mullet's home); whale gets its own nightly backup.

Credential creation, data deletion and sudo steps are the user's. Workers write files and run checks.

## Status

| Step | Who | Status |
|---|---|---|
| Research: repos, quota, keys, rotation runbook | researcher | done 2026-12-21 |
| Research: MinIO versions and upstream status, mudshark DNS software | researcher | in progress |
| 1. Archive bucket, credentials, mirror, check, forget | coder (prep) + user (credentials) | starting |
| `chmod 600 /etc/default/minio` on mullet and trout | user | not started |
| 2. Retire MinIO | user + worker | after step 1 |
| 3. Rotate the Ceph repo password | user + worker | not started |
| 4. mudshark issue | documenter | after the mudshark research |
| 5. Restic S3 user | coder | not started |
| 6. #195 widened for the whale fallback | documenter | after the mudshark research |

## Log

- 2026-12-21: research done (task m-kshaxv3d-726dafef4a034d2c); user chose the plan above; MinIO/mudshark research delegated (task m-kshaxv3d-81c534f78106683b).
