#!/usr/bin/env nu

# Repo lint commands (no cluster access)
#
# Usage:
#   ops lint yaml [paths...]
#   ops lint secrets [--staged | --history]
#   ops lint argocd
#   ops lint install-hook [--force]

# Repo-relative paths that `ops lint yaml` (no-arg mode) does not check.
# Empty for now: every YAML file in the repo parses. Add a real Helm template
# (bare `{{ }}`, not valid YAML) here, with a comment saying why. Explicit
# path arguments are always checked.
const LINT_YAML_EXCLUDE = []

# Find duplicate mapping keys in YAML files (issue #162)
#
# YAML keeps the last of two equal keys, so a duplicate block silently
# replaces the first one (harbor-values.yaml had `jobservice:` twice and the
# chart ignored `jobLoggers: [database]`). Nushell's `from yaml` rejects
# duplicate keys, so each file is parsed with it. Multi-document files (`---`)
# are supported.
#
# With no paths, checks every tracked or untracked-but-not-ignored *.yaml and
# *.yml file in the repo, minus LINT_YAML_EXCLUDE. A file that does not parse
# as YAML (or is not UTF-8) FAILS the lint: it is listed as
# `parse error: file:line: kind` on stderr. Only the parser's error kind and
# line are printed, never text from the file.
# serde names the key but not always the line, so the line of the second
# occurrence is looked up in the file text (best effort; `?` if not found).
#
# Exits 1 on any duplicate key, parse error or missing path, and prints
# file:line:key for each duplicate.
#
# Usage:
#   ops lint yaml
#   ops lint yaml harbor-gitops/helm/harbor-values.yaml
#
def "main lint yaml" [
    ...paths: path   # files to check (default: all YAML files in the repo)
] {
    let root = (try { ^git rev-parse --show-toplevel | str trim } catch { "" })
    let rel = {|f| if $root != "" and ($f | str starts-with $"($root)/") { $f | str substring (($root | str length) + 1).. } else { $f } }

    let files = if ($paths | is-empty) {
        if $root == "" {
            print -e "ops lint yaml: not inside a git repository"
            exit 1
        }
        ^git -C $root ls-files --cached --others --exclude-standard -- '*.yaml' '*.yml'
        | lines
        | where {|f| $f not-in $LINT_YAML_EXCLUDE }
        | each {|f| $root | path join $f }
        | where {|f| $f | path exists }   # tracked but deleted in the work tree
    } else {
        let bad = ($paths | where {|f| ($f | path type) != "file" })
        if ($bad | is-not-empty) {
            for f in $bad { print -e $"ops lint yaml: no such file \(or not a regular file\): ($f)" }
            exit 1
        }
        $paths
    }

    let results = ($files | each {|f| lint-yaml-file $f })
    let dups = ($results | where status == duplicate)
    let errors = ($results | where status == error)

    for e in $errors {
        print -e $"parse error: (do $rel $e.file):($e.line): ($e.detail)"
    }
    for d in $dups {
        print $"(do $rel $d.file):($d.line):($d.key)"
    }
    print -e $"checked ($results | length) files: ($dups | length) with duplicate keys, ($errors | length) parse errors"
    if ($dups | is-not-empty) or ($errors | is-not-empty) { exit 1 }
}

# Parse one file; returns {file, status: ok|duplicate|error, key, line, detail}
def lint-yaml-file [file: string] {
    let text = (try { open --raw $file | decode utf-8 } catch { null })
    if $text == null {
        return {file: $file, status: error, key: "", line: "?", detail: "not valid UTF-8"}
    }
    let msg = (try { $text | from yaml | ignore; "" } catch {|e|
        let j = ($e.json | from json)
        $j.labels? | default [] | get text | where {|t| $t | str starts-with "Could not load YAML" } | first | default $j.msg
    })
    if $msg == "" { return {file: $file, status: ok, key: "", line: "", detail: ""} }

    let m = ($msg | parse --regex 'duplicate entry with key "(?<key>[^"]*)"(?: at line (?<line>\d+) column (?<col>\d+))?')
    if ($m | is-empty) {
        return {file: $file, status: error, key: "", line: (parse-error-line $msg), detail: (parse-error-kind $msg)}
    }
    let key = $m.0.key
    let from = if ($m.0.line | is-empty) { 1 } else { $m.0.line | into int }
    let indent = if ($m.0.col | is-empty) { 0 } else { ($m.0.col | into int) - 1 }
    {file: $file, status: duplicate, key: $key, line: (dup-line $text $key $from $indent), detail: $msg}
}

