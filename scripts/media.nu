#!/usr/bin/env nu

# Media library sync: ~/Music and ~/Pictures/pictures → Ceph RGW buckets (#196)
#
# This is a SYNC, not a backup. The buckets music-library and pictures are a
# mirror of the local folders, read by Jellyfin and other clients: a file
# deleted or damaged locally is deleted or damaged in the bucket on the next
# run. There is NO backup of these folders today: restic excludes ~/Music and
# ~/Pictures (dotfiles restic/restic/restic-excludes.txt); a real backup is
# planned in #208. Bucket versioning keeps overwritten and deleted objects for
# 30 days; that is only an undo window for a bad sync.
#
# Usage:
#   ops media sync music --dry-run
#   ops media sync pictures
#   ops media check
#
# Credentials: rclone's remote `ceph` is defined only by environment variables,
# never by an rclone.conf. The non-secret fields are set here (RCLONE_CEPH_ENV);
# the access key and secret key come from Google Secret Manager through the
# dotfiles teller file RCLONE_TELLER (GSM access-key-ceph-lab /
# secret-key-ceph-lab, the shared RGW user postgresql-backup-user, D3 of #196).
# teller 1.5.6 passes the child only HOME, PATH, USER (plus PWD, SHLVL) and the
# secrets, so the non-secret fields go through `env` after `teller run`, not
# through with-env.
#
# Exit codes: teller 1.5.6 turns every non-zero child exit into 1, so rclone
# runs inside a small `sh -c` wrapper that writes rclone's exit code to a temp
# file (path in argv, not a secret); media-rclone-teller reads it back. No code
# in the file means no exit code was recorded: teller failed (gcloud login,
# GSM, teller file) or the run was interrupted.
#
# Testing without Ceph or keys: set BOTH OPS_MEDIA_TEST_SRC (source folder) and
# OPS_MEDIA_TEST_DEST (a local directory under /tmp or $TMPDIR). rclone then
# runs without teller and never touches Ceph. OPS_MEDIA_TEST_SRC without
# OPS_MEDIA_TEST_DEST is refused, and so is a TEST_DEST outside /tmp / $TMPDIR.
# In test mode only, OPS_MEDIA_TEST_TELLER_CONFIG=<teller file> runs rclone
# through teller with that file (e.g. one with `providers: {}`), to test the
# exit-code wrapper. Example:
#   OPS_MEDIA_TEST_SRC=/tmp/src OPS_MEDIA_TEST_DEST=/tmp/dst ops media sync music

const RCLONE_TELLER = "/home/jconlon/dotfiles/rclone/.teller-rclone-ceph.yml"

const RCLONE_CEPH_ENV = [
    "RCLONE_CONFIG_CEPH_TYPE=s3"
    "RCLONE_CONFIG_CEPH_PROVIDER=Ceph"
    "RCLONE_CONFIG_CEPH_ENDPOINT=https://s3.verticon.com"
    "RCLONE_CONFIG_CEPH_NO_CHECK_BUCKET=true"
    "RCLONE_CONFIG_CEPH_ENV_AUTH=false"
]

# Runs inside `teller run`: $1 = exit-code file, the rest = the command.
const MEDIA_RC_WRAPPER = 'rc_file=$1; shift; "$@"; rc=$?; printf %s "$rc" > "$rc_file"; exit $rc'

const MEDIA_TARGETS = {
    music:    { src: "/home/jconlon/Music",            bucket: "music-library", max_delete: 120, unit: "music-sync" }
    pictures: { src: "/home/jconlon/Pictures/pictures", bucket: "pictures",      max_delete: 250, unit: "pictures-sync" }
}

const MEDIA_MAX_DELETE_SIZE = "5G"

# Per pass, nightly. Overwritten objects become noncurrent versions (30 days)
# that count against the shared 500 GiB RGW quota (restic, PostgreSQL too).
const MEDIA_MAX_TRANSFER = "20G"

