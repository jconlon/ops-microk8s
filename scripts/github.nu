#!/usr/bin/env nu

# GitHub issue commands for this repo
#
# Usage:
#   ops github issue <number>

const GH_REPO = "jconlon/ops-microk8s"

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
