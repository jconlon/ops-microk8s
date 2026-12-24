#!/usr/bin/env nu

# Build the SELECT query for a given tag against v_freshrss_entries.
# Columns returned (tab-separated):
#   title | link | date | feed_name | category_name | author | snippet
def freshrss-query [tag: string] {
    "SELECT
    title,
    replace(link, '&amp;', '&'),
    to_char(to_timestamp(date), 'Mon DD YYYY'),
    feed_name,
    COALESCE(category_name, ''),
    COALESCE(author, ''),
    COALESCE(
        NULLIF(btrim(replace(replace(NULLIF(entry_attributes, '')::json->'enclosures'->0->>'description', chr(13), ''), chr(10), '|||')), ''),
        NULLIF(btrim(replace(replace(regexp_replace(COALESCE(content, ''), '<[^>]+>', '', 'g'), chr(13), ''), chr(10), '|||')), ''),
        ''
    )
FROM v_freshrss_entries
WHERE tag_name = '" + $tag + "'
  AND link IS NOT NULL AND link != ''
ORDER BY date DESC;"
}

# Strip pipeline junk (trailing "||...", " • From ...") that some feeds
# leave in the title column, and normalize the handful of HTML entities
# that show up in feed titles.
def clean-title [t: string] {
    $t
        | str replace --all --regex '\|\|.*$' ''
        | str replace --all --regex ' • From .*$' ''
        | str trim
        | str replace --all '&amp;' '&'
        | str replace --all '&lt;'  '<'
        | str replace --all '&gt;'  '>'
}

# Build the shared "- [title](link) — date" + optional "    - feed | category | author"
# lines from a raw tab-separated entry row's parsed parts. Shared by
# entry-to-markdown and other tag-based generators, which differ only in
# what additional bullet lines they append.
def entry-header-lines [parts: list] {
    let title = (clean-title ($parts | get 0))
    let link   = ($parts | get 1)
    let date   = ($parts | get 2)
    let feed   = ($parts | get 3)
    let cat    = ($parts | get 4)
    let author = ($parts | get 5) | str replace --regex '^;+' ''

    let author_display = if ($author == $feed) { "" } else { $author }
    let meta = ([$feed, $cat, $author_display] | filter { |p| ($p | str trim) != "" } | str join " | ")
    let base = [$"- [($title)]\(($link)\) — ($date)"]
    if ($meta | str trim) != "" { $base | append $"    - ($meta)" } else { $base }
}

# Convert a raw tab-separated entry row into a formatted markdown list item string.
def entry-to-markdown [l: string] {
    let parts = ($l | split row "\t")
    let raw_snip = (if ($parts | length) > 6 { $parts | get 6 } else { "" })

    let snip_lines = if ($raw_snip | str trim) != "" {
        ($raw_snip
            | str replace --all '&amp;' '&'
            | str replace --all '&lt;'  '<'
            | str replace --all '&gt;'  '>'
            | split row "|||"
            | filter { |line|
                let t = ($line | str trim)
                (($t | str length) > 15 and not ($t | str ends-with ":") and not ($t =~ '(?i)^(#|http|\*\*|Full video:|Follow |Via:|Support |Substack:|Cashapp:|Venmo:|PayPal:|estimated reading time|.*Merch:)') and not ($t =~ 'https?://') and not ($t =~ '\w+\.\w+/'))
            }
            | take 2
            | each { |line|
                let t = ($line | str trim)
                if ($t | str length) > 250 { ($t | str substring 0..249) + "…" } else { $t }
            })
    } else { [] }

    let snip_items = ($snip_lines | each { |s| $"    - ($s)" })
    (entry-header-lines $parts | append $snip_items) | str join "\n"
}