# Exit code of `ops media sync` when another run holds the target's lock
const MEDIA_LOCK_BUSY = 75

# Path of the ops entry point, for the re-exec under flock
const MEDIA_OPS = (path self | path dirname | path dirname | path join "ops")

# Hidden files and everything under hidden folders, at any depth
const MEDIA_EXCLUDES = ["--exclude" ".*" "--exclude" ".*/**"]

def media-log [msg: string] {
    print $"[(date now | format date '%Y-%m-%d %H:%M:%S')] ($msg)"
}

# Fail unless a test destination is a local path under /tmp or $TMPDIR
def media-check-test-dest [dest: string] {
    let tmpdir = ($env.TMPDIR? | default "")
    let tmp_real = (if ($tmpdir | str starts-with "/") { ^realpath -m -- $tmpdir | str trim } else { "" })
    let roots = (["/tmp"] | append (if $tmp_real != "" and $tmp_real != "/" { [$tmp_real] } else { [] }))
    # realpath -m resolves every existing part of the path (path expand only
    # resolves symlinks when the whole path exists), so /tmp/x/link-to-home/new
    # is checked as /home/.../new. The caller uses the resolved path.
    let resolved = (if ($dest | str starts-with "/") { ^realpath -m -- $dest | str trim } else { "" })
    if not (($resolved != "") and ($roots | any { |r| $resolved | str starts-with $"($r)/" })) {
        error make { msg: $"OPS_MEDIA_TEST_DEST ($dest) is not a local path under ($roots | str join ' or '): refusing \(test mode never writes elsewhere\)" }
    }
    $resolved
}

# Resolve a target name to its source folder, destination and limits,
# applying the OPS_MEDIA_TEST_* overrides (see the header).
def media-target [name: string] {
    let t = ($MEDIA_TARGETS | get -i $name)
    if $t == null {
        error make { msg: $"unknown media target '($name)': use one of ($MEDIA_TARGETS | columns | str join ', ')" }
    }
    for old in [OPS_MEDIA_SRC OPS_MEDIA_DEST] {
        if ($env | get -i $old) != null {
            error make { msg: $"($old) is no longer used: the test overrides are OPS_MEDIA_TEST_SRC and OPS_MEDIA_TEST_DEST \(both required\). Unset ($old)." }
        }
    }
    let src_o    = ($env.OPS_MEDIA_TEST_SRC? | default "")
    let dest_o   = ($env.OPS_MEDIA_TEST_DEST? | default "")
    let teller_o = ($env.OPS_MEDIA_TEST_TELLER_CONFIG? | default "")
    if $src_o != "" and $dest_o == "" {
        error make { msg: "OPS_MEDIA_TEST_SRC is set without OPS_MEDIA_TEST_DEST: refusing to sync a test source into Ceph" }
    }
    if $teller_o != "" and $dest_o == "" {
        error make { msg: "OPS_MEDIA_TEST_TELLER_CONFIG is set without OPS_MEDIA_TEST_DEST: it is honoured only in test mode" }
    }
    let test = ($dest_o != "")
    let dest_r = (if $test { media-check-test-dest $dest_o } else { "" })
    $t | merge {
        name:   $name
        src:    (if $src_o != "" { $src_o } else { $t.src })
        dest:   (if $test { $dest_r } else { $"ceph:($t.bucket)" })
        test:   $test
        teller: (if not $test { $RCLONE_TELLER } else if $teller_o != "" { $teller_o } else { null })
        lock:   (if $test { $"($dest_r).lock" } else { $env.HOME | path join ".cache" $"ops-media-($name).lock" })
    }
}

# Fail with a clear message if a teller file is missing
def media-require-teller [config: string] {
    if not ($config | path exists) {
        error make { msg: $"teller file ($config) not found: it holds the Ceph key mapping for rclone \(dotfiles repo, rclone/.teller-rclone-ceph.yml\)" }
    }
}

