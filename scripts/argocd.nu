#!/usr/bin/env nu

# Log in to an ArgoCD server
#
# This command authenticates a user to the specified ArgoCD server using provided credentials.
#
# Usage:
#   main argocd login [--username <username>] [--server <server_url>] --password <password>
#
# Parameters:
#   --username (-u): string (optional)
#     The username for ArgoCD authentication.
#     Default: "admin"
#
#   --server (-s): string (optional)
#     The URL of the ArgoCD server to log in to.
#     Default: "argocd.verticon.com"
#
#   --password (-p): string (required)
#     The password for ArgoCD authentication.
#   NOTES:
# In order to access the server UI you have the following options:
# 2. enable ingress in the values file `server.ingress.enabled` and either
#       - Add the annotation for ssl passthrough: https://argo-cd.readthedocs.io/en/stable/operator-manual/ingress/#option-1-ssl-passthrough
#       - Set the `configs.params."server.insecure"` in the values file and terminate SSL at your ingress: https://argo-cd.readthedocs.io/en/stable/operator-manual/ingress/#option-2-multiple-ingress-objects-and-hosts
#
# Examples:
#   ops argocd login --server argocd.verticon.com
#   main argocd login --password mypassword
#   main argocd login --username myuser --server argocd.verticon.com --password mypassword
#
# Note:
#   This command uses the --grpc-web flag, which is useful if the ArgoCD server is behind a proxy
#   that does not support HTTP2. The command will fail if the password is not provided.
def "main argocd login" [
    --username (-u): string = "admin",
    --server (-s): string = "argocd.verticon.com",
    --password (-p): string
] {
    let password = if $password == null {
        let initial_password = (run-external "kubectl" "-n" "argocd" "get" "secret" "argocd-initial-admin-secret" "-o" "jsonpath={.data.password}" | base64 -d | str trim)
        # print $initial_password
        if $initial_password == "" {
            error make { msg: "Password is required. Please provide it using the --password flag." }
        } else {
            $initial_password
        }
    } else {
        $password
    }

    run-external "argocd" "login" $server "--username" $username "--password" $password "--grpc-web"

    print $"Logged in to ArgoCD server ($server) as ($username)"
}

# Log out from an ArgoCD server
#
# This command logs out the current user from the specified ArgoCD server.
#
# Usage:
#   main argocd logout [--server <server_url>]
#
# Parameters:
#   --server (-s): string (optional)
#     The URL of the ArgoCD server to log out from.
#     Default: "argocd.verticon.com"
#
# Example:
#   main argocd logout
#   main argocd logout --server https://argocd.example.com
#
# Note:
#   This command will remove the session token for the specified server.
#   You will need to log in again to access ArgoCD resources on this server.
def "main argocd logout" [
    --server (-s): string = "argocd.verticon.com"
] {
    run-external "argocd" "logout" $server 
    print $"Logged out of ArgoCD server ($server) "
}



# Default teller file for repo tokens, independent of the current directory
const ARGOCD_TELLER = (path self | path dirname | path dirname | path join "teller" ".teller-argocd.yml")

# The argocd context (in ~/.config/argocd/config) that add-repo always uses; its
# server address is the same string
const ARGOCD_CONTEXT = "argocd.verticon.com"

# Every key argocd v3.6.4 knows in its config file, at the top level and in a
# `servers` and a `contexts` entry (structs LocalConfig, Server and ContextRef in
# util/localconfig/localconfig.go). Check them again on an argocd upgrade.
const ARGOCD_CONFIG_KEYS = {
    top: [current-context contexts servers users prompts-enabled]
    servers: [
        server insecure grpc-web grpc-web-root-path certificate-authority-data
        client-certificate client-certificate-key client-certificate-data
        client-certificate-key-data plain-text core
    ]
    contexts: [name server user]
}