def "main freshrss update-technical" [
    --host (-H): string = "postgresql.verticon.com"
    --news-file: string = "/home/jconlon/git/news/docs/index.md"
] {
    let password = (
        ^kubectl get secret freshrss-role-password -n postgresql-system -o $"jsonpath={.data.password}"
        | ^base64 -d
        | str trim
    )

    let link_lines = (
        with-env { PGPASSWORD: $password } {
            ^psql -h $host -p 5432 -U freshrss -d freshrss -t -A -F (char tab) -c (freshrss-query "technical")
        }
        | lines
        | filter { |l| ($l | str trim) != "" }
        | each { |l| entry-to-markdown $l }
    )

    if ($link_lines | is-empty) {
        error make { msg: "No links returned from database — aborting to protect the news file." }
    }

    let file_lines = (open $news_file | lines)

    let heading_idx = (
        $file_lines
        | enumerate
        | where { |row| $row.item == "### Technical" }
        | first
        | get index
    )

    let next_heading_idx = (
        $file_lines
        | enumerate
        | skip ($heading_idx + 1)
        | where { |row| ($row.item | str starts-with "## ") or ($row.item | str starts-with "### ") }
        | first
        | get index
    )

    let before = ($file_lines | take ($heading_idx + 2))
    let after  = ($file_lines | skip ($next_heading_idx - 1))

    ($before | append $link_lines | append "" | append $after | str join "\n") + "\n"
    | save --force $news_file

    print $"Updated ($news_file) ### Technical with ($link_lines | length) links."
}

def "main freshrss update-news" [
    --host (-H): string = "postgresql.verticon.com"
    --news-file: string = "/home/jconlon/git/news/docs/index.md"
] {
    let password = (
        ^kubectl get secret freshrss-role-password -n postgresql-system -o $"jsonpath={.data.password}"
        | ^base64 -d
        | str trim
    )

    let link_lines = (
        with-env { PGPASSWORD: $password } {
            ^psql -h $host -p 5432 -U freshrss -d freshrss -t -A -F (char tab) -c (freshrss-query "publish")
        }
        | lines
        | filter { |l| ($l | str trim) != "" }
        | each { |l| entry-to-markdown $l }
    )

    if ($link_lines | is-empty) {
        error make { msg: "No links returned from database — aborting to protect the news file." }
    }

    let file_lines = (open $news_file | lines)

    let latest_idx = (
        $file_lines
        | enumerate
        | where { |row| $row.item == "### Latest" }
        | first
        | get index
    )

    let next_heading_idx = (
        $file_lines
        | enumerate
        | skip ($latest_idx + 1)
        | where { |row| ($row.item | str starts-with "## ") or ($row.item | str starts-with "### ") }
        | first
        | get index
    )

    let before = ($file_lines | take ($latest_idx + 2))
    let after  = ($file_lines | skip ($next_heading_idx - 1))

    let new_content = ($before | append $link_lines | append "" | append $after | str join "\n") + "\n"

    let byline_date = (date now | format date "%b %d %H:%M")
    let new_byline  = $"**Information Perspectives For ($byline_date)**"
    ($new_content | str replace --regex '\*\*Information Perspectives For [^*]+\*\*' $new_byline)
    | save --force $news_file

    print $"Updated ($news_file) with ($link_lines | length) links and by-line: ($new_byline)."
}

# Build the SELECT query for starred (favorited) entries, deduped by entry
# (v_freshrss_entries has one row per entry/tag pair) and ordered by category
# then date so the caller can group consecutive rows by category.
def freshrss-starred-query [] {
    "SELECT
    title,
    replace(link, '&amp;', '&'),
    to_char(to_timestamp(date), 'Mon DD YYYY'),
    feed_name,
    COALESCE(category_name, ''),
    COALESCE(author, ''),
    COALESCE(
        NULLIF(btrim(replace(replace(NULLIF(entry_attributes, '')::json->'enclosures'->0->>'description', chr(13), ''), chr(10), '|||')), ''),
        NULLIF(btrim(replace(replace(regexp_replace(COALESCE(content, ''), '<[^>]+>', '', 'g'), chr(13), ''), chr(10), '|||')), ''),
        ''
    )
FROM (
    SELECT DISTINCT ON (entry_id) *
    FROM v_freshrss_entries
    WHERE is_favorite = 1
      AND link IS NOT NULL AND link != ''
) e
ORDER BY category_name NULLS LAST, date DESC;"
}