# First `at line N` in a parser message, or `?`
def parse-error-line [msg: string] {
    let m = ($msg | parse --regex 'at line (?<line>\d+)')
    if ($m | is-empty) { "?" } else { $m.0.line }
}

# Error kind from a parser message, without any text from the file: drop the
# prefix, cut at the first location/clause, mask quoted or backticked text,
# cap the length
def parse-error-kind [msg: string] {
    $msg
    | str replace "Could not load YAML: " ""
    | split row " at line " | first
    | split row "," | first
    | str replace --all --regex '"[^"]*"' '"…"'
    | str replace --all --regex "'[^']*'" "'…'"
    | str replace --all --regex '`[^`]*`' '`…`'
    | str trim
    | str substring 0..79
}

# Line number of the second `key:` at `indent` within one document, from line `from` on
def dup-line [text: string, key: string, from: int, indent: int] {
    let k = ($key | str replace --all --regex '([\\.^$|?*+()\[\]{}])' '\$1')
    let re = ('^ {' + ($indent | into string) + '}(?:- )?(?:' + $k + '|"' + $k + '"|''' + $k + ''')\s*:(?:\s|$)')
    let hits = ($text | lines | enumerate
        | each {|r| {n: ($r.index + 1), doc: 0, l: $r.item} }
        | scan-docs
        | where {|r| $r.n >= $from and ($r.l =~ $re) })
    let second = ($hits | group-by --to-table doc | where {|g| ($g.items | length) >= 2 } | first | default null)
    if $second == null { "?" } else { $second.items.1.n | into string }
}

# Number each line with the index of the YAML document (`---`) it belongs to
def scan-docs [] {
    let rows = $in
    mut doc = 0
    mut out = []
    for r in $rows {
        if ($r.l =~ '^---(\s|$)') { $doc = $doc + 1 }
        $out = ($out | append ($r | update doc $doc))
    }
    $out
}

# Scan for committed secrets with gitleaks (issue #163)
#
# Uses .gitleaks.toml (built-in rules, the custom yaml-literal-password rule
# and narrow false-positive allowlists) and .gitleaksignore (fingerprints of
# rotated secrets left in history) from the repo root. gitleaks always runs
# with --redact, and only rule ID, file, line and (in git modes) short commit
# are printed: never the matched text. The JSON report goes to a temp dir and
# is deleted after it is read. gitleaks runs at --log-level warn; its warning
# lines (paths and counts, not values) are passed on with colours stripped.
#
# Modes:
#   (default)  working tree (`gitleaks dir`, config .gitleaks-tree.toml, which
#              extends .gitleaks.toml and skips large git-ignored tool dirs);
#              findings in git-ignored files are dropped, since git never
#              commits them
#   --staged   staged changes only (`gitleaks git --staged`), for pre-commit
#   --history  every commit (`gitleaks git`)
# --staged and --history use .gitleaks.toml, with no directory skips, so a
# file force-added under an ignored directory is still scanned.
#
# Exits 1 on any finding (with a one-line summary), 2 on a gitleaks error,
# when both flags are given, or when a .gitleaksignore entry does not start
# with a full 40-hex commit sha (only line numbers are printed). (A mistyped flag is rejected by nu's own parser,
# which exits 1.)
#
# Usage:
#   ops lint secrets
#   ops lint secrets --staged
#   ops lint secrets --history
#
def "main lint secrets" [
    --staged    # scan only staged changes (pre-commit hook)
    --history   # scan the full git history
] {
    if $staged and $history {
        print -e "ops lint secrets: use only one of --staged and --history"
        exit 2
    }
    if (which gitleaks | is-empty) {
        print -e "ops lint secrets: gitleaks not on PATH (it is in devbox.json; re-enter the devbox shell)"
        exit 2
    }
    let root = (try { ^git rev-parse --show-toplevel | str trim } catch { "" })
    if $root == "" {
        print -e "ops lint secrets: not inside a git repository"
        exit 2
    }
    let mode = if $staged { "staged" } else if $history { "history" } else { "tree" }
    let config = if $mode == "tree" { ".gitleaks-tree.toml" } else { ".gitleaks.toml" }
    if not ($root | path join $config | path exists) {
        print -e $"ops lint secrets: ($config) not found in ($root)"
        exit 2
    }
    # A .gitleaksignore entry without a commit sha matches that file:rule:line
    # in every commit and in the working tree, so it would hide a NEW secret
    # on that line. Require `<40 hex>:` on every entry (see the file header).
    let ignore_file = ($root | path join ".gitleaksignore")
    if ($ignore_file | path exists) {
        let bad = (open --raw $ignore_file | decode utf-8 | lines | enumerate
            | where {|r| let l = ($r.item | str trim); $l != "" and not ($l | str starts-with "#") and not ($l =~ '^[0-9a-f]{40}:') }
            | get index | each {|i| $i + 1 })
        if ($bad | is-not-empty) {
            print -e $"ops lint secrets: .gitleaksignore line\(s\) ($bad | str join ', ') do not start with a full 40-hex commit sha and `:`. An entry without a commit is ignored in every commit and in the working tree; use <full-sha>:<file>:<rule-id>:<line>"
            exit 2
        }
    }

    # gitleaks skips every finding on a line that contains `gitleaks:allow`,
    # in every mode. Warn (do not fail: docs may mention it) when the staged
    # changes add such a line, so it gets a second look. file:line only.
    if $staged {
        for a in (staged-allow-lines $root) {
            print -e $"ops lint secrets: WARNING: staged line adds gitleaks:allow \(gitleaks skips any finding on it\): ($a.file):($a.line)"
        }
    }

    let tmp = (mktemp -d -t ops-gitleaks.XXXXXX)
    let report = ($tmp | path join "report.json")
    # Relative config path: gitleaks resolves `[extend] path` from the cwd,
    # so it runs from the repo root.
    let common = [
        --redact --no-banner --log-level warn --exit-code 0
        --config $config
        --gitleaks-ignore-path .
        --report-format json --report-path $report
    ]
    let cmd = match $mode {
        "tree" => [dir]
        "staged" => [git --staged]
        _ => [git]
    }
    let run = (do { cd $root; ^gitleaks ...$cmd ...$common . } | complete)
    let findings = (try { open --raw $report | from json } catch { null })
    rm -rf $tmp

    let log = ($run.stderr | ansi strip | lines | where {|l| $l | str trim | is-not-empty })
    if $run.exit_code != 0 or $findings == null {
        print -e $"ops lint secrets: gitleaks failed \(exit ($run.exit_code)\)"
        for l in ($log | first 5) { print -e $"  ($l)" }
        if ($log | length) > 5 { print -e $"  … \(($log | length) lines in all\)" }
        exit 2
    }
    # Warnings only (e.g. skipped files); the "leaks found" count is reported below
    let warns = ($log | where {|l| ($l =~ '\bWRN\b') and not ($l =~ 'leaks found') })
    for l in ($warns | first 10) { print -e $"gitleaks: ($l)" }

    let rows = ($findings | each {|f| {
        rule: $f.RuleID
        file: ($f.File | str replace --regex '^\./' '')
        line: $f.StartLine
        commit: ($f.Commit? | default "" | str substring 0..6)
    } })
    let rows = if $mode == "tree" and ($rows | is-not-empty) {
        # One git call for all paths; prints the ignored ones, NUL-separated
        let chk = ($rows | get file | uniq | str join (char nul) | do { ^git -C $root check-ignore --stdin -z } | complete)
        let ignored = ($chk.stdout | split row (char nul) | where {|p| $p != "" })
        $rows | where {|r| $r.file not-in $ignored }
    } else { $rows }

    for r in $rows {
        let at = if $r.commit == "" { "" } else { $" @ ($r.commit)" }
        print $"($r.rule)  ($r.file):($r.line)($at)"
    }
    if ($rows | is-empty) {
        print -e $"ops lint secrets \(($mode)\): no leaks found"
    } else {
        let rules = ($rows | get rule | uniq | str join ",")
        let files = ($rows | get file | uniq | length)
        print -e $"ops lint secrets \(($mode)\): ($rows | length) findings in ($files) files [($rules)]; values redacted. Allowlist false positives in .gitleaks.toml, rotated secrets in .gitleaksignore"
        exit 1
    }
}

# Added lines in the staged diff that contain `gitleaks:allow`: [{file, line}]
# (line = line number in the staged file). Hunk headers give the new-side
# start and length, so an added line that itself starts with `+++` is not
# mistaken for a file header. Paths are printed as-is: core.quotePath=false
# keeps non-ASCII names unquoted, fixed a/ b/ prefixes override a user's
# diff.mnemonicPrefix / diff.noprefix, --no-textconv keeps line numbers those
# of the staged file, and the trailing TAB git adds after a path with spaces
# is stripped from the `+++` header.
def staged-allow-lines [root: string] {
    let diff = (do { ^git -C $root -c core.quotePath=false diff --cached -U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ } | complete).stdout
    if not ($diff | str contains "gitleaks:allow") { return [] }
    mut file = ""
    mut cur = 0
    mut left = 0
    mut out = []
    for l in ($diff | lines) {
        if $left > 0 {
            if ($l | str starts-with "+") {
                if ($l | str contains "gitleaks:allow") { $out = ($out | append {file: $file, line: $cur}) }
                $cur = $cur + 1
                $left = $left - 1
            }
            continue
        }
        if ($l | str starts-with "+++ ") {
            $file = ($l | str substring 4.. | str replace --regex '\t$' '' | str replace --regex '^b/' '')
        } else if ($l | str starts-with "@@ ") {
            let h = ($l | parse --regex '^@@ -\S+ \+(?<start>\d+)(?:,(?<len>\d+))? @@')
            if ($h | is-not-empty) {
                $cur = ($h.0.start | into int)
                $left = if ($h.0.len | is-empty) { 1 } else { $h.0.len | into int }
            }
        }
    }
    $out
}

# Find unsafe argocd credential handling in scripts/*.nu (issue #205)
#
# Fails (exit 1) on a line that turns off TLS or host key verification for
# argocd, or that passes a credential in argv, where `ps` shows it: a value after
# --password or any --*secret* flag (variable, expression or literal, also as list
# items), any use of argocd's bearer/auth token or current/new password flags, or
# a --header or -H holding Authorization or Bearer. Comment lines are skipped. Checks
# line by line, so a flag and its value on separate lines are not seen, nor are
# the generic flags (insecure, plaintext) or an unquoted literal value when
# `argocd` is not earlier on the same line, nor a header held in a variable.
#
# One exception: the `argocd login` call in scripts/argocd.nu still passes the
# admin password in argv (out of scope in #205, needs its own fix). Only that one
# flag is excepted; a second one on the same line is reported.
#
# Usage:
#   ops lint argocd
#
def "main lint argocd" [] {
    let root = (try { ^git rev-parse --show-toplevel | str trim } catch { "" })
    let files = if $root == "" { [] } else { glob ($root | path join "scripts" "*.nu") | sort }
    if ($files | is-empty) {
        print -e "ops lint argocd: no scripts/*.nu found (not inside this git repository?)"
        exit 2
    }
    let hits = ($files | each {|f|
        open --raw $f | decode utf-8 | lines | enumerate
        | where {|r| not ($r.item =~ '^\s*#') }
        | each {|r|
            # [x] in a pattern keeps it from matching its own source line
            let login = (($f | path basename) == "argocd.nu") and ($r.item =~ '^\s*run-external "argocd" "login" .*"--passwor[d]" \$password(\s|$)')
            let tls_off = ($r.item =~ '--insecure-(skip-server-verificatio[n]|ignore-host-ke[y]|oci-force-htt[p])') or ($r.item =~ '\bargocd\b.*--(insecur[e]|plaintex[t])(?![\w-])')
            # On the excepted login line, drop its one known flag and check the rest
            let rest = if $login { $r.item | str replace --regex '"--passwor[d]" \$password(?=\s|$)' '' } else { $r.item }
            let has_value = {|flag| [
                ($flag + '["'']?[\s=,]+["'']?(?:\$|\((?!-))')                  # a variable or expression; not a `--flag (-f)` parameter
                ('["'']' + $flag + '(?:["''][\s,]+["'']?|=)[^\s"''\])-]')       # a quoted flag, then a literal
                ('\bargocd\b.*' + $flag + '[\s=]+["'']?[^\s"''(-]')            # an unquoted flag in an argocd call, then a literal
            ] | any {|p| $rest =~ $p } }
            let why = if $tls_off {
                "turns off TLS or host key verification"
            } else if $r.item =~ '--(bearer|auth)-toke[n]' {
                "passes a token in argv"
            } else if ($r.item =~ '(?i)--heade[r]\b.*\b(authorizatio[n]|beare[r])\b') or ($r.item =~ '(?<![\w-])-[H].*(?i:authorizatio[n]|beare[r])\b') {
                "passes an authorization header in argv"
            } else if ($r.item =~ '--(current|new)-passwor[d]') or (do $has_value '--passwor[d]') {
                "passes a password in argv"
            } else if (do $has_value '--[\w-]*secre[t][\w-]*') {
                "passes a secret in argv"
            } else { "" }
            { at: $"scripts/($f | path basename):($r.index + 1)", why: $why }
        }
        | where why != ""
    } | flatten)
    for h in $hits { print $"($h.at): ($h.why)" }
    print -e $"ops lint argocd: checked ($files | length) files, ($hits | length) findings"
    if ($hits | is-not-empty) { exit 1 }
}

# Marker line that identifies the installed stub (keep it in HOOK_STUB)
const HOOK_STUB_MARKER = "# ops-microk8s pre-commit stub (issue #163)"

# The hook installed in the git common dir. A regular file, not a symlink:
# git silently skips a symlinked hook whose target is missing (a pre-#163
# checkout, a removed worktree, a moved clone). The stub fails closed instead.
const HOOK_STUB = '#!/bin/sh
# ops-microk8s pre-commit stub (issue #163)
# Installed by `just install-hooks` (ops lint install-hook); do not edit, re-run
# that to update it. Runs the checked-out scripts/hooks/pre-commit (gitleaks on
# the staged changes). If this checkout has no such script (e.g. a branch from
# before #163), or it lacks its exact exec line (empty, truncated, or the
# command only in a comment), the commit is blocked rather than left unscanned.
# Stub version 2 (#163 round 4: exact-line check).
# Bypass once with: git commit --no-verify
root=$(git rev-parse --show-toplevel) || exit 1
hook="$root/scripts/hooks/pre-commit"
if [ -f "$hook" ] && grep -qxF "exec nu ./ops lint secrets --staged" "$hook"; then
    exec sh "$hook" "$@"
fi
echo "pre-commit: no usable secret-scan hook on this branch ($hook is missing or lacks the line: exec nu ./ops lint secrets --staged); commit blocked." >&2
echo "pre-commit: use git commit --no-verify if committing without the scan is intended." >&2
exit 1
'

# Install the pre-commit secret-scan hook stub (issue #163)
#
# Writes a small regular-file stub to <git common dir>/hooks/pre-commit. At
# commit time the stub runs scripts/hooks/pre-commit from the checked-out
# tree (so script edits take effect without reinstalling, and each linked
# worktree runs its own copy), and blocks the commit if that script is
# missing. All worktrees of a clone share the one hook. Refuses if
# core.hooksPath is set (git would not run it there), or if a different
# pre-commit hook already exists, unless --force, which first moves the old
# hook to pre-commit.bak.<timestamp> and says so. Re-running is a no-op when
# the stub is current; an older stub (marker line) or a round-1 symlink that
# resolves to scripts/hooks/pre-commit in a worktree of this same repo is
# replaced without --force (a symlink anywhere else is a foreign hook). The
# stub blocks the commit if the script is missing or lacks the exact line
# `exec nu ./ops lint secrets --staged` (emptied, truncated, or the command
# only in a comment; keep that line in sync with HOOK_STUB). Bypass once with
# `git commit --no-verify`.
#
# Usage:
#   ops lint install-hook
#   ops lint install-hook --force
#
def "main lint install-hook" [
    --force   # replace an existing pre-commit hook (it is backed up first)
] {
    let root = (try { ^git rev-parse --show-toplevel | str trim } catch { "" })
    if $root == "" {
        print -e "ops lint install-hook: not inside a git repository"
        exit 1
    }
    let hooks_path = (do { ^git -C $root config --get core.hooksPath } | complete)
    if $hooks_path.exit_code == 0 {
        print -e $"ops lint install-hook: core.hooksPath is set to ($hooks_path.stdout | str trim); git ignores the default hooks dir. Unset it, or copy the stub yourself."
        exit 1
    }
    let common = (^git -C $root rev-parse --path-format=absolute --git-common-dir | str trim)
    let hooks_dir = ($common | path join "hooks")
    let dest = ($hooks_dir | path join "pre-commit")
    mkdir $hooks_dir

    let is_link = ((do { ^test -L $dest } | complete).exit_code == 0)
    if $is_link or ($dest | path exists) {
        let text = if $is_link { "" } else { try { open --raw $dest | decode utf-8 } catch { "" } }
        if (not $is_link) and $text == $HOOK_STUB {
            print $"pre-commit hook already installed: ($dest)"
            return
        }
        # A round-1 symlink is ours only if it resolves to scripts/hooks/pre-commit
        # in a worktree of THIS repo (the worktrees that share this common dir);
        # a link into another clone is foreign and needs --force.
        let link_ours = if $is_link {
            let resolved = (^realpath -m $dest | str trim)
            let worktrees = (^git -C $root worktree list --porcelain | lines
                | where {|l| $l | str starts-with "worktree " }
                | each {|l| $l | str substring 9.. })
            $worktrees | any {|w| (^realpath -m ($w | path join "scripts/hooks/pre-commit") | str trim) == $resolved }
        } else { false }
        let ours = $link_ours or ($text | str contains $HOOK_STUB_MARKER)
        if $ours {
            rm -f $dest
            print $"replacing an older install of this hook: ($dest)"
        } else if not $force {
            print -e $"ops lint install-hook: ($dest) already exists and is not this hook; left unchanged. Re-run with --force to back it up and replace it."
            exit 1
        } else {
            let stamp = (date now | format date '%Y%m%d%H%M%S')
            # Never overwrite an earlier backup (two --force runs in one second)
            let backup = (0..99 | each {|i| if $i == 0 { $"($dest).bak.($stamp)" } else { $"($dest).bak.($stamp).($i)" } }
                | where {|p| ((do { ^test -e $p -o -L $p } | complete).exit_code != 0) } | first)
            ^mv $dest $backup
            print $"moved existing hook to ($backup)"
        }
    }
    $HOOK_STUB | save --raw $dest
    ^chmod 755 $dest
    print $"installed pre-commit hook stub: ($dest) \(runs scripts/hooks/pre-commit from the checked-out tree\)"
}
