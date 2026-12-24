#!/usr/bin/env nu

# GitHub issue commands for this repo and the related cluster/app repos
#
# Usage:
#   ops github issue <number>
#   ops github issues-all [--repo <name>] [--label <l>] [--search <q>] [--state <s>] [--limit <n>] [--json]

const GH_REPO = "jconlon/ops-microk8s"

# Repos listed by `ops github issues-all` (GitHub only)
const GH_ALL_REPOS = [
    "jconlon/ops-microk8s"
    "jconlon/freshrss"
    "jconlon/freshrss-streams"
    "jconlon/project-templates"
    "jconlon/freshrss-enricher-article"
    "jconlon/freshrss-producer"
    "jconlon/freshrss-pipeline"
    "jconlon/mcp-testing"
    "jconlon/jellyfin"
]

# Largest --limit accepted by `ops github issues-all`
const GH_MAX_LIMIT = 500

# Replace control characters (ESC, OSC, newlines, C1 codes), zero-width characters,
# line/paragraph separators and bidi controls with a space, so text from GitHub cannot
# send escape sequences to the terminal or hide or reorder what is shown.
# U+200D (zero-width joiner) is kept on purpose: emoji sequences need it.
def gh-clean []: string -> string {
    $in | str replace --all --regex '[\p{Cc}\x{200B}\x{200C}\x{200E}\x{200F}\x{2028}\x{2029}\x{202A}-\x{202E}\x{2066}-\x{2069}]' ' '
}

# Add `sort:updated-desc` to a search query, unless it already has a sort: qualifier
# (text inside double quotes is a search phrase, not a qualifier). GitHub rejects an
# uppercase SORT:, so the key of an existing qualifier is lowercased; the rest is kept.
def gh-search-sorted [search: string]: nothing -> string {
    let unquoted = ($search | str replace --all --regex '"[^"]*"' '""')
    if $unquoted =~ '(?i)(^|\s)sort:' {
        # The lookahead (an even number of quotes follows) skips quoted phrases
        $search | str replace --all --regex '(?i)(^|\s)sort:(?=(?:[^"]*"[^"]*")*[^"]*$)' '${1}sort:'
    } else {
        $"($search) sort:updated-desc" | str trim
    }
}

# Show a GitHub issue with its labels, body and comments, as Markdown
#
# Usage:
#   ops github issue <number>
#   ops github issue 139
#
def "main github issue" [
    number: int   # issue number
] {
    let res = (^gh issue view ($number | into string) --repo $GH_REPO --json number,title,state,labels,body,comments,url | complete)
    if $res.exit_code != 0 {
        error make { msg: $"gh issue view failed: ($res.stderr | str trim)" }
    }
    let i = ($res.stdout | from json)

    let header = [
        $"# [($i.state)] #($i.number) — ($i.title)"
        $"URL: ($i.url)"
    ]
    let labels = if ($i.labels | is-empty) { [] } else {
        [$"Labels: ($i.labels | get name | str join ', ')"]
    }
    let comments = if ($i.comments | is-empty) { [] } else {
        ["\n---"] ++ ($i.comments | each { |c|
            $"\n**($c.author.login)** ($c.createdAt | str substring 0..9)\n($c.body)"
        })
    }

    $header ++ $labels ++ ["" $i.body] ++ $comments | str join "\n"
}

# List issues across all the cluster-related GitHub repos in one table, newest update first
#
# A repo that cannot be read gives a WARN on stderr and is skipped; the command
# fails only if every repo failed. With --limit, each repo gives its most recently
# updated issues; a sort: qualifier in --search changes which issues are picked, but
# the merged table is always newest update first.
#
# Usage:
#   ops github issues-all
#   ops github issues-all --repo freshrss --state all
#   ops github issues-all --label bug --search "in:title kafka"
#   ops github issues-all --json | from json
#
def "main github issues-all" [
    --repo: string             # only this repo: short name (freshrss) or full (jconlon/freshrss)
    --label: string            # only issues with this label
    --search: string           # GitHub issue search query
    --state: string = "open"   # open, closed or all
    --limit: int = 50          # maximum issues per repo (1 to 500)
    --json                     # print JSON instead of a table
] {
    if $state not-in [open closed all] {
        error make { msg: $"invalid --state '($state)': use open, closed or all" }
    }
    if $limit < 1 {
        error make { msg: $"invalid --limit ($limit): must be 1 or more" }
    }
    if $limit > $GH_MAX_LIMIT {
        error make { msg: $"invalid --limit ($limit): must be ($GH_MAX_LIMIT) or less" }
    }
    let repos = if $repo == null { $GH_ALL_REPOS } else {
        let match = ($GH_ALL_REPOS | where { |r| $r == $repo or ($r | path basename) == $repo })
        if ($match | is-empty) {
            error make { msg: $"unknown --repo '($repo)': use one of ($GH_ALL_REPOS | path basename | str join ', ')" }
        }
        $match
    }

    let query = (gh-search-sorted ($search | default ""))
    mut filters = [$"--state=($state)" $"--limit=($limit)" $"--search=($query)"]
    if $label != null { $filters ++= [$"--label=($label)"] }
    let gh_args = $filters

    let results = ($repos | par-each --keep-order { |r|
        let res = (^gh issue list -R $r --json number,title,labels,updatedAt,url,state ...$gh_args | complete)
        if $res.exit_code != 0 {
            print -e $"WARN  ($r): gh issue list failed: ($res.stderr | str trim | gh-clean)"
            { ok: false, issues: [] }
        } else {
            let found = ($res.stdout | from json)
            if ($found | length) >= $limit {
                print -e $"NOTE  ($r): returned ($limit) issues, the --limit; its list may be cut"
            }
            { ok: true, issues: ($found | insert repo ($r | path basename)) }
        }
    })
    if not ($results | any { |r| $r.ok }) {
        error make { msg: "gh issue list failed for every repo (see the WARN lines above)" }
    }

    let issues = ($results | get issues | flatten | sort-by --reverse updatedAt | each { |i| {
        repo: $i.repo
        number: $i.number
        title: ($i.title | gh-clean)
        state: $i.state
        labels: ($i.labels | get name | each { gh-clean } | str join ", ")
        updated: ($i.updatedAt | str substring 0..9)
        url: $i.url
    } })
    # Without --state all every row has the same state, so the column says nothing
    let issues = if $state == "all" { $issues } else { $issues | each { reject state } }

    if $json {
        $issues | to json
    } else if ($issues | is-empty) {
        "No matching issues"
    } else {
        # nushell drops or wraps columns that do not fit, which hides or splits the URL.
        # So shorten long titles to fit the terminal (never below 40 characters) and
        # give the table all the width it needs. Piped output keeps full titles.
        let rows = if (is-terminal --stdout) {
            let widest = {|col| [$col ...($issues | get $col | into string)] | str length --grapheme-clusters | math max }
            let others = ($issues | columns | where { |c| $c != title } | each { |c| do $widest $c } | math sum)
            let frame = 3 * ($issues | columns | length) + 1   # borders + padding
            let room = ([((term size).columns - $others - $frame) 40] | math max)
            $issues | update title { |i|
                if ($i.title | str length --grapheme-clusters) <= $room { $i.title } else {
                    ($i.title | str substring --grapheme-clusters 0..<($room - 1)) + "…"
                }
            }
        } else { $issues }
        $rows | table --index false --width 1000
    }
}