# Export starred (favorited) FreshRSS entries grouped by category to a standalone
# markdown page — unlike update-news/update-technical, this writes a complete new
# file rather than patching a section of an existing one. is_favorite is left
# untouched, so the page just reflects current favorites on every run.
#
# Usage:
#   ops freshrss update-starred
#
def "main freshrss update-starred" [
    --host (-H): string = "postgresql.verticon.com"
    --news-file: string = "/home/jconlon/git/news/docs/starred.md"
] {
    let password = (
        ^kubectl get secret freshrss-role-password -n postgresql-system -o $"jsonpath={.data.password}"
        | ^base64 -d
        | str trim
    )

    let rows = (
        with-env { PGPASSWORD: $password } {
            ^psql -h $host -p 5432 -U freshrss -d freshrss -t -A -F (char tab) -c (freshrss-starred-query)
        }
        | lines
        | filter { |l| ($l | str trim) != "" }
    )

    if ($rows | is-empty) {
        error make { msg: "No starred entries returned from database — aborting to protect the starred file." }
    }

    let groups = (
        $rows
        | group-by { |l| let cat = ($l | split row "\t" | get 4); if ($cat | str trim) == "" { "Uncategorized" } else { $cat } }
        | transpose category entries
        | sort-by category
    )

    let sections = (
        $groups
        | each { |g|
            [$"## ($g.category)" ""] | append ($g.entries | each { |l| entry-to-markdown $l }) | append ""
        }
        | flatten
    )

    (["# Starred Articles" ""] | append $sections | str join "\n") + "\n"
    | save --force $news_file

    print $"Wrote ($news_file) with ($rows | length) starred entries across ($groups | length) categories."
}

# Build a markdown list item directly from a decoded atom-entries record.
# Every record in the bucket is, by pipeline design, a reviewed article —
# freshrss-streams only ever emits an entry into this pipeline once it's
# been tagged 'review' in FreshRSS — so there's no tag to check here, just
# fields to render.
def entry-from-avro-record [r: record] {
    let title = (clean-title $r.title)
    let link  = $r.id
    let date  = ((if ($r.published != null) { $r.published } else { $r.updated }) | into datetime | format date "%b %d %Y")

    let feed   = ($r.source_feed_name | default "")
    let author = ($r.author_name | default "")
    # NOTE: freshrss-streams' `categories` array is naively space-split
    # upstream (e.g. "Middle East" arrives as separate "#Middle"/"East"
    # items) — a known data-quality quirk in that pipeline, not something
    # to fix here. Displayed as-is.
    let cats = ($r.categories | default [])

    let feed_line   = if ($feed | str trim) != "" { [$"    - Feed: ($feed)"] } else { [] }
    let author_line = if ($author | str trim) != "" { [$"    - Author: ($author)"] } else { [] }
    let cats_line   = if ($cats | length) > 0 { [$"    - Categories: ($cats | str join ', ')"] } else { [] }

    let summary_line = if ($r.summary != null) and (($r.summary | str trim) != "") {
        [$"    - Summary: ($r.summary)"]
    } else { [] }

    let bullets = ($r.vi_summary_bullets | default [])
    let highlight_lines = if ($bullets | length) > 0 {
        ["    - Highlights:"] | append ($bullets | each { |b| $"        - ($b)" })
    } else { [] }

    (
        [$"- [($title)]\(($link)\) — ($date)"]
        | append $feed_line
        | append $author_line
        | append $cats_line
        | append $summary_line
        | append $highlight_lines
    ) | str join "\n"
}

