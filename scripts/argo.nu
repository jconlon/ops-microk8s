#!/usr/bin/env nu

# Argo Workflows UI/API commands
#
# Usage:
#   ops argo token

const ARGO_NS = "argo-workflows"
const ARGO_UI_TOKEN_SECRET = "argo-ui.service-account-token"

# Copy "Bearer <token>" for the Argo Workflows UI to the clipboard
#
# argo-server runs with --auth-mode=client (issue #152): the UI at
# https://workflows.verticon.com asks for a token. This reads the argo-ui
# ServiceAccount token Secret with kubectl, prefixes "Bearer " and pipes it to
# `xclip -selection clipboard -loops 1`. The token is never printed, logged or
# passed as a command-line argument. Paste it into the UI login box.
#
# The clipboard serves ONE paste: xclip exits after the first request, so the
# token does not linger in the clipboard. Run it again to paste a second time.
#
# The argo CLI does not need this: it runs in kube mode with your kubeconfig.
#
# Usage:
#   ops argo token
#
def "main argo token" [] {
    if (which xclip | is-empty) {
        error make { msg: "xclip not found on PATH" }
    }
    let res = (^kubectl get secret $ARGO_UI_TOKEN_SECRET -n $ARGO_NS -o "jsonpath={.data.token}" | complete)
    if $res.exit_code != 0 {
        error make { msg: $"cannot read Secret ($ARGO_NS)/($ARGO_UI_TOKEN_SECRET) — is argo-workflows-templates synced? \(($res.stderr | str trim)\)" }
    }
    let b64 = ($res.stdout | str trim)
    if ($b64 | is-empty) {
        error make { msg: $"Secret ($ARGO_NS)/($ARGO_UI_TOKEN_SECRET) has no token yet — the token controller has not populated it" }
    }
    # -loops 1: serve a single paste, then exit and release the selection.
    $"Bearer ($b64 | decode base64 | decode)" | ^xclip -selection clipboard -loops 1
    print $"Copied 'Bearer <token>' for ServiceAccount argo-ui to the clipboard \(($ARGO_NS)/($ARGO_UI_TOKEN_SECRET)\)."
    print "Paste it into the login box at https://workflows.verticon.com — it serves a single paste, then clears."
}
