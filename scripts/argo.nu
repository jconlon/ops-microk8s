#!/usr/bin/env nu

# Argo Workflows UI/API commands
#
# Usage:
#   ops argo token

const ARGO_NS = "argo-workflows"
const ARGO_UI_TOKEN_SECRET = "argo-ui.service-account-token"
# Seconds the token stays in the clipboard before `ops argo token` clears it
const ARGO_TOKEN_CLIP_SECONDS = 60
# The ops wrapper (repo root), used to start the detached clipboard-clear job
const OPS_BIN = (path self | path dirname | path dirname | path join "ops")
# pkill -f pattern matching a running clear job's command line (`nu <repo>/ops argo clipboard-clear`)
const CLEAR_JOB_PATTERN = "/ops argo clipboard-clear$"

# Copy "Bearer <token>" for the Argo Workflows UI to the clipboard
#
# argo-server runs with --auth-mode=client (issue #152): the UI at
# https://workflows.verticon.com asks for a token. This reads the argo-ui
# ServiceAccount token Secret with kubectl, prefixes "Bearer " and pipes it to
# `xclip -selection clipboard`. The token is never printed, logged or passed as
# a command-line argument. Paste it into the UI login box.
#
# xclip forks into the background and serves pastes until the clipboard is
# replaced. (`-loops 1` was dropped: on GNOME/Wayland the XWayland clipboard
# bridge uses up the single loop at once, so nothing could be pasted.)
# After 60 s a detached job clears the clipboard, but only if it still holds
# the token (compared by SHA-256 hash, never printed). A new run first stops
# any earlier clear job, so the newest 60 s apply. The command then waits up
# to 2 s for the clear job to report that it is running (it creates an empty
# marker file). If setsid fails, or the job does not report in (nu could not
# start, or a scripts/*.nu file does not parse), or the copy itself fails, the
# clipboard is cleared again and the command fails. Clipboard history managers
# may keep their own copy.
#
# The argo CLI does not need this: it runs in kube mode with your kubeconfig.
#
# Usage:
#   ops argo token
#
def "main argo token" [] {
    # Check both tools before the Secret is read: without setsid the clear job
    # could not start and the token would stay in the clipboard.
    for tool in [xclip setsid] {
        if (which $tool | is-empty) {
            error make { msg: $"($tool) not found on PATH" }
        }
    }
    let res = (^kubectl get secret $ARGO_UI_TOKEN_SECRET -n $ARGO_NS -o "jsonpath={.data.token}" | complete)
    if $res.exit_code != 0 {
        error make { msg: $"cannot read Secret ($ARGO_NS)/($ARGO_UI_TOKEN_SECRET) — is argo-workflows-templates synced? \(($res.stderr | str trim)\)" }
    }
    let b64 = ($res.stdout | str trim)
    if ($b64 | is-empty) {
        error make { msg: $"Secret ($ARGO_NS)/($ARGO_UI_TOKEN_SECRET) has no token yet — the token controller has not populated it" }
    }
    let value = $"Bearer ($b64 | decode base64 | decode)"
    let uid = (^id -u | str trim)
    # A clear job from an earlier run would fire before this run's 60 s are up:
    # stop it so the newest run's timer applies. pkill exits 1 when nothing matched.
    ^pkill -u $uid -f $CLEAR_JOB_PATTERN | complete | ignore
    # No -loops: xclip serves every paste until the selection is replaced.
    # (-sensitive is not used: the devbox xclip 0.13 does not support it.)
    # Every xclip write sends its output to /dev/null: the forked xclip keeps its
    # stdout/stderr open while it serves the clipboard, so `ops argo token | …`
    # would otherwise hang until the clipboard is replaced. Failure is seen from
    # the exit code.
    try {
        $value | ^xclip -selection clipboard o+e> /dev/null
    } catch {
        # The copy may have half-worked: clear blind rather than leave anything.
        try { "" | ^xclip -selection clipboard o+e> /dev/null } catch { }
        error make { msg: "xclip could not copy the token; the clipboard was cleared" }
    }
    # Detached clear job: it gets only the token's hash, and only through its
    # environment, plus the path of a marker file it creates once it runs.
    # setsid -f returns before the job has started, so its exit code alone
    # cannot show that nu started and every scripts/*.nu parsed.
    # stdin is an empty pipe and output goes to /dev/null, not a pipe the job
    # would hold open for its whole wait. A non-zero exit of setsid raises an
    # error, caught here.
    let ready = ($env.XDG_RUNTIME_DIR? | default $nu.temp-path | path join $"ops-argo-clip-(random uuid).ready")
    let spawned = (try {
        with-env {
            ARGO_TOKEN_CLIP_SHA256: ($value | hash sha256)
            ARGO_TOKEN_CLIP_SECONDS: ($ARGO_TOKEN_CLIP_SECONDS | into string)
            ARGO_TOKEN_CLIP_READY: $ready
        } {
            "" | ^setsid -f $nu.current-exe $OPS_BIN argo clipboard-clear o+e> /dev/null
        }
        true
    } catch { false })
    # Poll up to 2 s (20 x 100 ms) for the job's marker file.
    mut started = false
    if $spawned {
        for _ in 1..20 {
            if ($ready | path exists) { $started = true; break }
            sleep 100ms
        }
    }
    rm -f $ready
    if not $started {
        # Nothing would clear the token later: clear it now rather than leave it.
        # A job that starts late finds the hash no longer matches and does nothing.
        ^pkill -u $uid -f $CLEAR_JOB_PATTERN | complete | ignore
        try { "" | ^xclip -selection clipboard o+e> /dev/null } catch { }
        error make { msg: "the token was copied, but the clipboard-clear job did not start (setsid failed or it did not report in within 2 s); the clipboard has been cleared again" }
    }
    print $"Copied 'Bearer <token>' for ServiceAccount argo-ui to the clipboard \(($ARGO_NS)/($ARGO_UI_TOKEN_SECRET)\)."
    print $"Paste it into the login box at https://workflows.verticon.com — the clipboard is cleared in ($ARGO_TOKEN_CLIP_SECONDS) s if it still holds the token."
}

# Internal: started detached by `ops argo token`; not meant to be run by hand.
# Creates the empty marker file $env.ARGO_TOKEN_CLIP_READY (so the parent knows
# it started), waits, then empties the clipboard if its SHA-256 still matches
# $env.ARGO_TOKEN_CLIP_SHA256 — or if the clipboard cannot be read (a blind
# clear is the safer failure). Prints nothing; the clipboard content is never
# printed or logged.
def "main argo clipboard-clear" [] {
    let want = ($env.ARGO_TOKEN_CLIP_SHA256? | default "")
    if ($want | is-empty) { return }
    let ready = ($env.ARGO_TOKEN_CLIP_READY? | default "")
    if ($ready | is-not-empty) { try { touch $ready } catch { } }
    # Parse defensively: a bad value must not make the job die without clearing.
    let parsed = (try { $env.ARGO_TOKEN_CLIP_SECONDS? | default "60" | into int } catch { 60 })
    let secs = ([$parsed 1] | math max)
    sleep ($secs * 1sec)
    let cur = (try { ^xclip -o -selection clipboard | complete } catch { { exit_code: -1, stdout: "" } })
    if $cur.exit_code != 0 or ($cur.stdout | hash sha256) == $want {
        "" | ^xclip -selection clipboard o+e> /dev/null
    }
}