# Add or update an HTTPS GitHub repository credential in ArgoCD (issue #205)
#
# The token comes from Google Secret Manager through teller
# (teller/.teller-argocd.yml), or from stdin with --stdin. It is never printed
# and never on a command line: argocd reads it from a pipe. --upsert turns TLS
# verification to GitHub back on for a credential stored without it.
#
# The env var read from teller is ARGOCD_REPO_TOKEN_<REPO NAME>, e.g.
# ARGOCD_REPO_TOKEN_OPS_MICROK8S for https://github.com/jconlon/ops-microk8s.
#
# ArgoCD tests the token against GitHub before it stores it, so a refused token
# changes nothing. While the repo is public, a valid token without access to it
# still passes that test.
#
# It always uses the argocd context argocd.verticon.com, whichever context is
# current: older contexts skip TLS verification or point to addresses that are no
# longer ArgoCD's. It refuses to run while ARGOCD_SERVER or ARGOCD_OPTS is set,
# because they can send the token to another server, turn TLS off or turn on core
# mode (kubeconfig instead of the ArgoCD server).
#
# argocd has no flag that forces TLS verification on: it takes `insecure` and
# `plain-text` from the server entry in its local config, and one `y` at a TLS
# prompt of `argocd login` saves them there. The entry it uses is the one the
# context points to. So this command first reads the `servers` and `contexts`
# lists (never `users`, which holds the session tokens) and refuses if the entry
# is missing, has either setting or has `core` on, if the context is missing or points to
# another server, or if the file has a key or shape argocd does not write. For
# the config path to be the known ~/.config/argocd/config, it also refuses if
# ARGOCD_CONFIG_DIR is set, ~/.argocd exists, or XDG_CONFIG_HOME is not ~/.config
# (argocd looks in that order).
#
# With --stdin, a failure of the command that prints the token is not detected:
# whatever it printed before failing is used as the token. ArgoCD's test against
# GitHub normally refuses a partial token.
#
# Exit codes: 2 if the command refuses to call argocd (bad URL, one of the
# variables or paths above, an unsafe or missing server entry or context, an
# unknown key or shape in the config, teller failed, token empty or containing
# whitespace); otherwise argocd's own exit code.
# Requires: ops argocd login.
#
# Usage:
#   ops argocd add-repo https://github.com/jconlon/ops-microk8s
#   <command that prints the token> | ops argocd add-repo https://github.com/jconlon/x --stdin
def "main argocd add-repo" [
    repo: string                                # https://github.com/<owner>/<repo>
    --username (-u): string = "jconlon"         # GitHub user (GitHub ignores it for a PAT, but it must not be empty)
    --teller-config: path = $ARGOCD_TELLER      # teller file that maps the token
    --env-var: string                           # env var in the teller file (default: derived from the repo name)
    --stdin                                     # read the token from a pipe instead of teller (a failing producer is not detected)
] {
    # The URL is not echoed back: a mistyped one could hold a credential.
    let url = ($repo | parse --regex '^https://github\.com/(?<owner>[A-Za-z0-9-]+)/(?<name>[A-Za-z0-9._-]+?)(?:\.git)?/?$')
    if ($url | is-empty) { argocd-refuse "the repo must be an https://github.com/<owner>/<repo> URL" }
    let repo_url = $"https://github.com/($url.0.owner)/($url.0.name)"
    if ($username | is-empty) { argocd-refuse "--username is empty" }
    if (which argocd | is-empty) { argocd-refuse "argocd not found on PATH" }
    # ARGOCD_SERVER overrides the server of the pinned context; ARGOCD_OPTS can hold any flag
    for name in [ARGOCD_SERVER ARGOCD_OPTS] {
        if ($env | get --ignore-errors $name | default "" | is-not-empty) { argocd-refuse $"($name) is set; unset it first" }
    }
    argocd-check-server-entry

    let raw = if $stdin {
        # A typed token would show on the terminal
        if (is-terminal --stdin) { argocd-refuse "--stdin needs the token on a pipe, not a terminal" }
        (^cat | complete).stdout
    } else {
        let var = ($env_var | default $"ARGOCD_REPO_TOKEN_($url.0.name | str upcase | str replace --all --regex '[^A-Z0-9]' '_')")
        if not ($teller_config | path exists) { argocd-refuse $"teller file not found: ($teller_config)" }
        # printenv runs inside teller; its output goes to this pipe, not the terminal
        let res = (^teller run --config $teller_config -- printenv $var | complete)
        if $res.exit_code != 0 {
            argocd-refuse $"no token: ($var) is not set by ($teller_config), or teller could not read it \(check the gcloud login\)"
        }
        $res.stdout
    }
    if ($raw | describe) != "string" { argocd-refuse "the token is not text" }
    # Drop the one newline that printenv (or echo) adds
    let token = ($raw | str replace --regex '\n$' '')
    if ($token | is-empty) { argocd-refuse "the token is empty" }
    # Any whitespace, CR/LF included. argocd trims the line it reads, so a blank
    # token would be stored as an empty password, over a good credential.
    if ($token =~ '\s') { argocd-refuse "the token contains whitespace (space, tab, CR or LF)" }

    # With --username and no password flag, argocd reads one line from stdin. The
    # trailing newline is required: without it argocd stops with a fatal EOF.
    try {
        $"($token)\n" | ^argocd repo add $repo_url --username $username --upsert --server $ARGOCD_CONTEXT --argocd-context $ARGOCD_CONTEXT
    } catch {
        let code = ($env.LAST_EXIT_CODE? | default 1)
        print -e $"ops argocd add-repo: argocd failed \(exit ($code)\); see its message above. If it refused the token, nothing was stored."
        exit (if $code == 0 { 1 } else { $code })
    }
}

