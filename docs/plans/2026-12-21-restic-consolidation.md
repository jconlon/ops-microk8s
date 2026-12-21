# Restic consolidation and trout retirement (#190)

Tracking file for the remaining work on issue #190. Related: #194 (environment cleanup), #196 (retire MinIO), #195 (whale backups), #157.

## Done before 2026-12-21

- `just restic` runs restic by hand against Ceph through teller (#193).
- Unused restic scripts removed, docs corrected (#193, dotfiles !1).
- Ceph repository address on HTTPS: GSM `restic-repository-ceph` v2, `s3:https://s3.verticon.com/restic-backups`; good backup confirmed 2026-12-20.
- mullet's `/etc/environment` cut to PATH only (#194); checks passed 2026-12-21. Nightly backup check pending (2026-12-22 03:00).

## Remaining

| Step | Who | Status |
|---|---|---|
| Research: trout repo state, Ceph quota, mullet MinIO `restic` bucket, key list, rotation runbook | researcher | in progress (2026-12-21) |
| Decide trout history: A copy to Ceph / B keep read-only until a date / C drop | user | waiting on research |
| Check mullet MinIO `restic` bucket, decide the same way | user | waiting on research |
| Rotate the Ceph repository password (restic key add/remove + new GSM `restic-password` version) | user (secrets) | not started |
| Rotate or retire the old trout MinIO key | user | not started |
| Delete old bucket(s), `.teller-restic-trout.yml` (dotfiles), GSM `restic-repository-trout` | user + worker | after the decision |
| Record the decision in #190 and tick the acceptance criteria | documenter | after the above |

## Log

- 2026-12-21: research delegated (task m-kshaxv3d-726dafef4a034d2c).