# Run rclone inside `teller run` and return rclone's own exit code, or -1 if
# no exit code was recorded (teller failed or the run was interrupted;
# teller's own exit code is always 0 or 1).
# Output streams to stdout/stderr (the log). Used by freshrss.nu too.
def media-rclone-teller [config: string, args: list<string>] {
    media-require-teller $config
    let rc_file = (mktemp -t ops-media-rc.XXXXXX)
    try {
        ^teller run --config $config -- sh -c $MEDIA_RC_WRAPPER sh $rc_file env ...$RCLONE_CEPH_ENV rclone --config "" ...$args
    } catch { }
    let raw = (try { open --raw $rc_file | into string | str trim } catch { "" })
    rm -f $rc_file
    if not ($raw =~ '^[0-9]+$') {
        print -e $"ERROR: no exit code recorded \(teller failed or the run was interrupted\): check the gcloud login and ($config)"
        return (-1)
    }
    $raw | into int
}

# Run rclone for a target and return its exit code (-1 = no exit code recorded).
# `--config ""` makes rclone ignore any rclone.conf: the remote is env-only.
def media-rclone [t: record, args: list<string>] {
    if $t.teller == null {
        try { ^rclone --config "" ...$args; 0 } catch { $env.LAST_EXIT_CODE }
    } else {
        media-rclone-teller $t.teller $args
    }
}

# Visible files under a folder (hidden files and folders pruned, relative to
# the folder itself); extra find tests go before -print.
def media-find-visible [src: string, tests: list<string>, --first] {
    let quit = (if $first { ["-quit"] } else { [] })
    ^find $src -mindepth 1 -name '.*' -prune -o -type f ...$tests -print ...$quit | lines
}

# Fail unless the source is a directory holding at least one visible file.
# Guards against a missing or unmounted folder emptying the bucket.
def media-check-source [src: string] {
    if not ($src | path exists) {
        error make { msg: $"source ($src) does not exist: refusing to sync" }
    }
    if ($src | path type) != "dir" {
        error make { msg: $"source ($src) is not a directory: refusing to sync" }
    }
    if (media-find-visible $src [] --first | is-empty) {
        error make { msg: $"source ($src) has no visible files: refusing to sync (an empty source would delete the whole bucket)" }
    }
}

# Log a failed pass; returns the exit code for `exit`
def media-report-failure [pass: string, code: int, t: record, max_delete: int, max_transfer: string] {
    if $code == -1 {
        media-log $"ERROR: ($pass): no exit code recorded \(teller failed or the run was interrupted; see above\)"
        return 1
    }
    if $code == 7 {
        media-log $"ERROR: ($pass) stopped with rclone exit 7 \(fatal error\). Most likely the delete guard was hit: more than ($max_delete) objects or ($MEDIA_MAX_DELETE_SIZE) to delete. Up to ($max_delete) objects may already be deleted \(kept 30 days as noncurrent versions\). Check the log above; if the deletes are intended, run by hand: ops media sync ($t.name) --dry-run --max-delete <N>, then without --dry-run."
    } else if $code == 8 {
        media-log $"ERROR: ($pass) stopped with rclone exit 8: the transfer guard was hit \(more than ($max_transfer) to upload in one pass\). Part of it may already be uploaded; overwritten objects stay 30 days as noncurrent versions and count against the shared 500 GiB quota. Check the log above; if the change is intended, run by hand: ops media sync ($t.name) --dry-run, then with --max-transfer <size>."
    } else {
        media-log $"ERROR: ($pass) failed with rclone exit ($code)"
    }
    $code
}