# Refuse unless the context add-repo uses points to a server entry that verifies TLS
# and is not in core mode
#
# Path lookup as in argocd v3.6.4 (util/localconfig/localconfig.go,
# DefaultConfigDir): $ARGOCD_CONFIG_DIR, ~/.argocd if it exists,
# $XDG_CONFIG_HOME/argocd, ~/.config/argocd; the file is `config`.
# argocd takes the TLS settings from the server entry the context names, which
# `argocd login <other> --name argocd.verticon.com` can change: check both.
# The file also holds session tokens (`users`): look only at `servers`, `contexts`
# and the top-level key names, and never print file content or a parser message
# (which can quote it).
def argocd-check-server-entry [] {
    let home = ($env.HOME? | default "")
    if ($home | is-empty) { argocd-refuse "HOME is not set" }
    if ($env.ARGOCD_CONFIG_DIR? | default "" | is-not-empty) { argocd-refuse "ARGOCD_CONFIG_DIR is set; unset it first" }
    if ($home | path join ".argocd" | path exists) { argocd-refuse "~/.argocd exists, and argocd would read its config from there; move it away first" }
    let config_home = ($home | path join ".config")
    let xdg = ($env.XDG_CONFIG_HOME? | default "")
    if ($xdg | is-not-empty) and ($xdg | str trim --right --char '/') != $config_home {
        argocd-refuse "XDG_CONFIG_HOME is not ~/.config; unset it first"
    }

    let file = ($config_home | path join "argocd" "config")
    if not ($file | path exists) { argocd-refuse $"($file) not found; run `ops argocd login` first" }
    let parsed = (try { open --raw $file | decode utf-8 | from yaml } catch { null })
    if ($parsed | describe) !~ '^record' { argocd-refuse $"cannot read ($file) as an argocd config" }
    # argocd matches keys in any letter case and applies YAML merge keys (`<<`), so
    # `Insecure: true` counts. Only the exact keys argocd writes are accepted, in
    # every entry: a variant of `server` or `name` could hide the entry it uses.
    let unknown_key = "has a key that argocd does not write (keys must be lower case, without YAML merge keys); correct it by hand"
    if ($parsed | columns | any {|k| $k not-in $ARGOCD_CONFIG_KEYS.top }) { argocd-refuse $"($file) ($unknown_key)" }
    let config = (try { $parsed | select servers contexts } catch { null })
    if $config == null { argocd-refuse $"no servers or no contexts list in ($file); run `ops argocd login` first" }
    for section in [servers contexts] {
        let list = ($config | get $section)
        if ($list | describe) !~ '^(list|table)' or ($list | any {|e| ($e | describe) !~ '^record' }) {
            argocd-refuse $"($section) in ($file) is not a list of entries"
        }
        let known = ($ARGOCD_CONFIG_KEYS | get $section)
        if ($list | any {|e| $e | columns | any {|k| $k not-in $known } }) {
            argocd-refuse $"an entry of ($section) in ($file) ($unknown_key)"
        }
    }

    let entries = ($config.servers | where {|s| $s.server? == $ARGOCD_CONTEXT })
    if ($entries | is-empty) { argocd-refuse $"no server entry ($ARGOCD_CONTEXT) in ($file); run `ops argocd login` first" }
    for key in [insecure plain-text] {
        # Anything but absent or false counts as on
        if ($entries | any {|s| ($s | get --ignore-errors $key | default false) != false }) {
            argocd-refuse $"the server entry ($ARGOCD_CONTEXT) in ($file) has `($key)` on, so TLS is not verified; run `argocd context ($ARGOCD_CONTEXT) --delete`, then `ops argocd login`, and answer no to any TLS warning"
        }
    }
    # In core mode argocd starts a local API server and writes to the cluster through
    # kubeconfig, so the TLS settings above would not cover the token's path. The only
    # other switch is the --core flag: not passed here, and its env form is ARGOCD_OPTS.
    if ($entries | any {|s| ($s | get --ignore-errors core | default false) != false }) {
        argocd-refuse $"the server entry ($ARGOCD_CONTEXT) in ($file) has `core` on, so argocd would use kubeconfig instead of the ArgoCD server; run `argocd context ($ARGOCD_CONTEXT) --delete`, then `ops argocd login`"
    }

    let named = ($config.contexts | where {|c| $c.name? == $ARGOCD_CONTEXT })
    if ($named | is-empty) { argocd-refuse $"no context ($ARGOCD_CONTEXT) in ($file); run `ops argocd login` first" }
    if ($named | any {|c| $c.server? != $ARGOCD_CONTEXT }) {
        argocd-refuse $"the context ($ARGOCD_CONTEXT) in ($file) does not point to the server ($ARGOCD_CONTEXT); run `ops argocd login` to reset it"
    }
}

