# Restic consolidation and MinIO retirement (#190, #196)

Tracking file for the remaining work on issue #190 and the MinIO retirement in #196. **#190 closed 2026-12-23** (completed); its follow-ups are listed under Status. Related: #194 (environment cleanup), #195 (whale backups), #157.

Times are mullet local time (EST) unless marked UTC.

## Done before 2026-12-21

- `just restic` runs restic by hand against Ceph through teller (#193).
- Unused restic scripts removed, docs corrected (#193, dotfiles !1).
- Ceph repository address on HTTPS: GSM `restic-repository-ceph` v2, `s3:https://s3.verticon.com/restic-backups`; good backup confirmed 2026-12-20.
- mullet's `/etc/environment` cut to PATH only (#194); checks passed 2026-12-21. Nightly backup check passed 2026-12-22 (03:00 run, snapshot `2926bde3`; credentials only from teller `.teller-restic-ceph.yml`). Task 6 done: the user deleted the backup `/root/environment.bak-2026-12-21` on 2026-12-29.

## Findings (research 2026-12-21)

- trout's repo: 34 snapshots, 208 GiB, all only there: mullet home 2021-12 to 2026-01, mudshark home 2021, mudshark dnsmasq config 2025-05, mullet `/etc` 2025-04.
- mullet MinIO `restic` bucket: an older copy of the same repo (same id), nothing trout lacks.
- A direct `restic copy` into `restic-backups` does not work well: different chunker polynomials (about 190 GiB added, no dedup), restic 0.16 takes only one set of S3 credentials, the PostgreSQL user's 500 GiB quota would reach about 92%, and nightly prune would delete most copied snapshots.
- One restic password opens all three repos; each repo has one key.
- The "old MinIO key" is the MinIO root login, shared by mullet and trout; `/etc/default/minio` on mullet is mode 644 (file removed 2026-12-21).
- mudshark (old ThinkPad, network DNS with ad/tracker blocking) has had no backup since 2025-05.

## Decision (user, 2026-12-21)

- Drop the whole history in trout's old restic repo (option C; replaces the earlier "keep only mudshark's old data" choice). Reasons:
  - Mullet's old home history (2021-12 to 2026-01) is not needed.
  - mudshark's 2021 home data (newest snapshot `6926b33f`, 2021-08-08, about 95 GiB of files: VirtualBox VMs, eclipse-workspaces, Documents, git with 127 repos, `.thunderbird` mail) was, the user believes, moved to mullet and has been in mullet's backups since. A folder-name check against mullet was offered; the user chose to skip it.
  - For mudshark (still running, now only the network's Pi-hole DNS) only its **current** configuration matters, and it works; its backup is #199. The 2025 dnsmasq snapshot (`830e107f`) and mullet's April 2025 `/etc` (`d01a7e37`) are not needed: they were restored locally for a moment and deleted again.
  - A read-only listing showed nothing of substance was deleted between the three 2021 mudshark snapshots.
- Retire the MinIO servers on mullet and trout; use Ceph RGW only.
- whale should be a fallback desktop for mullet.

## Plan

1. ~~Archive~~: cancelled 2026-12-21, the user dropped trout's history (see Decision); the runbook below is kept for reference only.
2. Retire MinIO (#196): data wiped and MinIO uninstalled on both hosts 2026-12-21; `mc` and `mcli` removed 2026-12-27; #196 closed 2026-12-28. Nothing in trout's or mullet's MinIO buckets was kept (#196 decisions comment of 2026-12-21).
   - ~~**USER:** delete trout's and mullet's MinIO `restic` buckets~~: done 2026-12-21. Work-project buckets deleted with `mc rb --force` (12 on mullet, 10 on trout); the rest, `restic` included, went with the `/data` wipe below.
   - ~~**USER (sudo):** stop and remove MinIO on both hosts~~: done 2026-12-21. `sudo systemctl disable --now minio` on mullet and trout; ports 9000 and 9001 closed on both (checked). `/data` (dedicated disk `/dev/sdb`, xfs, 932G, confirmed with `findmnt`) emptied with `mountpoint -q /data && sudo find /data -mindepth 1 -delete`: about 965 GiB removed (mullet 467 GiB, trout 498 GiB); still mounted, `/data` fstab line kept for reuse. `/usr/local/bin/minio`, `/etc/default/minio` and `/usr/lib/systemd/system/minio.service` removed, then `systemctl daemon-reload`; verified on mullet; trout printed no error, and its files are reported deleted (see below). The `chmod 600 /etc/default/minio` step is not needed any more.
   - ~~Keep `/usr/local/bin/mc` on mullet until the syncs use rclone~~: the syncs moved to rclone 2026-12-24; `mc` removed 2026-12-27.
   - ~~**USER (sudo):** delete `/usr/local/bin/mcli` on mullet and trout~~: done 2026-12-27.
   - trout's MinIO server: ports 9000 and 9001 on trout refuse connections (checked 2026-12-28); the removal command of 2026-12-21 showed no error, and for the three files (`/usr/local/bin/minio`, `/etc/default/minio`, the unit) the notes of dotfiles GitLab issue 23 have them ticked as deleted on mullet and trout (reported by the dotfiles team 2026-12-30; the issue was not read from here).
   - ~~**USER:** delete GSM `access-key-minio-lab`, `secret-key-minio-lab`, `restic-repository-trout`~~: done 2026-12-23 (all three NOT_FOUND). Of that family only `restic-password` (v2 enabled, v1 disabled) and `restic-repository-ceph` remain.
   - **USER (dotfiles session):** mostly done 2026-12-27, the two trout teller files removed 2026-12-30 (dotfiles cf76cc7); only the bookmark is left (follow-ups under Status). The list was: remove `.teller-restic-trout.yml`, `.teller-minio.yml`, the MinIO mc aliases, the `setup-minio` script and recipe, the MinIO doc lines, the `tuna:9000` bookmark and `~/.mcli`. Also remove the never-used `restic/restic/.teller-restic-trout-archive.yml` and its README section (committed in dotfiles 1067aef, merged as ca99bc3). Both trout teller files (`.teller-restic-trout.yml`, `.teller-restic-trout-archive.yml`) pinned `restic-password` v1 and stopped working when it was disabled (2026-12-23); the trout archive was dropped 2026-12-21, so they only needed deleting: done 2026-12-30, with the text about them (dotfiles cf76cc7).
   - Post-wipe checks: passed 2026-12-21. `just test` 20/20; ports 9000 and 9001 closed on mullet and trout; timers succeeded (their last runs were before the wipe); `just backup-status` shows latest snapshot `fdbd8eab`; `/data` empty; Ceph RGW lists the 6 buckets of `postgresql-backup-user`. First runs after the wipe passed 2026-12-22: music/pictures sync (00:00, and again at 02:00 / 03:00) and restic-backup (03:00, snapshot `2926bde3`) all exit 0; buckets unchanged (`music-library` 3209 objects, `pictures` 8120); no log mentions MinIO or `:9000` ([#196 comment](https://github.com/jconlon/ops-microk8s/issues/196#issuecomment-7964425433)).
   - #196 step 6 (replace `mc` with rclone): done, see the [rclone migration plan](2026-12-23-rclone-migration.md).
   - Small cleanup (found 2026-12-22; done 2026-12-24 with the new rclone timers, one `OnCalendar` each): each sync timer (`music-sync`, `pictures-sync`) had two `OnCalendar` lines (daily 00:00 plus 02:00 for music / 03:00 for pictures), so each sync ran twice a night; `systemctl list-timers` showed only the later run as last. Not a fault.
3. Done 2026-12-23. Rotate the password of the live Ceph repo (`restic-backups`) only (researcher's runbook). No archive or offline copy exists, so there is no second repo to rotate. Adding and removing keys changes the password, not the repo's master key: someone holding both the old password and a copy of the old key file could still decrypt existing data, and only a new repo changes that (accepted).
   - **3.1 USER:** done 2026-12-21 (v2 created 19:25 EST = 2026-12-22 00:25:40 UTC; non-empty, no CR/LF). Warning (resolved: v1 disabled in 3.4 on 2026-12-23): v1 had to stay enabled until 3.4; disabling it early broke every teller run pinned to v1 and the nightly backup (it happened once, right after v2 was created; v1 was re-enabled). As run: new version 2 of GSM `restic-password` (made in the vault). Create it from the vault on stdin, never as an argument: `gcloud secrets versions add restic-password --data-file=-` (pipe it from the vault CLI). If you must paste, put it all on one line so the shell cannot turn echo back on between commands (zsh resets the terminal modes before each command): `stty -echo; gcloud secrets versions add restic-password --data-file=-; stty echo`, then paste and end with Ctrl-D twice, no Enter (a pasted password is otherwise echoed to the terminal, its scrollback and any pane capture). If you press Ctrl-C there, run `stty echo` by hand. Check, printing no value: `gcloud secrets versions access 2 --secret=restic-password | wc -c` must be > 0, and `gcloud secrets versions access 2 --secret=restic-password | tr -dc '\r\n' | wc -c` must be 0. (restic trims whitespace from `--new-password-file`, but teller passes `RESTIC_PASSWORD` unchanged, so a trailing CR/LF would make 3.3's check fail. Length varies: check only non-empty and no CR/LF.) If a check fails, add a corrected version and use its number everywhere below.
   - **3.2 USER:** done 2026-12-22 (EST): new key `c710f2e6` (saved 14:49:35); extra key `debacd25` removed. Both passwords open the repo, exactly two keys: with v1 `aee07218` (`*`) and `c710f2e6`; with v2 `c710f2e6` (`*`) and `aee07218`. Cause of the extra key: a first paste of the whole block (with `#` comment lines) ran the guarded add once (14:48:11, key `debacd25`); the guard was in place, so it most likely held v2, but that was not proven, so it was treated as an extra key and removed. Lesson: paste and run the steps one at a time, and keep comment lines out of pasted command blocks. As run: add the new key, with `.teller-restic-ceph.yml` still on `restic-password` v1. Run it in zsh or bash (`<(...)` does not work in nushell), not between 02:55 and 03:30 EST (nightly backup). The password never appears on a command line or in the output. Why the guard and the proof: if `gcloud` runs inside `<(...)` and fails, restic 0.16.4 reads an empty file, adds a key with an **empty password**, prints "saved new key" and exits 0 (reproduced on a throwaway repo).
     1. Pre-check: exactly one key, `aee07218`. If there is a second key, remove it first (a failed earlier attempt may have added an empty-password key).

        ```bash
        CEPH=~/dotfiles/restic/restic/.teller-restic-ceph.yml
        teller run --config $CEPH -- restic --no-lock key list
        ```

     2. Guarded add (does nothing if v2 cannot be read or is empty). It reads v2 once and writes nothing to disk; `printf` is a shell builtin, so the password is in no argv. Do not run it under `set -x`.

        ```bash
        ( pw=$(gcloud secrets versions access 2 --secret=restic-password) && [ -n "$pw" ] && teller run --config $CEPH -- restic key add --new-password-file <(printf %s "$pw") )
        ```

     3. Proof with the **new** password (`--password-command` takes precedence over `RESTIC_PASSWORD`): two keys, with the `*` on the new id, not on `aee07218`.

        ```bash
        teller run --config $CEPH -- restic --no-lock --password-command 'gcloud secrets versions access 2 --secret=restic-password' key list
        ```

        If the proof fails, run the pre-check `key list` again (with v1). If it shows a second key, remove that id with `teller run --config $CEPH -- restic key remove <new id>`; never `aee07218`. Do not go to 3.3.
   - **3.3 USER:** done: steps 1-3 2026-12-22 (EST), step 4 2026-12-23. The repo has one key, `c710f2e6`, and only v2 opens it. Warning (resolved 2026-12-23: the re-pin is on dotfiles `main`): putting line 8 of `.teller-restic-ceph.yml` back to `versions/1` breaks every backup. Check passed: the first scheduled backup with v2, 2026-12-23 03:00 EST, exit 0, snapshot `e453d13d`. As run: only after the 2026-12-22 03:00 EST backup has succeeded, so that a failure of the #194 check has one cause (met: that backup succeeded, snapshot `2926bde3`). Stopping between 3.2 and 3.3 is safe (both keys work); do not stop between the re-pin and its `snapshots` check.
     1. Done 2026-12-22 (with `sed`; `grep` confirmed `versions/2`). Re-pin `RESTIC_PASSWORD` in `.teller-restic-ceph.yml` (line 8) to `restic-password/versions/2`. No other file needs it: the nightly units, the dotfiles recipes, `just restic` and `ops backup` all go through this one.
     2. Done 2026-12-22: 33 snapshots, latest `2926bde3` (2026-12-22 03:00:05). `teller run --config $CEPH -- restic --no-lock snapshots` with the re-pinned config proves that the new password opens the repo alone. If `snapshots` fails after the re-pin, put `versions/1` back at once and do not remove `aee07218` (this way back is gone since step 3).
     3. Done 2026-12-22: `aee07218` removed; `key list` shows only `c710f2e6` (`*`); `snapshots --latest 1` shows `2926bde3`. Only then `teller run --config $CEPH -- restic key remove aee07218`, and check `snapshots` and `key list` again: it must show only `c710f2e6`.
     4. Done 2026-12-23: dotfiles commit 8d81ca4 "restic: read restic-password version 2", merged to dotfiles `main` as 29600f1 (branch `restic-password-v2`). mullet's `~/dotfiles` is on `main` ca99bc3 = origin/main, clean. red's `~/dotfiles` is on `main` 29600f1, line 8 `versions/2`; red's only `restic-cindy` run (manual `just restic-cindy-backup`, no timer), snapshot `c852e92c` (2026-12-22 15:08, tag `cindy`), succeeded after the re-pin. Optional: `git pull` on red to ca99bc3 (README and the trout-archive config only). As planned: in dotfiles, commit only `restic/restic/.teller-restic-ceph.yml` and get it onto dotfiles `main`: dotfiles is on a work branch with other uncommitted changes, and since `aee07218` is removed, restoring the v1 line breaks every backup. Dotfiles `main` still pins `versions/1` (checked 2026-12-22), so restic from any other clone at `main` cannot open the repo until this lands and is pulled there. That includes red: `restic-cindy.nu` (backup of `/home/cindy`) runs from red's own `~/dotfiles` clone with this same file (red's clone itself not checked).
   - **3.4 USER:** done 2026-12-23: `gcloud secrets versions disable 1 --secret=restic-password`; `gcloud secrets versions list` shows v1 DISABLED, v2 ENABLED. Checked read-only before (2026-12-23): 3.3 step 4 on dotfiles `main` (8d81ca4 / 29600f1), red on v2, the 03:00 backup with v2 passed (exit 0, 03:00:04-03:12:18, snapshot `e453d13d`, parent `2926bde3`, 259.653 MiB added, no errors), no locks on the Ceph repo `e84a75d4`, only key `c710f2e6`. As a result the two trout teller files no longer worked (removed 2026-12-30, dotfiles cf76cc7; see item 2). Plan was: best after 3.3 step 4 is on dotfiles `main` and the 2026-12-23 03:00 EST backup has succeeded with v2. Disabling v1 then breaks only the two trout teller files in dotfiles that still pin v1 (`.teller-restic-trout.yml` and `.teller-restic-trout-archive.yml`, untracked at the time), and both are being deleted. As planned: only then disable `restic-password` v1, after the MinIO repos are gone as well (done 2026-12-21): besides the Ceph repo, only trout's and mullet's MinIO repos used it. Precondition: the Ceph repo's `key list` no longer shows the v1 key `aee07218` (met 2026-12-22), and MinIO is gone (met 2026-12-21: both MinIO servers wiped and uninstalled).
4. mudshark: new issue for a nightly restic backup of its DNS config to Ceph, and a plain DNS fallback on the router.
5. Own Ceph S3 user for restic backups (mullet, whale, mudshark), apart from the PostgreSQL / Kafka Connect user. Make a new user for this; do not bring back `app-backup-user` (removed from this repo 2026-12-31, see Log).
6. whale as mullet fallback (#195): dotfiles keeps the setup the same; a scheduled job on whale restores mullet's latest Ceph snapshot (or rsyncs mullet's home); whale gets its own nightly backup.

Credential creation, data deletion and sudo steps are the user's. Workers write files and run checks.

## Status

| Step | Who | Status |
|---|---|---|
| Research: repos, quota, keys, rotation runbook | researcher | done 2026-12-21 |
| Research: MinIO versions and upstream status, mudshark DNS software | researcher | done 2026-12-21 |
| 1. Archive bucket, credentials, mirror, check, forget | coder (prep) + user (credentials) | cancelled 2026-12-21 (history dropped) |
| `chmod 600 /etc/default/minio` on mullet and trout | user | not needed: MinIO removed 2026-12-21 |
| 2. Retire MinIO | user + worker | data wiped and MinIO uninstalled 2026-12-21; GSM secrets deleted 2026-12-23; `mc` and `mcli` removed from all hosts 2026-12-27, after the move to rclone; #196 closed 2026-12-28; trout's MinIO files reported deleted (dotfiles issue 23, Plan item 2); the two trout teller files removed from dotfiles 2026-12-30 (cf76cc7), a bookmark is left (follow-ups below); post-wipe checks passed 2026-12-21, first nightly runs passed 2026-12-22; double `OnCalendar` on the sync timers gone since 2026-12-24 |
| 3. Rotate the Ceph repo password, then disable `restic-password` v1 | user + worker | done 2026-12-23: 3.1 2026-12-21; 3.2 2026-12-22 (new key `c710f2e6`); 3.3 steps 1-3 2026-12-22 (v2 pinned, old key `aee07218` removed), step 4 2026-12-23 (re-pin on dotfiles `main`, 8d81ca4 / 29600f1); 2026-12-23 03:00 EST backup with v2 passed (snapshot `e453d13d`); 3.4 2026-12-23 (v1 disabled) |
| 4. mudshark issue | documenter | done: #199 opened |
| 5. Restic S3 user | coder | not started |
| 6. #195 widened for the whale fallback | documenter | done: #195 widened |
| Close #190 | documenter | done 2026-12-23: closed as completed ([closing comment](https://github.com/jconlon/ops-microk8s/issues/190#issuecomment-8006915075)) |

Follow-ups after closing #190, and where they are tracked:

- `/root/environment.bak-2026-12-21` on mullet: deleted by the user 2026-12-29 (#194 task 6).
- `mcli` on mullet and trout: deleted 2026-12-27 (#196, closed 2026-12-28). trout's MinIO server: ports 9000 and 9001 on trout refuse connections (checked 2026-12-28); the removal command of 2026-12-21 showed no error, and for the three files (`/usr/local/bin/minio`, `/etc/default/minio`, the unit) the notes of dotfiles GitLab issue 23 have them ticked as deleted on mullet and trout (reported by the dotfiles team 2026-12-30; the issue was not read from here).
- rclone (#196 step 6): done 2026-12-24; `mc` deleted from all hosts 2026-12-27 (#196).
- Dotfiles (under #196): off `mc` since 2026-12-27: the `mc/` package, `setup-minio`, the krew plugin `minio` and the old config folders are gone, and rclone replaces `mc`. `restic/restic/.teller-restic-trout.yml` and `restic/restic/.teller-restic-trout-archive.yml`: removed 2026-12-30 with the text about them (dotfiles cf76cc7, on `main`). Still there (checked in mullet's clone 2026-12-30): the Brave bookmark `http://tuna:9000/minio/audio/`.

## Log

- 2026-12-21: research done (task m-kshaxv3d-726dafef4a034d2c); user chose the plan above; MinIO/mudshark research delegated (task m-kshaxv3d-81c534f78106683b).
- 2026-12-21: step 1 runbook written (task m-kshaxv3d-4df8b02c8b900e63); teller config `.teller-restic-trout-archive.yml` added in dotfiles; nothing run against the archive yet.
- 2026-12-21: review fixes (task m-kshaxv3d-48245f73a89e0d6e): `--expand-environment=no` on every `systemd-run`; archive key rotation added to Plan item 3 before `restic-password` v1 is disabled; step 2 uses `user info`; three concrete restore files; protection of the only copy and the CephObjectStoreUser prune risk added to the proof list.
- 2026-12-21: second review fixes (task m-kshaxv3d-5be1f357c470f38f): Plan 3.2/3.3b rotate the offline copy's key too, and 3.4 names it in its precondition; step 8 `restore_cmp` checks both dump exit codes and non-emptiness (stop on `FAILED`); 3.1 creates the new password on stdin and checks it for CR/LF; proof item 5 says where the offline copy may sit and how to mirror it.
- 2026-12-21: read-only listing of the mudshark snapshots in trout's repo (task m-kshaxv3d-3d12edd1e471f3cf): nothing of substance deleted between the three 2021 home snapshots.
- 2026-12-21: user decided to drop trout's whole history (Decision above); step 1 cancelled, Plan items 2 and 3 updated. The small local restores of `830e107f` and `d01a7e37` were deleted again.
- 2026-12-21: versioning enabled on the `music-library` and `pictures` buckets with 30-day noncurrent-version expiry (recorded in #201).
- 2026-12-21: #200 closed (db1678f); #201 opened.
- 2026-12-21: #196 work-project buckets deleted with `mc rb --force` (12 on mullet, 10 on trout); no media kept, nothing copied to Ceph (four files with no other copy knowingly dropped, listed in the #196 decisions comment).
- 2026-12-21: MinIO stopped and disabled on mullet and trout (ports 9000/9001 closed); `/data` emptied on both (about 965 GiB), disks kept mounted for reuse; MinIO binary, `/etc/default/minio` and unit removed, `daemon-reload` (trout: user confirming). Plan 3.4's "MinIO is gone" precondition met.
- 2026-12-21: post-wipe checks (`just test`, timers): pending.
- 2026-12-21: post-wipe checks passed (task m-kshaxv3d-8d3b6c23500334d5; results in Plan item 2). First music/pictures (00:00) and restic-backup (03:00) runs after the wipe: pending.
- 2026-12-21: read-only pre-check for the password change (task m-kshaxv3d-6a19b62edb379113): one repo key, `aee07218` (jconlon@mullet, 2026-01-10), opened with v1; only `.teller-restic-ceph.yml` needs the re-pin (the two trout teller files also pin v1 but are being deleted); no `RESTIC_*` variables in mullet's environment; no restic job or lock active. Finding: a failed `gcloud` inside `<(...)` makes restic 0.16.4 add an empty-password key and exit 0, so 3.2 got a guard and a proof.
- 2026-12-21: GSM `restic-password` v2 created (19:25 EST = 2026-12-22 00:25:40 UTC). v1 was disabled by mistake right after and re-enabled by the user before the 2026-12-22 03:00 EST backup; both versions are enabled now. v2 does not open the repo until 3.2.
- 2026-12-22: first nightly runs after the MinIO wipe passed (read-only check, task m-kshaxv3d-c6452538fa04e635). music-sync 00:00 and 02:00, pictures-sync 00:00 and 03:00: exit 0, 0 B, buckets unchanged (3209 / 8120 objects). restic-backup 03:00: exit 0, 13 min 32 s, snapshot `2926bde3` (parent `fdbd8eab`), 403.4 MiB added; credentials only from teller (#194 nightly check passed). No log mentions MinIO or `:9000`; `just test-suite storage` passed. Side finding: double `OnCalendar` on both sync timers (Plan item 2). Posted on #196: https://github.com/jconlon/ops-microk8s/issues/196#issuecomment-7964425433
- 2026-12-22: Plan 3.2 done (user, zsh on mullet, repo `e84a75d4` on Ceph; times EST). A first paste of the 3.2 commands, which contained `#` comment lines, ran the guarded add once at 14:48:11 and created key `debacd25` (guard in place, most likely v2, not proven; treated as an extra key). Second run: pre-check showed `aee07218` (`*`) and `debacd25`; guarded add saved `c710f2e6` at 14:49:35; proof with v2 listed three keys, `*` on `c710f2e6`. Cleanup: `restic key remove debacd25`. Then `key list` with v1: `aee07218` (`*`), `c710f2e6`; with v2: `c710f2e6` (`*`), `aee07218`. Lesson: paste and run steps one at a time, no comment lines in pasted blocks. `.teller-restic-ceph.yml` line 8 still `versions/1`; 3.3 next (precondition met, snapshot `2926bde3`); in 3.3 step 3 remove `aee07218`, after which `key list` must show only `c710f2e6`.
- 2026-12-22: Plan 3.3 steps 1-3 done (user, zsh on mullet, repo `e84a75d4` on Ceph; EST). Line 8 of `.teller-restic-ceph.yml` re-pinned to `restic-password/versions/2`; with it `snapshots` listed 33 snapshots, latest `2926bde3` (03:00:05), so v2 alone opens the repo; `restic key remove aee07218`; `key list` then shows only `c710f2e6` (`*`). Going back to `versions/1` now breaks every backup. Open: step 4, commit that file onto dotfiles `main` (user). Pending: first scheduled backup with v2, 2026-12-23 03:00 EST. Then 3.4 (disable v1; precondition met, not done).
- 2026-12-23: Plan item 3 done. Read-only checks (researcher): 3.3 step 4 on dotfiles `main` (8d81ca4, merged 29600f1; mullet `~/dotfiles` on ca99bc3 = origin/main, clean; red on 29600f1 with `versions/2`, its `restic-cindy` snapshot `c852e92c` succeeded after the re-pin); 03:00 restic-backup with v2: exit 0, 03:00:04-03:12:18, snapshot `e453d13d` (parent `2926bde3`), 259.653 MiB added; no locks on repo `e84a75d4`, only key `c710f2e6`. Then the user disabled GSM `restic-password` v1 (3.4); `versions list`: v1 DISABLED, v2 ENABLED. The two trout teller files in dotfiles (still on v1) no longer work; their removal is in the dotfiles cleanup (item 2). Minor: ssh to red by IP (192.168.0.115) fails host key verification; the `red` alias works.
- 2026-12-23: close-out check (researcher, read-only): GSM `access-key-minio-lab`, `secret-key-minio-lab`, `restic-repository-trout` NOT_FOUND (deleted by the user). `/usr/local/bin/mc` on mullet is used by both sync units, so it stays until rclone; `mcli` unused. trout not confirmed (ssh refused). #190 boxes ticked and #190 closed as completed (documenter, [closing comment](https://github.com/jconlon/ops-microk8s/issues/190#issuecomment-8006915075)); #196 Still open list corrected ([comment](https://github.com/jconlon/ops-microk8s/issues/196#issuecomment-8006913921)).
- 2026-12-30: dotfiles cf76cc7 (on `main`) removed `.teller-restic-trout.yml`, `.teller-restic-trout-archive.yml` and the text about them. The dotfiles team also reported that the notes of dotfiles GitLab issue 23 have trout's and mullet's MinIO files ticked as deleted (issue not read from here). Plan item 2 and Status updated; the `tuna:9000` Brave bookmark is still open.
- 2026-12-31: RGW user `app-backup-user` removed from this repo (`rook-ceph/object-storage/app-user.yaml` deleted). It was made 2026-01-08 (0734523) for general application backups and, per the RGW usage log, never used; it owns no buckets. Its last planned use, the trout archive, was dropped 2026-12-21. When the change is pushed, the ArgoCD app `ceph-object-storage` prunes the CephObjectStoreUser, and Rook then removes the RGW user and its Secret. The restic user of Plan item 5 should be a new one, with its own name, quota and keys. Proof list item 6 of the runbook below corrected: a prune does not delete a user's buckets.

## Step 1 runbook: archive

> **Not used:** on 2026-12-21 the user decided to drop trout's history (see Decision). Kept for reference. The two teller configs it uses (`.teller-restic-trout.yml`, `.teller-restic-trout-archive.yml`) were removed from dotfiles 2026-12-30 (cf76cc7), so its commands no longer run as written. The RGW user `app-backup-user`, which the text below still describes, was removed from this repo 2026-12-31 (see Log).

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

### What allows deleting trout's and mullet's buckets later (step 2, not part of this step) — no longer applies: history dropped 2026-12-21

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
6. If the ArgoCD app `ceph-object-storage` ever prunes the `app-backup-user` CephObjectStoreUser (manifest removed or renamed), Rook asks Ceph to remove the RGW user that owns the archive. This does not delete its bucket (corrected 2026-12-31): per the Rook v1.15.8 and Ceph 18.2.4 source, Ceph refuses to remove a user that owns buckets, so the CephObjectStoreUser hangs in Terminating and no data is lost. Had the archive been made, the manifest would have had to stay until the archive was moved to another user.

mullet's MinIO `restic` bucket is an older copy of the same repository with nothing trout lacks (Findings above), so the same proof covers it.