# Mirror a local media folder into its Ceph bucket (sync, not backup)
#
# Two passes, so that no rclone mtime metadata is needed on the existing
# objects (a plain `rclone sync` would re-upload or server-side copy most of
# them on the first run):
#   1. rclone sync --size-only: new files, size changes and deletes, with a
#      delete guard (--max-delete, --max-delete-size 5G).
#   2. rclone copy --update --use-server-modtime --no-update-modtime: same-size
#      edits (e.g. FLAC tag changes) whose local mtime is newer than the
#      upload. Never deletes, and never server-side copies only to fix a time.
# Both passes stop at --max-transfer (default 20G each, rclone exit 8).
# Hidden files and hidden folders are skipped. Exits non-zero if either pass
# fails; pass 2 does not run if pass 1 failed. One run per target at a time
# (flock on ~/.cache/ops-media-<target>.lock); a second run exits 75, which
# counts as a failure on purpose so a skipped night shows up.
#
# Delete guard: rclone deletes up to --max-delete objects, then stops with exit
# code 7. Deleted objects stay as noncurrent versions for 30 days. For a larger
# intended clean-up, run by hand with a higher --max-delete (after --dry-run).
#
# Usage:
#   ops media sync music --dry-run
#   ops media sync pictures
#   ops media sync music --max-delete 500
#   ops media sync pictures --max-transfer 200G
#
def "main media sync" [
    target: string            # music or pictures
    --dry-run (-n)            # show what would change, change nothing
    --max-delete: int         # most objects pass 1 may delete (default: music 120, pictures 250)
    --max-transfer: string    # most data each pass may upload (default 20G)
] {
    let t = (media-target $target)

    # Hold the target's lock for both passes: re-run this command under flock.
    if ($env.OPS_MEDIA_LOCK_HELD? | default "") != $t.lock {
        mkdir ($t.lock | path dirname)
        let fwd = (
            [$target]
            | append (if $dry_run { ["--dry-run"] } else { [] })
            | append (if $max_delete != null { ["--max-delete" ($max_delete | into string)] } else { [] })
            | append (if $max_transfer != null { ["--max-transfer" $max_transfer] } else { [] })
        )
        let code = (try {
            with-env { OPS_MEDIA_LOCK_HELD: $t.lock } {
                ^flock -n -E $MEDIA_LOCK_BUSY $t.lock $nu.current-exe $MEDIA_OPS media sync ...$fwd
            }
            0
        } catch { $env.LAST_EXIT_CODE })
        if $code == $MEDIA_LOCK_BUSY {
            media-log $"ERROR: another ($t.name) sync is running \(lock ($t.lock) is held\): not starting a second one"
        }
        exit $code
    }

    let max_delete = ($max_delete | default $t.max_delete)
    let max_transfer = ($max_transfer | default $MEDIA_MAX_TRANSFER)
    let dry = (if $dry_run { ["--dry-run"] } else { [] })

    media-log $"Starting ($t.name) sync \(mirror, not a backup\)(if $dry_run { ' — DRY RUN' } else { '' })"
    media-log $"Source: ($t.src)"
    media-log $"Destination: ($t.dest)"
    media-check-source $t.src
    if $t.teller != null { media-require-teller $t.teller }

    let common = (["-v" "--fast-list" "--max-transfer" $max_transfer] | append $MEDIA_EXCLUDES | append $dry)

    media-log $"Pass 1: rclone sync --size-only \(--max-delete ($max_delete), --max-delete-size ($MEDIA_MAX_DELETE_SIZE), --max-transfer ($max_transfer)\)"
    let pass1 = (media-rclone $t (
        ["sync" $t.src $t.dest "--size-only" "--max-delete" ($max_delete | into string) "--max-delete-size" $MEDIA_MAX_DELETE_SIZE]
        | append $common
    ))
    if $pass1 != 0 {
        let code = (media-report-failure "pass 1 (sync)" $pass1 $t $max_delete $max_transfer)
        media-log "Pass 2 skipped"
        exit $code
    }

    media-log $"Pass 2: rclone copy --update --use-server-modtime --no-update-modtime \(--max-transfer ($max_transfer)\)"
    let pass2 = (media-rclone $t (
        ["copy" $t.src $t.dest "--update" "--use-server-modtime" "--no-update-modtime"]
        | append $common
    ))
    if $pass2 != 0 {
        exit (media-report-failure "pass 2 (copy)" $pass2 $t $max_delete $max_transfer)
    }

    if not $dry_run {
        media-log "Storage usage:"
        let size = (media-rclone $t ["size" $t.dest "--fast-list"])
        if $size != 0 { media-log $"WARN: rclone size failed with exit ($size) \(sync itself succeeded\)" }
    }
    media-log $"($t.name) sync finished successfully"
}