# Print why add-repo stops before calling argocd, and exit 2
def argocd-refuse [msg: string] {
    print -e $"ops argocd add-repo: ($msg); argocd was not called"
    exit 2
}

# Check that no ArgoCD Application has stopped syncing (issues #204, #205)
#
# Read-only (kubectl). An Application whose repo cannot be read stays Healthy,
# because its workloads keep running, so a health check does not notice it.
#
# Fails (exit 1) on sync status Unknown (or none), or a ComparisonError
# condition: ArgoCD cannot compare git with the cluster. OutOfSync only warns:
# ArgoCD can read the repo, and an app is normally OutOfSync for a moment during
# a deploy. --strict fails on it too (use it for the #204 cut-over).
# Exits 2 if the Applications cannot be listed, or there are none.
#
# It shows the last comparison ArgoCD made. Right after a credential or
# visibility change, hard-refresh the apps first, or old results still show: on
# normal reconciles ArgoCD ignores repo errors for a grace period (about 180 s),
# and a requested refresh bypasses it.
#
# Usage:
#   ops argocd sync-check
#   ops argocd sync-check --strict
def "main argocd sync-check" [
    --strict   # fail on OutOfSync too
] {
    let res = (^kubectl get applications.argoproj.io -n argocd -o json | complete)
    let apps = if $res.exit_code == 0 { try { $res.stdout | from json | get items } catch { [] } } else { [] }
    if ($apps | is-empty) {
        print -e $"ops argocd sync-check: could not list any Application \(kubectl exit ($res.exit_code)\) ($res.stderr | str trim)"
        exit 2
    }
    let rows = ($apps | each {|a|
        let errors = ($a.status?.conditions? | default [] | where type == "ComparisonError")
        {
            name: $a.metadata.name
            sync: ($a.status?.sync?.status? | default "Unknown")
            error: ($errors | is-not-empty)
            # First 200 characters, with any user:password@ in a URL masked
            message: ($errors | get message? | compact | str join "; " | str replace --all --regex '://[^/@\s]+@' '://***@' | str substring 0..199)
        }
    })
    let stopped = ($rows | where {|r| $r.error or $r.sync not-in [Synced OutOfSync] })
    let drifted = ($rows | where {|r| $r.sync == "OutOfSync" and not $r.error })

    for r in $stopped { print $"FAIL ($r.name): sync=($r.sync)(if $r.error { $' ComparisonError: ($r.message)' })" }
    for r in $drifted { print $"(if $strict { 'FAIL' } else { 'WARN' }) ($r.name): sync=OutOfSync" }
    print $"($rows | length) Applications: ($rows | where {|r| $r.sync == 'Synced' and not $r.error } | length) Synced, ($drifted | length) OutOfSync, ($stopped | length) stopped \(Unknown or ComparisonError\)"
    if ($stopped | is-not-empty) or ($strict and ($drifted | is-not-empty)) { exit 1 }
}

# List configured repositories in ArgoCD
#
# This function executes the 'argocd repo list' command and returns the results as a structured table.
#
# Usage:
#   argocd list-repo
#
# Returns:
#   A table with columns for repository details (e.g., TYPE, NAME, REPO, INSECURE, etc.)
#
# Example:
#   argocd list-repo
#
# Note: Requires ArgoCD CLI to be installed and configured
def "main argocd list-repo" [] {
    run-external  "argocd" "repo" "list" "--output" "wide"
    | detect columns
}

# List configured applications in ArgoCD
#
# This function executes the 'argocd app list' command and returns the results as a structured table.
#
# Usage:
#   argocd list-app
#
# Returns:
#   A table with columns for application details (e.g., TYPE, NAME, REPO, INSECURE, etc.)
#
# Example:
#   argocd list-app
#
# Note: Requires ArgoCD CLI to be installed and configured
def "main argocd list-app" [] {
    run-external  "argocd" "app" "list" "--output" "wide"
    | detect columns
}