# Export every entry in the Ceph atom-entries bucket to a standalone
# markdown Review page (issue #117).
#
# The bucket needs no tag filtering: freshrss-streams' pipeline only
# processes entries after they're tagged 'review' in FreshRSS, so every
# Avro object it emits already is a reviewed article — 'review' is a
# workflow trigger, not a persistent category, and isn't (and doesn't need
# to be) stored anywhere in the record itself. Each entry renders from its
# own Avro fields: LLM summary bullets when fully processed, falling back
# to the LLM's short narrative summary, or just the title/link/date/meta
# line if neither is available.
#
# Usage:
#   ops freshrss update-review
#
def "main freshrss update-review" [
    --bucket: string = "atom-entries"
    --review-file: string = "/home/jconlon/git/news/docs/review.md"
] {
    # Read-only download with rclone (#196). Credentials: the dotfiles teller
    # file RCLONE_TELLER (scripts/media.nu) maps GSM access-key-ceph-lab /
    # secret-key-ceph-lab, the shared RGW user postgresql-backup-user (the
    # same key the atom-entries-s3-sink connector uses via
    # kafka-connect-secret). It is not scoped to this bucket: it also owns
    # music-library, pictures, restic-backups and postgresql-backups, so
    # --bucket is limited to an allowlist. media-rclone-teller (media.nu)
    # returns rclone's real exit code (-1 if teller itself failed).
    let allowed = ["atom-entries"]
    if $bucket not-in $allowed {
        error make { msg: $"--bucket ($bucket) is not allowed: use one of ($allowed | str join ', ')" }
    }
    let tmp_dir = (mktemp -d)
    # try/catch as a finally: the temp dir is removed on every path
    let result = (try {
        let rc = (media-rclone-teller $RCLONE_TELLER ["copy" "--fast-list" $"ceph:($bucket)" $tmp_dir])
        if $rc != 0 {
            error make { msg: (if $rc == -1 { "no exit code recorded (teller failed or the run was interrupted; see above)" } else { $"rclone copy of ceph:($bucket) failed with exit ($rc)" }) }
        }
        # uv run --script reads the decoder's inline metadata (fastavro), so it
        # works whichever venv the caller's shell has active (e.g. the news repo's).
        { records: (^uv run --quiet --script scripts/decode_atom_entries.py $tmp_dir | from json) }
    } catch { |err| { error: $err.msg } })
    rm -rf $tmp_dir
    if ($result.error? != null) {
        error make { msg: $result.error }
    }
    let records = $result.records

    if ($records | is-empty) {
        error make { msg: "No records found in the atom-entries bucket — aborting to protect the review file." }
    }

    let entries = ($records | each { |r| entry-from-avro-record $r })

    (["# Review" ""] | append $entries | str join "\n") + "\n"
    | save --force $review_file

    print $"Wrote ($review_file) with ($entries | length) reviewed entries from atom-entries."
}

# Query FreshRSS entries tagged 'publish' and output a markdown link list.
#
# Connects directly to postgresql.verticon.com, runs the publish query via
# v_freshrss_entries, and prints results as a markdown list.
#
# Usage:
#   ops freshrss publish-links
#
def "main freshrss publish-links" [
    --host (-H): string = "postgresql.verticon.com"
] {
    let password = (
        ^kubectl get secret freshrss-role-password -n postgresql-system -o $"jsonpath={.data.password}"
        | ^base64 -d
        | str trim
    )

    let markdown = (
        with-env { PGPASSWORD: $password } {
            ^psql -h $host -p 5432 -U freshrss -d freshrss -t -A -F (char tab) -c (freshrss-query "publish")
        }
        | lines
        | filter { |l| ($l | str trim) != "" }
        | each { |l| entry-to-markdown $l }
        | str join "\n"
    )

    print $markdown
}

# Build the SELECT query for RSS feed generation (publish tag, RFC 822 dates, limited to 50 items).
def freshrss-rss-query [] {
    "SELECT
    title,
    replace(link, '&amp;', '&'),
    to_char(to_timestamp(date) AT TIME ZONE 'UTC', 'Dy, DD Mon YYYY HH24:MI:SS') || ' +0000',
    feed_name,
    COALESCE(category_name, ''),
    COALESCE(
        NULLIF(btrim(replace(replace(NULLIF(entry_attributes, '')::json->'enclosures'->0->>'description', chr(13), ''), chr(10), '|||')), ''),
        NULLIF(btrim(replace(replace(regexp_replace(COALESCE(content, ''), '<[^>]+>', '', 'g'), chr(13), ''), chr(10), '|||')), ''),
        ''
    )
FROM v_freshrss_entries
WHERE tag_name = 'publish'
  AND link IS NOT NULL AND link != ''
ORDER BY date DESC
LIMIT 50;"
}

