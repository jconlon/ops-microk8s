#!/usr/bin/env nu

# Repo lint commands (no cluster access)
#
# Usage:
#   ops lint yaml [paths...]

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
