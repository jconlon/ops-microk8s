#!/usr/bin/env nu

# Restic backup commands (mullet's home directory → Ceph RGW)
#
# Usage:
#   ops backup status
#   ops backup restic snapshots

const RESTIC_TELLER = "~/dotfiles/restic/restic/.teller-restic-ceph.yml"

# Show the restic backup timer/service state and the latest snapshots
#
# Reads the restic-backup timer and service state from systemd, then lists the
# latest snapshots from the Ceph repository. Repository credentials come from
# the dotfiles teller config, so nothing secret goes on the command line.
#
# Usage:
#   ops backup status
#   ops backup status --latest 10
#
def "main backup status" [
    --latest (-n): int = 5   # number of latest snapshots to show
] {
    let props = [Id ActiveState SubState Result NextElapseUSecRealtime LastTriggerUSec ExecMainStatus ExecMainExitTimestamp]
    let units = (
        ^systemctl show restic-backup.timer restic-backup.service $"--property=($props | str join ',')"
        | split row "\n\n"
        | each { |block|
            $block | lines | where { |l| $l =~ '=' } | parse "{key}={value}" | transpose -r -d
        }
    )
    let timer   = ($units | where Id == "restic-backup.timer" | first)
    let service = ($units | where Id == "restic-backup.service" | first)

    print "=== Restic backup timer ==="
    print ({
        timer:        $"($timer.ActiveState) \(($timer.SubState)\)"
        last_trigger: ($timer.LastTriggerUSec? | default "n/a")
        next_trigger: ($timer.NextElapseUSecRealtime? | default "n/a")
        last_result:  ($service.Result? | default "n/a")
        exit_status:  ($service.ExecMainStatus? | default "n/a")
        finished:     ($service.ExecMainExitTimestamp? | default "n/a")
    } | table)

    print ""
    print "=== Latest snapshots ==="
    let snaps = (^teller run --config ($RESTIC_TELLER | path expand) -- restic snapshots --latest $latest --json | complete)
    if $snaps.exit_code != 0 {
        error make { msg: $"restic snapshots failed: ($snaps.stderr | str trim)" }
    }
    $snaps.stdout
    | from json
    | each { |s|
        {
            id:    $s.short_id
            time:  ($s.time | into datetime)
            host:  $s.hostname
            paths: ($s.paths | str join ", ")
        }
    }
    | sort-by time
}

# Run any restic command against the Ceph backup repository
#
# The one way to use restic by hand. teller injects the repository address and
# credentials from Google Secret Manager and overrides any RESTIC_* or AWS_*
# variables already set in the shell. All arguments go to restic unchanged, so
# commands that change the repository (forget, prune) work too.
#
# Usage:
#   ops backup restic snapshots --latest 5
#   ops backup restic ls latest --host mullet /home/jconlon/Documents
#   ops backup restic restore latest --host mullet --target /tmp/restore --include /home/jconlon/Documents
#
def --wrapped "main backup restic" [...args: string] {
    ^teller run --config ($RESTIC_TELLER | path expand) -- restic ...$args
}