# Read-only: compare local folders with their buckets and show the sync timers
#
# Runs `rclone check --size-only` both ways (it reports files missing on
# either side and size differences; the same name and size rule as pass 1 of
# the sync), with the same hidden-file excludes, then shows the last result of
# the music-sync / pictures-sync timers and services. Warns on local files
# with an mtime in the future (pass 2 would upload them again every night).
# Changes nothing. Returns a summary table; exits non-zero if any check found
# differences or failed.
#
# Usage:
#   ops media check
#   ops media check pictures
#
def "main media check" [
    target?: string           # music or pictures (default: both)
] {
    let names = (if $target == null { $MEDIA_TARGETS | columns } else { [$target] })

    # Resolve every target first (eager `for`, not a lazy `each`), so a refused
    # override stops the command with its own message before anything runs.
    mut targets = []
    for name in $names { $targets = ($targets | append (media-target $name)) }

    mut results = []
    for t in $targets {
        print $"=== ($t.name): ($t.src) ↔ ($t.dest) ==="
        let future = (try { media-find-visible $t.src ["-newermt" "now"] } catch { [] })
        if not ($future | is-empty) {
            print $"WARN: ($future | length) local file\(s\) have an mtime in the future; pass 2 uploads them again every night \(fix with touch\):"
            for f in ($future | first 10) { print $"  ($f)" }
        }
        let code = (media-rclone $t (
            ["check" $t.src $t.dest "--size-only" "--fast-list"] | append $MEDIA_EXCLUDES
        ))
        print ""
        let check = (if $code == 0 { "in sync" } else if $code == 1 { "DIFFERENCES" } else if $code == -1 { "error (no exit code: teller failed or interrupted)" } else { $"error \(exit ($code)\)" })
        $results = ($results | append { target: $t.name, check: $check, future_mtime: ($future | length), exit: $code })
    }

    print "=== Sync timers ==="
    let props = [Id ActiveState SubState Result NextElapseUSecRealtime LastTriggerUSec ExecMainStatus ExecMainExitTimestamp]
    let units = ($names | each { |n| $MEDIA_TARGETS | get $n | get unit } | each { |u| [$"($u).timer" $"($u).service"] } | flatten)
    let shown = (
        ^systemctl show ...$units $"--property=($props | str join ',')"
        | split row "\n\n"
        | each { |block| $block | lines | where { |l| $l =~ '=' } | parse "{key}={value}" | transpose -r -d }
    )
    $names | each { |n|
        let u = ($MEDIA_TARGETS | get $n | get unit)
        let timer = ($shown | where Id == $"($u).timer" | first)
        let svc   = ($shown | where Id == $"($u).service" | first)
        {
            unit:         $u
            timer:        $"($timer.ActiveState) \(($timer.SubState)\)"
            last_trigger: ($timer.LastTriggerUSec? | default "n/a")
            next_trigger: ($timer.NextElapseUSecRealtime? | default "n/a")
            last_result:  ($svc.Result? | default "n/a")
            exit_status:  ($svc.ExecMainStatus? | default "n/a")
            finished:     ($svc.ExecMainExitTimestamp? | default "n/a")
        }
    } | each { |r| print ($r | table) }

    print ($results | table)
    if ($results | any { |r| $r.exit != 0 }) { exit 1 }
}