# Convert a raw tab-separated entry row into an RSS <item> XML string.
def entry-to-rss-item [l: string] {
    let parts = ($l | split row "\t")
    let title = ($parts | get 0)
        | str replace --all --regex '\|\|.*$' ''
        | str replace --all --regex ' • From .*$' ''
        | str trim
        | str replace --all '&amp;' '&'
        | str replace --all '&lt;'  '<'
        | str replace --all '&gt;'  '>'
        | str replace --all '&'     '&amp;'
        | str replace --all '<'     '&lt;'
        | str replace --all '>'     '&gt;'
    let link    = ($parts | get 1) | str replace --all '&' '&amp;'
    let pubdate = ($parts | get 2)
    let feed    = ($parts | get 3)
    let raw_snip = (if ($parts | length) > 5 { $parts | get 5 } else { "" })

    let snip = ($raw_snip
        | str replace --all '|||' ' '
        | str trim)

    let desc_text = if ($snip | str trim) != "" { $snip } else { $feed }

    $"    <item>
      <title>($title)</title>
      <link>($link)</link>
      <guid>($link)</guid>
      <pubDate>($pubdate)</pubDate>
      <category>($feed)</category>
      <description><![CDATA[($desc_text)]]></description>
    </item>"
}

# Generate an RSS 2.0 feed from FreshRSS 'publish'-tagged entries and write to feed.xml.
#
# Connects directly to postgresql.verticon.com, queries the 50 most recent published
# entries, and writes a valid RSS 2.0 feed to the news docs directory for deployment
# at https://verticon.com/news/feed.xml.
#
# Usage:
#   ops freshrss update-feed
#
def "main freshrss update-feed" [
    --host (-H): string = "postgresql.verticon.com"
    --feed-file: string = "/home/jconlon/git/news/docs/feed.xml"
] {
    let password = (
        ^kubectl get secret freshrss-role-password -n postgresql-system -o $"jsonpath={.data.password}"
        | ^base64 -d
        | str trim
    )

    let items = (
        with-env { PGPASSWORD: $password } {
            ^psql -h $host -p 5432 -U freshrss -d freshrss -t -A -F (char tab) -c (freshrss-rss-query)
        }
        | lines
        | filter { |l| ($l | str trim) != "" }
        | each { |l| entry-to-rss-item $l }
    )

    if ($items | is-empty) {
        error make { msg: "No entries returned from database — aborting to protect the feed file." }
    }

    let now = (date now | format date "%a, %d %b %Y %H:%M:%S %z")
    let items_xml = ($items | str join "\n")

    let feed = $"<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<rss version=\"2.0\" xmlns:atom=\"http://www.w3.org/2005/Atom\">
  <channel>
    <title>Condor Research Network</title>
    <link>https://verticon.com/news/</link>
    <description>Information Perspectives — curated news and analysis</description>
    <atom:link href=\"https://verticon.com/news/feed.xml\" rel=\"self\" type=\"application/rss+xml\"/>
    <lastBuildDate>($now)</lastBuildDate>
    <language>en-us</language>
($items_xml)
  </channel>
</rss>
"

    $feed | save --force $feed_file
    print $"Updated ($feed_file) with ($items | length) items."
}

# Connect to the FreshRSS PostgreSQL database via psql.
#
# Connects directly to the external PostgreSQL readonly replica at
# postgresql.verticon.com using credentials from the cluster secret.
#
# Usage:
#   ops freshrss psql
#
def "main freshrss psql" [
    --host (-H): string = "postgresql.verticon.com"
] {
    let password = (
        ^kubectl get secret freshrss-role-password -n postgresql-system -o $"jsonpath={.data.password}"
        | ^base64 -d
        | str trim
    )

    print "Connecting to freshrss database..."

    with-env { PGPASSWORD: $password } {
        ^psql -h $host -p 5432 -U freshrss -d freshrss
    }
}
