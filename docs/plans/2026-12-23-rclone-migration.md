# Replace mc and mcli with rclone (#196 step 6)

**Finished 2026-12-28; #196 is closed.**

Tracking file for #196 step 6: the nightly music and pictures syncs from mullet to Ceph RGW move from `mc` (MinIO client, archived upstream) to rclone, and then `mc`, `mcli`, `~/.mc` and `~/.mcli` are removed. Related: [restic consolidation plan](2026-12-21-restic-consolidation.md) (Plan item 2 kept `/usr/local/bin/mc` until this was done; Plan item 5 is restic's own S3 user), #190 (closed), #178 (pinned devbox tools, `devbox.lock`).

Source: researcher's investigation of 2026-12-23 (task report `.dot-agent-deck/work-done-researcher.md`, not in git). rclone had not been run at that point (not installed).

Times are mullet local time (EST) unless marked UTC.

**Scope rule (user):** `rclone sync` is a **sync**, a mirror of `~/Music` and `~/Pictures` into the buckets `music-library` and `pictures`, which Jellyfin and others read. It is never a backup. **These folders have no backup today:** restic does not back up `~/Music` or `~/Pictures` (dotfiles `restic/restic/restic-excludes.txt`, lines 10 and 13). The bucket mirror with bucket versioning (30-day noncurrent-version expiry, #201) is the only off-box copy, and it is only an undo window for a bad sync, not a backup. `~/Pictures/misc` (about 20 MB) has no off-box copy at all. A real backup is planned in #208 (all media consolidated on the cluster and backed up by restic; on hold). See D6.

## Decisions (user, 2026-12-23)

- **D1.** `rclone@1.75.1` from the devbox index. 1.76.1 is not in the index (404); nixpkgs unstable has it, but would need a flake reference and may compile on mullet. The researcher diffed the source: compare and delete-guard code is the same in both, apart from logging calls.
- **D2.** Remove `mc`, `mcli`, `~/.mc` and `~/.mcli` only after **two** good scheduled nights with rclone (the researcher had suggested one). Cost: two more days of plaintext Ceph keys in `~/.mc`.
- **D3.** Keep the shared Ceph key: GSM `access-key-ceph-lab` / `secret-key-ceph-lab`, RGW user `postgresql-backup-user` (also used by restic on mullet and by Kafka Connect). Split it later with Plan 5 (restic's own S3 user).
- **D4.** Add `awscli2` to devbox for bucket policy, lifecycle and versioning admin; rclone has no commands for these (`rook-ceph/object-storage/README.md` documents them with `mc anonymous` and `mc ilm`).
- **D5.** GSM `aws-access-key-id`, `aws-secret-access-key`, `gcs-access-key-id` and `gcs-secret-access-key` stay: the accounts are still in use. Not in scope.
- **D6.** Option B: this change does not touch the music and pictures data or restic. The folders stay without a backup (see the scope rule); the real backup is #208 (on hold). Docs must call the rclone jobs a sync, never a backup.

## Findings that shape the plan

- The buckets already match the local files by name and size: music 3209/3209, pictures 8120/8120, 0 differences, no local file newer than its upload. A correct first run therefore transfers and deletes **nothing**. Anything else means stop.
- A plain `rclone sync` would be wrong on the first run: 2410 objects (65 GiB) have multipart ETags and no rclone mtime, so it would re-upload them, and it would server-side copy the other 8919 (about 22 GiB) to set their mtime. The old copies would stay 30 days as noncurrent versions and count against the quota (301 of 500 GiB, shared with PostgreSQL and restic).
- The nightly jobs run from the live working tree: whatever is checked out in `~/git/ops-microk8s` at 00:00 runs. Do not delete the old scripts before the new units are installed.
- `postgresql-backup-user` owns 6 buckets with `maxBuckets: 5`, so it cannot create more; rclone runs with `NO_CHECK_BUCKET=true` so it never tries.
- Another repo uses `mc`: `jconlon/freshrss` (`scripts/list-s3-objects.nu`, `scripts/delete-s3-objects.nu`, `justfile`) through the `ceph-rgw` alias. It breaks when `~/.mc` goes.
- `scripts/freshrss.nu` says its key is scoped to the `atom-entries` bucket. That is wrong: it is the shared key above.
- Both sync timers have two `OnCalendar` lines, so each sync runs twice a night; `Requires=<service>` starts a sync whenever the timer starts; `OnBootSec` syncs after every boot (`Persistent=true` already covers missed runs).

## Sync design

New `scripts/media.nu`: `ops media sync <music|pictures> [--dry-run] [--max-delete N]` and `ops media check` (read-only: timer results plus `rclone check --size-only`), with just recipes. Two passes reproduce mc's rule (copy if the size differs or the local file is newer) without rclone mtime metadata:

```
rclone sync SRC ceph:BUCKET --size-only --fast-list --exclude '.*' --exclude '.*/**' --max-delete N --max-delete-size S
rclone copy SRC ceph:BUCKET --update --use-server-modtime --fast-list --exclude '.*' --exclude '.*/**'
```

- Pass 1 handles new files, size changes and deletes. Pass 2 catches same-size edits (for example FLAC tag changes that fit in the padding).
- Not `--size-only` alone (misses those edits), not `--checksum` (reads the local files every night and still falls back to size for multipart objects), not `--update` alone (skips a changed file whose mtime is older than the upload).
- Hidden files and folders are excluded, as with mc.

| Guard | music | pictures | Basis |
|---|---|---|---|
| `--max-delete` | 120 | 250 | largest folders hold 107 and 247 files; largest past drop was 222 pictures (2026-01-12/13) |
| `--max-delete-size` | 5G | 5G | estimate; adjust freely |
| empty source | refuse | refuse | stop before syncing if the source has no visible files (for example an unmounted or emptied folder) |

- The delete guard is not all-or-nothing: rclone deletes up to N objects, then fails with exit code 7. Those deletes are delete markers, recoverable for 30 days through versioning.
- A larger intended clean-up needs a manual run with a higher `--max-delete`.
- No `--backup-dir`: both buckets are versioned.

## Code status (2026-12-23)

Part A is implemented, reviewed and, since 2026-12-24, committed and pushed (`ac05eb9` devbox packages, `4f17d17` code and docs): `scripts/media.nu`, `scripts/freshrss.nu`, the 4 unit and timer files, `devbox.json` / `devbox.lock` (`rclone@1.75.1`, `awscli2@2.36.31`) and docs.

- Review round 1 (reviewer and auditor): blocking items fixed, among them B1 (exit codes passed through teller) and B2 (test source written into Ceph).
- Round 2: auditor nothing blocking; reviewer R2-B1 (the claim that restic backs up these folders) fixed by the D6 wording; R2-S1 (`realpath`) addressed.
- Round 3 (reviewer): nothing blocking; ready to commit once the teller file exists and the Ceph dry runs are clean.
- 43 local tests pass.
- Exit code 75 means the run was skipped because another run held the lock. It counts as a failure on purpose.

Timers: music at 00:00, pictures at 00:30 (`pictures-sync.service` has `After=music-sync.service`), one `OnCalendar` each.

**Commit order:** do not commit or push before `~/dotfiles/rclone/.teller-rclone-ceph.yml` exists (step 1): the change removes the kubectl Secret read from `ops freshrss update-review`, which then fails without the teller file. After the teller file: `just media-sync music --dry-run`, `just media-sync pictures --dry-run`, `just media-check`. Expected: 0 transfers, 0 deletes, 3209 and 8120 matches. Only then commit.

## Credentials: teller file

`~/dotfiles/rclone/.teller-rclone-ceph.yml` (dotfiles, referenced by absolute path, no stow package; same pattern as restic's teller file). Names only:

| Env variable | GSM secret |
|---|---|
| `RCLONE_CONFIG_CEPH_ACCESS_KEY_ID` | `access-key-ceph-lab` |
| `RCLONE_CONFIG_CEPH_SECRET_ACCESS_KEY` | `secret-key-ceph-lab` |

The script sets the non-secret part of the `ceph` remote: `RCLONE_CONFIG_CEPH_TYPE=s3`, `_PROVIDER=Ceph`, `_ENDPOINT=https://s3.verticon.com`, `_NO_CHECK_BUCKET=true`. No rclone config file and no key on a command line.

Unit model (as restic does nightly): system unit with `User=jconlon`, `ExecStart=/usr/local/bin/devbox run --config /home/jconlon/git/ops-microk8s/devbox.json -- ./ops media sync music` (and `pictures`); teller (1.5.6 in this repo's devbox) uses jconlon's gcloud login.

## Steps

| # | Owner | Step | Check |
|---|---|---|---|
| 1 | dotfiles session | Add `rclone/.teller-rclone-ceph.yml` (**first**, before the ops change) | `teller run --config <file> -- sh -c 'test -n "$RCLONE_CONFIG_CEPH_ACCESS_KEY_ID" && echo ok'` prints `ok` (no value printed) |
| 2 | coder | `devbox add rclone@1.75.1` (D1) in its own commit; no `devbox update`. `awscli2@2.36.31` (D4) also goes into `devbox.json` | lock diff touches only the added packages; `rclone version`; run once in the main clone so the nightly job does not have to download it |
| 3 | coder | `scripts/media.nu`, just recipes, `scripts/freshrss.nu` on rclone. **Keep** the old scripts | on a scratch local source and target: hidden files excluded, a same-size edit copied, the delete guard returns 7, an empty source refused |
| 4 | coder | Compare against both buckets: `just media-sync music --dry-run`, `just media-sync pictures --dry-run`, `just media-check` (after step 1, before the commit) | 3209 and 8120 matches, 0 differences, **0 transfers, 0 deletes** in both passes. Otherwise stop |
| 5 | coder | First real run by hand, one bucket at a time; then `ops freshrss update-review` | exit 0, 0 bytes, object counts unchanged; `review.md` has no unexpected diff |
| 6 | coder | New units and timers (new `ExecStart`; one `OnCalendar` per timer: music 00:00, pictures 00:30 with `After=music-sync.service`; no `Requires=`; no `OnBootSec`); check `install.sh` / `install-pictures-sync.sh`; commit and push | `systemd-analyze verify` |
| 7 | USER (sudo) | Stop both timers, copy the 4 unit files to `/etc/systemd/system`, `daemon-reload`, start the timers, start each service once | `systemctl cat` shows the new `ExecStart`; one `OnCalendar` per timer; both services exit 0 |
| 8 | coder | **After two good scheduled nights (D2):** delete `scripts/sync-*-to-ceph.sh` and `MC_HOST_ceph`, update the docs (inventory below) | `git grep -nwE 'mc\|mcli\|MC_HOST_ceph'` hits only history and plan files; `just lint-secrets` |
| 9 | freshrss repo session, then dotfiles session and USER | **After two good scheduled nights (D2):** freshrss repo off `mc` first; then the removals below. trout: `grep -rlwE 'mc\|mcli' /etc/systemd/system /etc/cron*` must be empty first | in a new shell `type -a mc mcli` finds nothing; `~/.mc` and `~/.mcli` gone; the next night's syncs exit 0 |
| 10 | — | Old cloud keys: out of scope (D5, accounts still in use) | — |

A good scheduled night: both services ran from their timers (music 00:00, pictures 00:30), exit 0 (75, lock held by another run, is a failure), no unexpected transfers or deletes, object counts as expected; `ops media check` passes.

## Rollback

Since 2026-12-27 (step 9 done) only the second case applies: fix forward.

- **Only before any other step 9 removal**, on mullet. The old scripts need `/usr/local/bin/mc` and its `ceph-rgw` alias (they do not use `MC_HOST_ceph`). The alias is in `~/.mc/config.json`, and `~/.mc` is a symlink into dotfiles (`mc/.mc`). The dotfiles removals come first and delete that file; it is git-ignored, so git cannot bring it back. The old scripts (last in `4eb1a93`) and the old units (last in the parent of `4f17d17`) are only in git history. Restore them with `git checkout`, which keeps the file mode: the units run the scripts directly, and a script without the execute bit fails with 203/EXEC.

  ```bash
  git checkout 4eb1a93 -- scripts/sync-music-to-ceph.sh scripts/sync-pictures-to-ceph.sh
  git checkout '4f17d17^' -- scripts/systemd/{music,pictures}-sync.{service,timer}
  ```

  Then reinstall the 4 unit files as in step 7.
- **After the dotfiles or host removals of step 9:** fix forward. Upstream mc is archived, so do not count on downloading it again. A bad sync can be undone within the 30-day version window; the local files are the originals. Neither is a backup, and these folders have no backup today (D6, #208).

## Inventory: ops-microk8s

| File | Change |
|---|---|
| `scripts/sync-music-to-ceph.sh`, `scripts/sync-pictures-to-ceph.sh` | replaced by `ops media sync`; deleted in step 8 |
| `scripts/systemd/{music,pictures}-sync.service` | new `ExecStart` |
| `scripts/systemd/{music,pictures}-sync.timer` | one `OnCalendar`; drop `Requires=` and `OnBootSec` |
| `scripts/systemd/install.sh`, `install-pictures-sync.sh` | check they suit the new units |
| `scripts/freshrss.nu` | `rclone copy ceph:<bucket>` with the teller file; drop the kubectl Secret read; fix the scope comment |
| `ops` | `source scripts/media.nu` |
| `devbox.json`, `devbox.lock` | remove `MC_HOST_ceph`; add `rclone@1.75.1` and `awscli2` |
| `justfile` | media recipes (no mc use today) |
| `CLAUDE.md` | S3 access text (`MC_HOST_ceph`), file tree |
| `README.md` | file tree |
| `scripts/README.md` | script docs; Harbor/Argo bucket setup uses `mc alias set` with keys in argv |
| `scripts/systemd/README.md` | script paths, connectivity checks |
| `rook-ceph/object-storage/README.md` | about 100 mc lines (largest doc job); policy and lifecycle sections move to `awscli2` (D4) |
| `postgresql-gitops/backup/README.md` | `devbox run -- mc ls` |
| `docs/backups.html` | mc commands; one line wrongly says the buckets are not versioned. Also (reviewer round 3, S1; line numbers approximate): the badge (~185); the intro (~336); the card schedules (~346, ~356, still 2:00 / 3:00 AM); the mc commands in Status and management (~375); the Backup Schedule timeline (~390-401: wrong times, and it frames the syncs as backups); the Media sync commands (~457-461, `mc ls`); Restore media from Ceph RGW (~528-533, `mc mirror`): under D6 it is the only recovery path, so it must also explain recovering a noncurrent version within 30 days |
| `docs/music-library-monitoring.html`, `docs/cluster.html`, `docs/index.html`, `docs/object-storage-design.html`, `docs/CLAUDE.md` | mc mentions (`docs/CLAUDE.md` has the "`mc` commands use no prefix" rule) |
| `tests/`, `scripts/restic/` | no use |

`docs/plans/` and `docs/incidents/` are history and stay, apart from status lines in the restic plan. Old READMEs in `faas-*` and `com.verticon.irouter` mention mc for retired MinIO projects; ignore them.

## Inventory: other sides (step 9 unless marked)

- **freshrss repo session:** `scripts/list-s3-objects.nu`, `scripts/delete-s3-objects.nu`, `justfile` (the `ceph-rgw` mc alias). Before `~/.mc` goes.
- **dotfiles session:**
  - `rclone/.teller-rclone-ceph.yml` (step 1).
  - Global devbox profile `devbox/.local/share/devbox/global/default/devbox.json`: `minio-client@latest` → `rclone@1.75.1`, then `devbox global install` on each host (mullet's untracked global lock still pins mc, so mc works there until an update).
  - `sync.nu`: remove `mc` from `PACKAGES` in the same commit that deletes `mc/`, or stow fails.
  - `stow -D mc` on every host that stowed it, then delete all of `mc/`, including the git-ignored `config.json` and `config.json.old` (live Ceph keys).
  - `bash/.bashrc` (mc completion); `devbox.json` and `justfile` (`setup-minio`); `krew/krew-plugins.txt` and the installed `kubectl-minio` plugin.
  - `CLAUDE.md`, `README.md` mc lines; `restic/restic/.teller-restic-trout.yml` and `.teller-restic-trout-archive.yml` (already on the restic plan's list).
- **USER (sudo), mullet:** reinstall the 4 unit files (step 7); delete `/usr/local/bin/mc` and `/usr/local/bin/mcli`.
- **USER (sudo), trout:** delete whichever of `mc` / `mcli` exist, after the grep check in step 9.
- **USER, no sudo, mullet:** `~/.mcli` (config with the old MinIO key and an older, different key for its `gcs`/`s3` aliases; a CA certificate; share lists).

## Not verified

- rclone uploads and deletes against RGW: the compares and real runs of steps 4-5 were clean but had nothing to transfer or delete.
- Contents: the bucket comparison was names and sizes, not hashes. `rclone check --download` would compare content but reads 87 GiB; optional.
- trout: `mc` and `mcli` are removed (step 9, 2026-12-27); the result of the unit and cron grep is not recorded here. For its MinIO server see the 2026-12-28 Log entry.
- Whether the older key that was in `~/.mcli` (deleted in step 9) is still valid.
- Incomplete multipart uploads in the buckets (mc lists 18 in music; about 0.6 GB beyond the current files; no rule expires them). `rclone cleanup` could remove them later; optional, not part of this change.

## Possible separate issue (not opened; user deciding)

Analyze jconlon's and cindy's data on red: what should be a restic backup and what a sync, overlap with mullet, schedules (cindy's backup is manual, one snapshot `c852e92c`), quota (301 of 500 GiB).

## Status

| Step | Who | Status |
|---|---|---|
| Research: credentials, sync design, inventory, plan | researcher | done 2026-12-23 |
| Decisions D1-D5 | user | done 2026-12-23 |
| Decision D6 (option B) | user | done 2026-12-23 |
| 1. Teller file | dotfiles session | done: created 2026-12-23 and in use (`~/dotfiles/rclone/.teller-rclone-ceph.yml`); committed in dotfiles `63fb932` |
| 2. rclone (and awscli2) in devbox | coder | done 2026-12-23, reviewed; committed in `ac05eb9` |
| 3. `scripts/media.nu`, recipes, `freshrss.nu` | coder | done 2026-12-23, reviewed (3 rounds), 43 local tests pass; committed in `4f17d17` |
| 4. Dry-run compare against both buckets | coder | done 2026-12-23, repeated 2026-12-24 01:42 EST: music 3209 checks, pictures 8120 checks, nothing to transfer, 0 deletes; `just media-check` 0 differences, no future mtimes |
| 5. First real run by hand | coder | real syncs done 2026-12-24 01:42-01:43 EST (both exit 0, nothing transferred or deleted; see Log). `ops freshrss update-review`: tested 2026-12-23 with `--review-file <scratch>`, output byte-identical to the real `review.md`; the real run wrote `review.md` on 2026-12-26 at 21:59 (recorded on #196) |
| 6. New units and timers | coder | done: implemented and reviewed 2026-12-23, committed in `4f17d17` and pushed |
| 7. Install units | user (sudo) | done 2026-12-24 about 02:06 EST: the 4 new units replaced the old mc ones; timers music 00:00, pictures 00:30 (one run each, `Persistent=true`). `pictures-sync.service` has run once from the new unit, exit 0; `music-sync.service` runs from it for the first time on 2026-12-25 00:00 |
| 8. Remove old scripts and `MC_HOST_ceph`, docs (after two good nights) | coder | done 2026-12-26, after the two good nights (see Log): both scripts and `MC_HOST_ceph` removed, docs moved to rclone and `awscli2` |
| 9. freshrss repo, dotfiles and host removals (after two good nights) | freshrss / dotfiles sessions, user | done 2026-12-27: the freshrss repo is off `mc` (2026-12-26, freshrss commit `cf59740`, pushed), and so is dotfiles; `mc`, `mcli` and the krew plugin `minio` removed from all hosts, mullet and trout included; the old `mc` config folders deleted. The next night's syncs (2026-12-28) exited 0 |
| 10. Old cloud keys | — | out of scope (D5) |

**Installed timers (checked 2026-12-24 02:07 EST):** mullet runs the new units; all 4 files in `/etc/systemd/system` are identical to `scripts/systemd/`. Next runs: music Fri 2026-12-25 00:00, pictures Fri 2026-12-25 00:30. The two nights for D2 were 2026-12-25 and 2026-12-26; both were good. The catch-up pictures run of 2026-12-24 02:06 does not count as a night (see Log).

**Next steps:** none; all steps are done and #196 is closed (2026-12-28).

## Log

- 2026-12-23: research done (rclone 1.76.1 not in devbox, buckets match local files, plain `rclone sync` would re-upload or copy about 87 GiB, freshrss repo uses mc); user decided D1-D5 and the scope rule (sync, not backup); this tracking file written; coder started steps 2-3.
- 2026-12-23: user chose option B (D6): no change to the music and pictures data or to restic; these folders have no backup today (restic excludes them), the real backup is #208 (on hold); scope rule and rollback wording fixed. Part A (steps 2, 3 and 6) implemented and reviewed in three rounds (round 3: nothing blocking), 43 local tests pass, not committed. Timers: music 00:00, pictures 00:30. Commit waits for the teller file and clean Ceph dry runs. Step 8 list for `docs/backups.html` extended (reviewer round 3, S1).
- 2026-12-24: first real rclone runs by hand on mullet (rclone 1.75.1), 01:42-01:43 EST, no old mc unit active. Fresh dry runs first: both exit 0, nothing to transfer or delete. Then `just media-sync music`: exit 0, 4 s, both passes 3209/3209 checks, 0 B transferred, 0 deletes, 0 errors; bucket 3209 objects, 72.368 GiB. `just media-sync pictures`: exit 0, 5 s, both passes 8120/8120 checks, 0 B transferred, 0 deletes, 0 errors; bucket 8120 objects, 14.865 GiB. `just media-check`: exit 0, 0 differences in both, no future mtimes. Because nothing had changed locally, these runs did not exercise a real upload or delete against Ceph. `ops freshrss update-review` (rest of step 5) was not run. The installed units are still the old mc ones: music at 00:00 and 02:00, pictures at 00:00 and 03:00.
- 2026-12-24, about 02:06 EST: step 7 done by the user on mullet: the 4 new units copied to `/etc/systemd/system`, both logs set to mode 640, `daemon-reload`, both timers restarted (both services were inactive). The restart fired `pictures-sync.service` at once: with `Persistent=true`, the last trigger (00:00, old timer) was before the new 00:30 slot, so systemd caught it up. Music was not caught up, because its last trigger (02:00:01, the old mc run) was after its 00:00 slot. Result of the pictures run (`ops media sync pictures`): 02:06:13 to 02:06:18, exit 0, both passes 8120/8120 checks, 0 B transferred, 0 deletes, no errors; bucket 8120 objects, 14.865 GiB. It proves that devbox, teller with jconlon's gcloud login, and rclone work under systemd. It does **not** count as one of the two good nights (D2): it was a catch-up set off by the install, and music did not run. As before, there was nothing to upload or delete.
- 2026-12-26: both scheduled nights were good (D2). 2026-12-25 and 2026-12-26, music at 00:00 and pictures at 00:30: all four runs exited 0 with nothing to transfer or delete (music 3209/3209 checks, pictures 8120/8120). `just media-check` on 2026-12-26: 0 differences in both, no future mtimes. The user approved step 8 the same day, and it was done: old scripts and `MC_HOST_ceph` removed, docs updated. The freshrss repo part of step 9 is done and pushed (`cf59740`).
- 2026-12-28: plan finished. Step 9 was done on 2026-12-27: dotfiles is off `mc`; `mc`, `mcli` and the krew plugin `minio` are removed from all hosts, mullet and trout included; the old `mc` config folders are deleted. The next night's syncs were good (2026-12-28 EST): music 00:00:01 to 00:00:15, pictures 00:30:01 to 00:30:09, both exit 0. `just media-check` that afternoon: music 3209 matching, pictures 8120 matching, 0 differences (names and sizes, not contents). Step 5's open item is done too: `ops freshrss update-review` wrote the real `review.md` on 2026-12-26 at 21:59, after the change to rclone (recorded on #196). trout's MinIO server: ports 9000 and 9001 refuse connections (checked 2026-12-28); the removal command of 2026-12-21 showed no error, but a separate check that its three files are gone (`/usr/local/bin/minio`, `/etc/default/minio`, the unit) is not recorded. #196 closed at the user's request.
