# Scripts

Operational scripts for the MicroK8s cluster. NuShell scripts are invoked via the `ops` wrapper at the repo root (on `PATH` inside the devbox shell; run `ops` alone to list every command). Bash scripts are called directly or by systemd services.

## Structure

```
scripts/
├── alertmanager.nu              # Alertmanager polling + notify-send desktop alerts (nushell)
├── argo.nu                      # Argo Workflows UI login token (nushell)
├── argocd.nu                    # ArgoCD management commands (nushell)
├── backup.nu                    # Restic backup timer + snapshot status (nushell)
├── ci.nu                        # CI pipeline end-to-end check + Argo Events status (nushell)
├── cluster.nu                   # Cluster health/status commands (nushell)
├── freshrss.nu                  # FreshRSS database access (nushell)
├── github.nu                    # GitHub issue viewer for this repo + issue list across related repos (nushell)
├── kafka.nu                     # Schema registry queries via Apicurio ccompat API (nushell)
├── lint.nu                      # Repo lint: duplicate YAML keys (`just lint-yaml`, #162), gitleaks secret scan + pre-commit hook (`just lint-secrets`, `just install-hooks`, #163), unsafe argocd credential handling (`just lint-argocd`, #205) (nushell)
├── loki.nu                      # Loki syslog/journal queries (nushell)
├── media.nu                     # rclone mirror of ~/Music, ~/Pictures/pictures to Ceph (sync, not backup; #196) (nushell)
├── decode_atom_entries.py       # Avro decoder for the Ceph atom-entries bucket, used by freshrss.nu update-review
├── test_decode_atom_entries.py  # pytest unit tests for decode_atom_entries.py
├── requirements.txt             # Python deps for decode_atom_entries.py (fastavro, pytest)
├── sync-music-to-ceph.sh        # Old mc-based music sync, kept for rollback until rclone has run two good nights (#196)
├── sync-pictures-to-ceph.sh     # Old mc-based pictures sync, kept for rollback (#196)
├── hooks/                       # Git hooks
│   ├── README.md                # pre-commit (gitleaks) and post-push (CI webhook) docs
│   └── pre-commit               # gitleaks scan of staged changes (#163); installed via `just install-hooks`
├── systemd/                     # Systemd service/timer units for sync jobs + desktop alerts
│   ├── README.md
│   ├── install.sh               # Install music sync service
│   ├── install-pictures-sync.sh # Install pictures sync service
│   ├── install-alertmanager-notify.sh  # Install alertmanager-notify (systemd --user)
│   ├── music-sync.service
│   ├── music-sync.timer         # Nightly at 00:00 (ops media sync music)
│   ├── pictures-sync.service
│   ├── pictures-sync.timer      # Nightly at 00:30 (ops media sync pictures)
│   ├── alertmanager-notify.service
│   └── alertmanager-notify.timer       # Every 5 minutes (systemd --user)
└── restic/                      # Restic backup scripts and systemd units
    └── systemd/
        ├── README-restic.md
        ├── install-restic.sh
        ├── restic-backup.service
        ├── restic-backup.timer   # Daily at 3:00 AM
        ├── restic-prune.service
        ├── restic-prune.timer    # Weekly (Sunday) at 4:00 AM
        ├── restic-verify.service
        └── restic-verify.timer   # Monthly (1st) at 5:00 AM
```

---

## NuShell Scripts

> **Note**: Claude Code sessions always run inside the devbox shell. Use direct commands — `devbox run --` prefixes are not needed.
>
> To run a script from **another directory**, use:
> ```bash
> devbox run --config /home/jconlon/git/ops-microk8s -- <script-name>
> # e.g.
> devbox run --config /home/jconlon/git/ops-microk8s -- freshrss-update-technical
> ```

Sourced by the `ops` wrapper script. Run from the `ops-microk8s` directory.

### alertmanager.nu

Polls Alertmanager for active alerts and sends desktop notifications via `notify-send` — see `scripts/systemd/README.md`'s Alertmanager Desktop Notifications section for the `systemd --user` timer that runs this every 5 minutes on mullet's desktop. Dedupes by fingerprint against `~/.cache/ops-microk8s/alertmanager-notified.json` so a still-firing alert only notifies once (plus once more on resolution).

| Command | Description |
|---|---|
| `ops alertmanager notify` | Check for new/resolved alerts and notify (`--url` defaults to `https://alertmanager.verticon.com`) |

```bash
ops alertmanager notify

# Force re-notification of everything currently active
rm ~/.cache/ops-microk8s/alertmanager-notified.json
ops alertmanager notify
```

### loki.nu

Loki log analysis commands via logcli. All commands query `http://192.168.0.220` (pre-set in devbox). Useful for investigating node issues, spurious shutdowns, and iDRAC hardware events.

| Command | Description |
|---|---|
| `ops loki node-events <node>` | Query syslog for a node (`--since 24h`, `--limit 100`, `--filter ""`) |
| `ops loki shutdown-events <node>` | Timeline of `kured` (drain/trigger/uncordon), `shutdown` (logind/systemd reboot, power-off, power key) and `boot` (kernel banner, startup finished) events (`--since 7d`). A `boot` with no `shutdown` before it means power loss, a crash or a hard reset |
| `ops loki idrac <node>` | iDRAC hardware events from a Dell R320 node (`--since 7d`) |
| `ops loki reboot-history` | Boot times + `boots` / `clean_shutdowns` / `unclean` counts for all nodes (`--since 7d`). `unclean` > 0 means a boot with no orderly shutdown before it |
| `ops loki tail <node>` | Live tail syslog for a node (`--filter ""`) |
| `ops loki journal-check <node> <text>` | Search a node's systemd journal stream for text, and report whether the stream is still flowing (`--since 24h`). First check before `kubectl debug` (issue #64) |
| `ops loki syslog-node <node>` | A node's syslog by node label, plus a stream-flowing check (`--since 1h`, `--filter ""`). Only data from 2026-05-12 on has the label |
| `ops loki node-logs` | PASS/FAIL per node for whether syslog reached Loki recently (`--since 15m`); exits 1 on any FAIL |

```bash
# Investigate puffer shutdowns over the last 7 days
ops loki shutdown-events puffer --since 7d

# Show all node boot times, boot counts, and any unclean (non-orderly) boots
ops loki reboot-history --since 30d

# Check iDRAC events for all Dell nodes
ops loki idrac puffer --since 30d
ops loki idrac carp --since 7d

# Search for a specific term in puffer syslog
ops loki node-events puffer --filter "ACPI" --since 24h

# Live tail
ops loki tail puffer
ops loki tail puffer --filter "iDRAC"
```

Also available as `just` recipes:
```bash
just loki-shutdown-events puffer 7d
just loki-reboot-history 30d
just loki-idrac puffer 7d
just loki-node-events puffer 24h
just loki-tail puffer
just loki-journal-check gold "OOM" 48h
just loki-syslog-node mullet 6h disk
just loki-node-logs
```

---

### cluster.nu

Cluster health and status commands. Queries Prometheus — no SSH required.

| Command | Description |
|---|---|
| `ops cluster node-uptime` | Show uptime for all 8 nodes via Prometheus |
| `ops cluster node-status` | Show uptime + kured reboot-required status for all nodes |
| `ops cluster pods-unhealthy` | Pods that aren't Running/Succeeded, have a container stuck waiting (CrashLoopBackOff etc.), or are Running but not ready. Prints "No unhealthy pods" otherwise |
| `ops cluster puffer-powerkey` | Check puffer's power key mitigations (issue #59) through a `kubectl debug` pod; exits 1 on any FAIL |

```bash
ops cluster node-uptime
ops cluster node-status
ops cluster pods-unhealthy     # just pods-unhealthy
ops cluster puffer-powerkey    # just puffer-powerkey-status
```

---

### ci.nu

| Command | Description |
|---|---|
| `ops ci build-e2e` | End-to-end CI check: Kaniko build via `image-build-push`, Harbor image + cache checks, PR check, then cleanup (`--timeout 15min`). Takes 3–10 min; run after CI pipeline changes. `ops ci build-e2e --help` lists the steps and prerequisites |
| `ops ci events-status` | Argo Events pods, EventBus/EventSource/Sensor resources and service IPs |

```bash
ops ci build-e2e        # just test-build-e2e
ops ci events-status    # just argo-events-status
```

Cleanup (delete the Workflow, close the test PR, delete the `image-update/<tag>` branch) runs whether the check passes or fails, but not on Ctrl+C — clean up by hand if you interrupt it.

---

### backup.nu

| Command | Description |
|---|---|
| `ops backup status` | restic-backup timer/service state from systemd (last/next trigger, last result, exit status) plus the latest snapshots from the Ceph repo (`--latest 5`). Credentials come from `~/dotfiles/restic/restic/.teller-restic-ceph.yml` via teller |
| `ops backup restic <args>` | Run any restic command against the Ceph repository, with address and credentials from the same teller config. Use this instead of plain `restic`, which takes whatever `RESTIC_*` the shell has (#190) |

```bash
ops backup status              # just backup-status
ops backup status --latest 10
ops backup restic snapshots    # just restic snapshots
```

---

### media.nu

rclone mirror of the local media folders into their Ceph RGW buckets (#196). **A sync, not a backup**: a local delete or damage reaches the bucket on the next run. `~/Music` and `~/Pictures` have **no restic backup today** (excluded in dotfiles `restic/restic/restic-excludes.txt`); a real backup is planned in #208. Bucket versioning (30-day noncurrent versions) is only an undo window for a bad sync.

| Command | Description |
|---|---|
| `ops media sync <music\|pictures> [--dry-run] [--max-delete N] [--max-transfer SIZE]` | `~/Music` → `music-library`, `~/Pictures/pictures` → `pictures`. Pass 1 `rclone sync --size-only` (new, resized, deleted files; guard `--max-delete` 120 / 250 and `--max-delete-size 5G`), pass 2 `rclone copy --update --use-server-modtime --no-update-modtime` (same-size edits). Both passes stop at `--max-transfer` (default 20G per pass; raise it by hand for an intended bulk change). Hidden files and folders skipped. Refuses a missing, non-directory or empty source. One run per target at a time (flock on `~/.cache/ops-media-<target>.lock`). Exit codes: rclone's own (7 = delete guard hit, 8 = transfer guard hit, both reported), 1 if no exit code was recorded (teller failed or the run was interrupted), 75 if another run holds the lock (a failure on purpose: the night was skipped). Run nightly by the `music-sync` / `pictures-sync` units |
| `ops media check [<music\|pictures>]` | Read-only: `rclone check --size-only` both ways (same excludes) plus the last result of the sync timers/services. Warns on local files with an mtime in the future (pass 2 would upload them every night). The table tells differences (rclone exit 1) from errors (other codes, or no exit code recorded); exits 1 on either |

```bash
ops media sync music --dry-run     # just media-sync music --dry-run
ops media check                    # just media-check
```

- **Credentials:** the remote `ceph` exists only as environment variables (`rclone --config ""`, no rclone.conf). Non-secret fields are set in the script; the keys come from `/home/jconlon/dotfiles/rclone/.teller-rclone-ceph.yml` (GSM `access-key-ceph-lab` / `secret-key-ceph-lab`, the shared RGW user `postgresql-backup-user`) via `teller run`. teller passes the child only `HOME`/`PATH`/`USER` (and `PWD`/`SHLVL`) plus the secrets, so the non-secret fields go through `env` inside `teller run`. teller 1.5.6 also turns every non-zero child exit into 1, so rclone runs in a small `sh -c` wrapper that writes rclone's real exit code to a temp file (no code there = teller failed or the run was interrupted). `ops freshrss update-review` uses the same remote and wrapper.
- **Overwrites and quota:** objects that a pass overwrites (or deletes) become noncurrent versions, kept 30 days, and count against the shared 500 GiB RGW quota that restic and PostgreSQL backups also use. That is why both passes have `--max-transfer`. A `--dry-run` does not test that guard: it shows what would be uploaded, so check the sizes in its output yourself.
- **Testing without Ceph:** set both `OPS_MEDIA_TEST_SRC=<dir>` and `OPS_MEDIA_TEST_DEST=<local dir under /tmp or $TMPDIR>` (checked after `realpath -m`, so a symlink in the path cannot lead out of /tmp): `ops media sync music` then runs rclone directly, without teller, and never touches Ceph. `OPS_MEDIA_TEST_SRC` without `OPS_MEDIA_TEST_DEST`, or a test destination outside /tmp / `$TMPDIR`, is refused (so a leftover test source can never be synced into a bucket); the old names `OPS_MEDIA_SRC` / `OPS_MEDIA_DEST` are refused too. In test mode only, `OPS_MEDIA_TEST_TELLER_CONFIG=<teller file>` (e.g. one with `providers: {}`) runs rclone through teller, to test the exit-code wrapper.
- For bucket policy, lifecycle and versioning admin (which rclone lacks) `aws` (awscli2) is in devbox.

---

### github.nu

| Command | Description |
|---|---|
| `ops github issue <number>` | Render an issue from `jconlon/ops-microk8s` as Markdown: state, title, URL, labels, body, then comments |
| `ops github issues-all [flags]` (`just issues-all [flags]`) | One table of issues across the cluster-related GitHub repos (`GH_ALL_REPOS` in `github.nu`), newest update first. Flags: `--repo <name>` (short or full), `--label`, `--search`, `--state open\|closed\|all` (default open), `--limit <n>` per repo (default 50, max 500; keeps the most recently updated unless `--search` has its own `sort:`; a NOTE on stderr says when a repo hit the limit), `--json`. `--state all` adds a `state` column. A repo that fails gives a WARN on stderr and is skipped; the command fails only if all of them fail. The output mixes in titles from private repos, so do not paste it into public issues, PRs or `docs/` |

```bash
ops github issue 139           # just issue 139
ops github issues-all          # just issues-all
just issues-all --repo freshrss --state all --limit 10
just issues-all --search "in:title kafka"
ops github issues-all --json | from json    # nushell
```

---

### kafka.nu

Schema registry queries against Apicurio Registry's Confluent-compatible API (`https://schema-registry.verticon.com/apis/ccompat/v6`). The old Confluent Schema Registry (`192.168.0.214:8081`) has been decommissioned.

| Command | Description |
|---|---|
| `ops kafka schema-list` | List all registered schema subjects |
| `ops kafka schema-get <subject>` | Show the latest schema for a subject (schema parsed into a record) |
| `ops kafka schema-versions <subject>` | List all versions of a subject |
| `ops kafka schema-config` | Show global compatibility level |

```bash
ops kafka schema-list
ops kafka schema-get atom.entries-value
ops kafka schema-versions atom.entries-value
```

---

### lint.nu

| Command | Description |
|---|---|
| `ops lint yaml [paths...]` | Parse every tracked or untracked-not-ignored `*.yaml`/`*.yml` (or the given paths) with nushell's `from yaml`, which rejects duplicate mapping keys; prints `file:line:key` and exits 1 on any duplicate. Multi-document files are fine. A file that does not parse (or is not UTF-8) also fails the lint and is listed as `parse error: file:line: kind` (parser error kind and line only, never file text); a path argument that does not exist prints one error line and exits 1. Real Helm templates (bare `{{ }}`) can be skipped in the no-arg run by adding their repo-relative path to `LINT_YAML_EXCLUDE` in `lint.nu` (empty today). Only the first duplicate per file is reported |
| `ops lint secrets [--staged \| --history]` | gitleaks secret scan (#163), always `--redact`: prints only `rule  file:line [@ short-sha]` and a one-line summary, never the matched text; the JSON report goes to a temp dir that is deleted after reading, and only gitleaks warning lines (paths/counts, colours stripped) are passed on. Default scans the working tree (`gitleaks dir` with `.gitleaks-tree.toml`, which extends `.gitleaks.toml` and skips the git-ignored `.venv`/`.devbox`/`.worktrees`/`.dot-agent-deck` dirs) and drops findings in git-ignored files; `--staged` scans staged changes (the pre-commit hook); `--history` scans every commit; `--staged` also warns (`file:line`, does not fail) when the staged changes add a line containing `gitleaks:allow`, which makes gitleaks skip every finding on that line in every mode. The tree scan (`gitleaks dir`) splits very long single-line files into chunks, so it can report a spurious `:1` finding or, in principle, miss a match that crosses a chunk boundary; `--staged`/`--history` are not affected. `--staged`/`--history` use `.gitleaks.toml` with no directory skips, so a file force-added under an ignored dir is still scanned (exception: gitleaks' built-in config skips `node_modules/`, lock files and binaries in every mode, and extending the defaults cannot undo that). `.gitleaks.toml` = built-in rules + the custom `yaml-literal-password` rule (literal value on a YAML key ending in `password`/`passwd`, in `*.yaml`/`*.yml`; keys may contain spaces, quoted keys need no space after `:` (`"password":"x",`): double-quoted or single-quoted (spaces, `\"` / `''` escapes, any first character) or plain, after an optional YAML tag `!!str` and/or anchor `&a`, with an optional trailing `,` or comment, CRLF line endings included; values that are, as a whole, a template/reference `{{ ... }}`, `${VAR}`, `$(cmd)` or a letters-only `<placeholder>`, a boolean/null, an alias `*a`, a placeholder word such as `changeme`/`example`/`xxxx`, or an `existingSecret*Password:` key are excluded. **Not covered:** flow mappings `{password: x}` and several JSON keys on one line, block scalars `password: |`, the two-line env form `- name: X_PASSWORD` / `value: ...`, a whole-value template/reference with a literal inside (`{{ a }}x{{ b }}`, `${VAR:-x}`) or a letters-only `<abc>`, non-YAML files, and any line containing `gitleaks:allow` (grep diffs for it in review)) + narrow false-positive allowlists, each with its reason; `.gitleaksignore` = fingerprints of rotated/revoked secrets left in history, each entry starting with the full 40-hex commit sha (an entry without one would apply to every commit and the working tree, so the command rejects it with exit 2). Exits 1 on findings, 2 on a gitleaks error, a malformed `.gitleaksignore` entry, or when both flags are given (a mistyped flag is rejected by nu's parser with exit 1). gitleaks comes from devbox.json |
| `ops lint argocd` | Fail (exit 1) if a non-comment line in `scripts/*.nu` turns off argocd TLS or host key verification, or passes a password or `--*secret*` value (variable, expression or literal), a bearer/auth token or an `Authorization`/`Bearer` `--header` or `-H` in argv, where `ps` shows it (#205). Checks line by line. One exception: the one `--password` of the `argocd login` call in `argocd.nu`, which needs its own fix |
| `ops lint install-hook [--force]` | Write a small regular-file stub to `<git common dir>/hooks/pre-commit` (copied, not symlinked: git silently skips a symlinked hook whose target is missing). At commit time the stub runs `scripts/hooks/pre-commit` from the checked-out tree (`ops lint secrets --staged`), or **blocks the commit** if that script is missing (e.g. a branch from before #163) or lacks the exact line `exec nu ./ops lint secrets --staged` (emptied, truncated, or the command only in a comment); all worktrees share it. It runs the checked-out branch's script, so do not commit on untrusted branches; `--staged` reads `.gitleaks.toml`/`.gitleaksignore` from the working tree, not the index. Re-running is a no-op; an older stub, or a round-1 symlink that resolves to `scripts/hooks/pre-commit` in a worktree of this same repo, is replaced (a symlink to any other repo's hook is foreign: refused without `--force`). Refuses if `core.hooksPath` is set or a different pre-commit hook exists (`--force` moves it to `pre-commit.bak.<timestamp>` first). Opt-in: run it once per clone. Skip the scan for one commit with `git commit --no-verify` |

```bash
ops lint yaml                  # just lint-yaml
ops lint secrets               # just lint-secrets            (working tree)
ops lint secrets --staged      # just lint-secrets --staged   (what the hook runs)
ops lint secrets --history     # just lint-secrets --history  (full history)
ops lint argocd                # just lint-argocd
ops lint install-hook          # just install-hooks
```

---

### argo.nu

Argo Workflows UI/API commands (issue #152). argo-server runs with `--auth-mode=client`, so the UI at https://workflows.verticon.com asks for a Kubernetes bearer token.

| Command | Description |
|---|---|
| `ops argo token` | Copy `Bearer <token>` for the `argo-ui` ServiceAccount (Secret `argo-workflows/argo-ui.service-account-token`) to the clipboard. The clipboard is cleared after 60 s if it still holds the token (no xclip `-loops 1`: the GNOME/Wayland clipboard bridge used up the single loop at once); the token is never printed |
| `ops argo clipboard-clear` | Internal — started detached by `ops argo token`; not run by hand. After the wait it clears the clipboard if it still holds the token (or cannot be read) |

```bash
ops argo token      # just argo-token — then paste into the UI login box
```

The `argo` CLI does not need this: it runs in kube mode with your kubeconfig. Rotate the token by deleting the Secret (ArgoCD recreates it), then run `ops argo token` again. Until #144 (RBAC not enforced) is fixed the token is effectively cluster-admin and never expires — treat it like a root credential. See README.md's "Logging in to the UI".

### argocd.nu

ArgoCD server management commands.

| Command | Description |
|---|---|
| `ops argocd login` | Authenticate to ArgoCD (fetches password from cluster secret automatically) |
| `ops argocd logout` | Log out from ArgoCD |
| `ops argocd add-repo <url> [--username U] [--teller-config F] [--env-var V] [--stdin]` | Add or update an `https://github.com/<owner>/<repo>` credential (#205). The token comes from GSM through `teller/.teller-argocd.yml` (env var `ARGOCD_REPO_TOKEN_<REPO NAME>`) or, with `--stdin`, from a pipe; argocd reads it on stdin, so it is never printed or in argv. `--upsert` turns TLS verification to GitHub back on for an older credential. ArgoCD tests the token against GitHub before storing it. Always uses the argocd context and server `argocd.verticon.com`, whichever is current, and checks first that its server entry in `~/.config/argocd/config` does not skip TLS (`insecure` or `plain-text`, which one `y` at an `argocd login` TLS prompt saves); it reads the `servers` and `contexts` lists, never `users` (the session tokens). With `--stdin`, a failure of the command that prints the token is not detected. Exits 2 without calling argocd on a bad URL, a teller failure, `ARGOCD_SERVER`, `ARGOCD_OPTS` or `ARGOCD_CONFIG_DIR` set, `~/.argocd` present, `XDG_CONFIG_HOME` other than `~/.config`, a server entry that is missing, skips TLS or has `core` on (kubeconfig instead of the ArgoCD server), a context that is missing or points to another server, a config key or shape that argocd does not write (e.g. `Insecure`, a YAML merge key), or a token that is empty or contains whitespace; otherwise argocd's exit code. Needs `ops argocd login` |
| `ops argocd list-repo` | List configured repositories |
| `ops argocd list-app` | List configured applications |
| `ops argocd sync-check [--strict]` | Read-only (kubectl): exits 1 if any Application has sync status `Unknown` or a `ComparisonError` (e.g. an expired repo credential; such an app stays Healthy). OutOfSync only warns, because ArgoCD can still read the repo and it is normal during a deploy; `--strict` fails on it too. Exits 2 if no Application can be listed. Shows ArgoCD's last comparison, so hard-refresh first after a credential change. Also run by `just test-suite argocd` |

```bash
ops argocd login
ops argocd login --server argocd.verticon.com --username admin
ops argocd add-repo https://github.com/jconlon/ops-microk8s   # just argocd-add-repo <url>
ops argocd sync-check                                         # just argocd-sync-check
```

### freshrss.nu

FreshRSS database commands. Each command connects directly to `postgresql.verticon.com:5432` (the readonly replica exposed via MetalLB), fetches credentials from the `freshrss-role-password` Kubernetes secret.

All query commands use the `v_freshrss_entries` view (see [`scripts/sql/v_freshrss_entries.sql`](sql/v_freshrss_entries.sql)), which joins all FreshRSS tables and exposes every entry column at its raw, untrimmed value. To recreate the view (requires primary — port-forward or run inside the cluster):

```bash
password=$(kubectl get secret freshrss-role-password -n postgresql-system -o jsonpath="{.data.password}" | base64 -d)
kubectl port-forward -n postgresql-system svc/production-postgresql-rw 5434:5432 &
PGPASSWORD="$password" psql -h localhost -p 5434 -U freshrss -d freshrss -f scripts/sql/v_freshrss_entries.sql
```

| Command | Description |
|---|---|
| `ops freshrss psql` | Open an interactive `psql` session against the FreshRSS database |
| `ops freshrss publish-links` | Query entries tagged `publish` and print a markdown link list |
| `ops freshrss update-news` | Query entries tagged `publish` and overwrite the `### Latest` section in `news/docs/index.md` |
| `ops freshrss update-technical` | Query entries tagged `technical` and overwrite the `### Technical` section in `news/docs/index.md` |
| `ops freshrss update-review` | Render every entry in the Ceph `atom-entries` bucket (each is already review-tagged, by pipeline design) to `news/docs/review.md` |
| `ops freshrss update-feed` | Generate RSS 2.0 feed from `publish`-tagged entries and write to `news/docs/feed.xml` |

#### freshrss psql

```bash
ops freshrss psql

# Override host (default: postgresql.verticon.com)
ops freshrss psql --host postgresql.verticon.com
```

#### freshrss publish-links

Queries the FreshRSS database for all entries tagged `publish` and outputs a markdown list of links with their tags.

```bash
ops freshrss publish-links
```

Example output:

```markdown
- [Article Title](https://example.com/article) — publish, review
```

**Prerequisites:** `kubectl` context must be pointing at the MicroK8s cluster.

#### freshrss update-news

Runs the same publish-links query and overwrites the `### Latest` section in `/home/jconlon/git/news/docs/index.md` with fresh output. Aborts safely if no links are returned.

```bash
ops freshrss update-news
```

**Prerequisites:** `kubectl` context must be pointing at the MicroK8s cluster. `/home/jconlon/git/news/docs/index.md` must exist and contain a `### Latest` heading.

#### freshrss update-technical

Queries FreshRSS for entries tagged `technical` and overwrites the `### Technical` section in `/home/jconlon/git/news/docs/index.md` with fresh output. Aborts safely if no links are returned.

```bash
ops freshrss update-technical
```

**Prerequisites:** `kubectl` context must be pointing at the MicroK8s cluster. `/home/jconlon/git/news/docs/index.md` must exist and contain a `### Technical` heading.

#### freshrss update-review

Unlike the other generators, this command never touches Postgres. freshrss-streams' pipeline only ever emits an entry into the Ceph `atom-entries` bucket (see [`docs/object-storage-design.html`](../docs/object-storage-design.html)) after it's tagged `review` in FreshRSS — `review` is a workflow trigger, not a persistent category, so every Avro object in the bucket already is a reviewed article and there's nothing left to filter by. `update-review` decodes every object (deduping by entry id, since freshrss-streams re-emits an entry as it's updated), sorts newest first by publish date, and writes a standalone `/home/jconlon/git/news/docs/review.md` page (like `update-starred`, not a section patch). Each entry renders every field the Avro record carries — Feed, Author (when present), Categories (when present), Summary, and Highlights (freshrss-streams' LLM-generated bullet points, when present) — as separate labeled lines.

```bash
ops freshrss update-review
```

**Prerequisites:** the dotfiles teller file `/home/jconlon/dotfiles/rclone/.teller-rclone-ceph.yml` (GSM `access-key-ceph-lab` / `secret-key-ceph-lab`, the same key the `atom-entries-s3-sink` connector uses; until that file exists this command fails) and a valid gcloud login for teller to read GSM; `rclone` from this repo's devbox (see media.nu above; `kubectl` and `mc` are no longer used). `--bucket` accepts only `atom-entries`, and the temp download folder is removed even when a step fails; `uv` on `PATH` (the decoder runs with `uv run --script`, which installs fastavro from the script's inline metadata into uv's cache, independent of the active venv; `uv pip install -r scripts/requirements.txt` is still needed for `just test-freshrss-scripts`); `/home/jconlon/git/news/docs/` must exist.

#### freshrss update-feed

Generates an RSS 2.0 feed from FreshRSS entries tagged `publish` and writes it to `/home/jconlon/git/news/docs/feed.xml`. The feed is deployed automatically as part of `just publish-news` and `just publish-news-tech` in the news repo, and will be served at `https://verticon.com/news/feed.xml`.

The feed includes the 50 most recent published entries with title, link, publication date, source feed name, and a description snippet. Each HTML page on the news site includes a `<link rel="alternate">` autodiscovery tag pointing to the feed.

```bash
ops freshrss update-feed
```

**Prerequisites:** `kubectl` context must be pointing at the MicroK8s cluster. `/home/jconlon/git/news/docs/` must exist.

---

## Python Scripts

### decode_atom_entries.py

Helper invoked by `ops freshrss update-review` (never run directly) to decode the Avro Object Container Files mirrored from the Ceph `atom-entries` bucket. Dedupes records by `vi_entry_id` (freshrss-streams re-emits an entry as it's updated, so the same entry can appear in multiple bucket objects) keeping the latest by `updated`, and sorts newest first by publish date. Every record qualifies — nothing is filtered — since the pipeline only ever emits `review`-tagged entries in the first place.

```bash
# One-time setup
uv pip install -r scripts/requirements.txt

# Run the unit tests (synthetic Avro fixtures, no cluster/network needed)
just test-freshrss-scripts
```

---

## Bash Scripts

### sync-music-to-ceph.sh

**Superseded by `ops media sync music` (#196); kept only for rollback until the rclone units have run two good nights.** Syncs `~/Music` to the `ceph-rgw/music-library` Ceph RGW bucket using `mc mirror`. Excludes hidden files. Logs to `/var/log/music-sync.log`.

```bash
./scripts/sync-music-to-ceph.sh
```

The `music-sync` systemd unit now runs `ops media sync music` instead. See [systemd/README.md](systemd/README.md) for installation and management.

### sync-pictures-to-ceph.sh

**Superseded by `ops media sync pictures` (#196); kept only for rollback.** Syncs `~/Pictures/pictures` to the `ceph-rgw/pictures` Ceph RGW bucket using `mc mirror`. Excludes hidden files. Logs to `/var/log/pictures-sync.log`.

```bash
./scripts/sync-pictures-to-ceph.sh
```

The `pictures-sync` systemd unit now runs `ops media sync pictures` instead. See [systemd/README.md](systemd/README.md) for installation and management.

---

## Restic Backup Scripts

Restic backs up `/home/jconlon` to Ceph RGW (`s3:https://s3.verticon.com/restic-backups`). Credentials are injected via teller from the dotfiles `.teller-restic-ceph.yml` config.

The systemd units run devbox scripts from the dotfiles repo (`restic-backup-ceph`, `restic-prune-ceph`, `restic-verify-ceph` in `~/dotfiles/devbox.json`); this repo holds only the units. Retention (24 hourly, 7 daily, 4 weekly, 6 monthly, 2 yearly) is set in `restic-prune-ceph`.

To run restic by hand, use `just restic <args>` (see [backup.nu](#backupnu)), not plain `restic`.

See [restic/systemd/README-restic.md](restic/systemd/README-restic.md) for full installation and troubleshooting.

---

## Teller Configurations

Cluster teller configs live in `../teller/` (the `teller/` directory at the repo root). They pull secrets from Google Secret Manager and create Kubernetes secrets out-of-band (not managed by ArgoCD).

Run all teller commands from the `ops-microk8s` root directory within a devbox shell.

| Config | Purpose |
|---|---|
| `teller/.teller-freshrss.yml` | FreshRSS K8s secrets (`freshrss-db-credentials`, `freshrss-role-password`) |
| `teller/.teller-postgresql.yml` | PostgreSQL backup S3 credentials (`ceph-s3-credentials`) |
| `teller/.teller-argo-workflows.yml` | Argo Workflows Harbor robot account credentials |
| `teller/.teller-hasura.yml` | Hasura K8s secrets (`hasura-role-password`, `hasura-credentials`) |
| `teller/.teller-cert-manager.yml` | Cloudflare API token for cert-manager's DNS-01 `ClusterIssuer` (`cloudflare-api-token-secret`) |
| `teller/.teller-argo-events.yml` | Bearer token for the git-push webhook's `authSecret` (`argo-events/git-push-webhook-token`, key `token`; issue #141) |

> **Note:** Machine-local teller configs (restic, gitlab) remain in `~/dotfiles`. Only cluster K8s secret configs belong here.

### Example: Recreate FreshRSS secrets

```bash
# Role password (postgresql-system namespace)
teller run --config teller/.teller-freshrss.yml -- bash -c 'kubectl create secret generic freshrss-role-password \
  --namespace postgresql-system \
  --from-literal=username=freshrss \
  --from-literal=password="$FRESHRSS_ROLE_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -'

# DB credentials (freshrss namespace)
teller run --config teller/.teller-freshrss.yml -- bash -c 'kubectl create secret generic freshrss-db-credentials \
  --namespace freshrss \
  --from-literal=password="$FRESHRSS_DB_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -'
```

### Example: Create PostgreSQL backup S3 credentials

```bash
teller run --config teller/.teller-postgresql.yml -- bash -c 'kubectl create secret generic ceph-s3-credentials \
  --namespace postgresql-system \
  --from-literal=ACCESS_KEY_ID="$ACCESS_KEY_ID" \
  --from-literal=ACCESS_SECRET_KEY="$ACCESS_SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -'
```

### Loki S3 credentials bootstrap

After ArgoCD wave 1 syncs the CephObjectStoreUser, get the Rook-generated secret name and copy credentials to the `loki` namespace. This must be done before wave 2 (Loki Helm chart) deploys:

```bash
# Get the Rook-generated secret name
SECRET_NAME=$(kubectl get cephobjectstoreuser loki-logs-user -n rook-ceph \
  -o jsonpath='{.status.info.secretName}')

# Copy S3 credentials to loki namespace
ACCESS_KEY=$(kubectl get secret $SECRET_NAME -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d)
SECRET_KEY=$(kubectl get secret $SECRET_NAME -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d)
kubectl create namespace loki --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic loki-s3-credentials \
  --namespace loki \
  --from-literal=AWS_ACCESS_KEY_ID="$ACCESS_KEY" \
  --from-literal=AWS_SECRET_ACCESS_KEY="$SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -
```

### External Promtail install (mudshark/oyster/minnow)

For non-cluster Ubuntu machines, run Promtail as a systemd service to ship syslog and journal to Loki:

```bash
# On each external Ubuntu machine:
# Copy scripts/promtail-external/ to the machine, then:
sudo bash scripts/promtail-external/install.sh <hostname>
# e.g.:  sudo bash install.sh mudshark
```

The install script:
1. Creates a `promtail` system user
2. Downloads the Promtail binary from GitHub releases
3. Installs config to `/etc/promtail/promtail.yaml` (with hostname substituted)
4. Installs and starts the `promtail.service` systemd unit

Verify with: `systemctl status promtail` and `journalctl -u promtail -f`

### Example: Create Harbor secrets

> **Prerequisites:** Add `harbor-role`, `harbor-admin`, and `harbor-secret-key` (16 chars) to Google Secret Manager before running.

```bash
# Role password (postgresql-system namespace — used by CloudNativePG managed role)
teller run --config teller/.teller-harbor.yml -- bash -c 'kubectl create secret generic harbor-role-password \
  --namespace postgresql-system \
  --from-literal=username=harbor \
  --from-literal=password="$HARBOR_ROLE_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -'

# DB credentials (harbor namespace — Harbor connects to CloudNativePG)
teller run --config teller/.teller-harbor.yml -- bash -c 'kubectl create secret generic harbor-db-credentials \
  --namespace harbor \
  --from-literal=password="$HARBOR_ROLE_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -'

# Harbor credentials (harbor namespace — admin password + encryption key)
teller run --config teller/.teller-harbor.yml -- bash -c 'kubectl create secret generic harbor-credentials \
  --namespace harbor \
  --from-literal=HARBOR_ADMIN_PASSWORD="$HARBOR_ADMIN_PASSWORD" \
  --from-literal=secretKey="$HARBOR_SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -'

# S3 credentials (harbor namespace — copy from Ceph user secret created by Rook)
ACCESS_KEY=$(kubectl get secret harbor-registry-user -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d)
SECRET_KEY=$(kubectl get secret harbor-registry-user -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d)
kubectl create secret generic harbor-s3-credentials \
  --namespace harbor \
  --from-literal=REGISTRY_STORAGE_S3_ACCESSKEY="$ACCESS_KEY" \
  --from-literal=REGISTRY_STORAGE_S3_SECRETKEY="$SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -
```

---

### Example: Create Hasura secrets

> **Prerequisites:** Add `hasura-role` and `hasura-admin-secret` to Google Secret Manager before running.

```bash
# Role password (postgresql-system namespace — used by CloudNativePG managed role)
teller run --config teller/.teller-hasura.yml -- bash -c 'kubectl create secret generic hasura-role-password \
  --namespace postgresql-system \
  --from-literal=username=hasura \
  --from-literal=password="$HASURA_ROLE_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -'

# App credentials (hasura namespace — metadata DB URL + admin secret)
teller run --config teller/.teller-hasura.yml -- bash -c 'kubectl create secret generic hasura-credentials \
  --namespace hasura \
  --from-literal=HASURA_GRAPHQL_METADATA_DATABASE_URL="postgres://hasura:$HASURA_ROLE_PASSWORD@production-postgresql-rw.postgresql-system.svc.cluster.local:5432/hasura" \
  --from-literal=HASURA_GRAPHQL_ADMIN_SECRET="$HASURA_GRAPHQL_ADMIN_SECRET" \
  --dry-run=client -o yaml | kubectl apply -f -'

# App credentials (cosmo namespace — Cosmo Router forwards admin secret to Hasura subgraph)
teller run --config teller/.teller-hasura.yml -- bash -c 'kubectl create secret generic hasura-credentials \
  --namespace cosmo \
  --from-literal=HASURA_GRAPHQL_METADATA_DATABASE_URL="postgres://hasura:$HASURA_ROLE_PASSWORD@production-postgresql-rw.postgresql-system.svc.cluster.local:5432/hasura" \
  --from-literal=HASURA_GRAPHQL_ADMIN_SECRET="$HASURA_GRAPHQL_ADMIN_SECRET" \
  --dry-run=client -o yaml | kubectl apply -f -'
```

---

### cert-manager Cloudflare DNS-01 token bootstrap (issue #109)

> **Prerequisites:** Create a Cloudflare API token scoped to `Zone:DNS:Edit` on the `verticon.com` zone only (separate from Caddy's own token — see issue #109 for the dashboard steps), and add it to Google Secret Manager as `cert-manager-dns01-verticon` before running.
>
> **Why this exists:** `*.verticon.com` DNS records resolve publicly to private LAN IPs, so cert-manager's `ClusterIssuer` cannot use HTTP-01 (Let's Encrypt can never reach the cluster) — it needs the same DNS-01 mechanism Caddy already uses. See `docs/plans/2026-07-05-migrate-to-kgateway.md`'s Architectural Decisions for the full explanation.

```bash
teller run --config teller/.teller-cert-manager.yml -- bash -c '
  kubectl create secret generic cloudflare-api-token-secret \
    -n cert-manager \
    --from-literal=api-token="$CLOUDFLARE_API_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -
'
```

Once the secret exists, `cert-manager-gitops/resources/cluster-issuer.yaml`'s `dns01.cloudflare.apiTokenSecretRef` solver can resolve it, and any pending `Certificate` (e.g. `pgadmin-tls`) should issue within a minute or two.

---

### Harbor bootstrap — create registry S3 bucket

After Harbor is deployed and the `harbor-s3-credentials` secret exists in the `harbor` namespace, create the registry bucket using `mc` via `s3.verticon.com` (issue #65):

```bash
ACCESS_KEY=$(kubectl get secret harbor-s3-credentials -n harbor \
  -o jsonpath='{.data.REGISTRY_STORAGE_S3_ACCESSKEY}' | base64 -d)
SECRET_KEY=$(kubectl get secret harbor-s3-credentials -n harbor \
  -o jsonpath='{.data.REGISTRY_STORAGE_S3_SECRETKEY}' | base64 -d)

mc alias set ceph-harbor https://s3.verticon.com "$ACCESS_KEY" "$SECRET_KEY"
mc mb ceph-harbor/harbor-registry
```

> **Note**: This bucket must be created before any image pushes to `registry.verticon.com`.
> Without it, pushes fail silently with an S3 error (issue #57).

Verify the registry is working:

```bash
docker login registry.verticon.com   # admin / Harbor admin password
docker pull alpine:latest
docker tag alpine:latest registry.verticon.com/library/alpine:test
docker push registry.verticon.com/library/alpine:test
mc ls -r ceph-harbor/harbor-registry   # confirm layers stored in Ceph
```

---

### Argo Workflows bootstrap

After the `argo-workflows-storage` ArgoCD app syncs (CephObjectStoreUser becomes Ready), run once to create S3 credentials and the artifact bucket:

```bash
# Copy Rook-generated S3 credentials to argo-workflows namespace
SECRET_NAME=$(kubectl get cephobjectstoreuser argo-artifact-user -n rook-ceph \
  -o jsonpath='{.status.info.secretName}')
ACCESS_KEY=$(kubectl get secret "$SECRET_NAME" -n rook-ceph -o jsonpath='{.data.AccessKey}' | base64 -d)
SECRET_KEY=$(kubectl get secret "$SECRET_NAME" -n rook-ceph -o jsonpath='{.data.SecretKey}' | base64 -d)
kubectl create namespace argo-workflows --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic argo-workflows-s3-credentials \
  --namespace argo-workflows \
  --from-literal=AWS_ACCESS_KEY_ID="$ACCESS_KEY" \
  --from-literal=AWS_SECRET_ACCESS_KEY="$SECRET_KEY" \
  --dry-run=client -o yaml | kubectl apply -f -

# Create the artifact bucket via mc using s3.verticon.com (issue #65)
# MC_HOST_ceph is set in the devbox init_hook — credentials from the secret above
mc alias set ceph https://s3.verticon.com "$ACCESS_KEY" "$SECRET_KEY"
mc mb ceph/argo-artifacts
```

> **Note**: `radosgw-admin bucket create` does not exist — bucket creation must be done
> via an S3 client (`mc`, `aws`, etc.) against the RGW endpoint. The `argo-artifacts`
> bucket must be created before any workflows are submitted; without it every workflow
> will fail with `exit code 64: The specified bucket does not exist` (issue #58).

After deploying, expose it via kgateway (see README.md's "Adding a New DNS Name for a Service" — as of issue #108, no longer a Caddy proxy entry): add a `Certificate` + Gateway HTTPS listener + `HTTPRoute` for `workflows.verticon.com`, and a Cloudflare A record pointing at the shared kgateway IP `192.168.0.224`.

argo-server's Service is ClusterIP with `--auth-mode=client` (issue #152): there is no MetalLB IP, and the UI login needs the token from `ops argo token`.

#### Harbor robot account (for image push/pull in workflows)

1. Create robot account in Harbor: `https://registry.verticon.com → Administration → Robot Accounts → New Robot Account`
   - Name: `argo-workflows`
   - Permissions: push/pull on relevant projects
2. Add the secret to Google Secret Manager as `harbor-argo-robot`
3. Run:

```bash
teller run --config teller/.teller-argo-workflows.yml -- bash -c '
  kubectl create secret docker-registry harbor-credentials \
    --namespace argo-workflows \
    --docker-server=registry.verticon.com \
    --docker-username="robot\$argo-workflows" \
    --docker-password="$HARBOR_ARGO_ROBOT_SECRET" \
    --dry-run=client -o yaml | kubectl apply -f -
'
```

---

### Argo Events — events.verticon.com

The Argo Events WebhookEventSource is exposed at https://events.verticon.com/push, fronted by kgateway (issue #108) rather than a dedicated Caddy proxy entry — see README.md's "Adding a New DNS Name for a Service" for the `Certificate`/`Gateway` listener/`HTTPRoute` pattern (`kgateway-gitops/resources/httproutes/events-httproute.yaml`, `POST /push` only, backend: the controller-created ClusterIP Service `git-push-eventsource-svc` in `argo-events`, port 12000). There is no plain-HTTP LoadBalancer any more: the `192.168.0.221` MetalLB IP was removed in #141 Release 2.

**DNS**: Cloudflare A record: events.verticon.com → 192.168.0.224 (shared kgateway IP, DNS only, not proxied)

**Payload**: the `git-push` Sensor triggers the `image-build-push` ClusterWorkflowTemplate only when all six fields pass its allowlist (issue #141). Any other payload is dropped silently: the webhook still returns HTTP 200.

**Auth** (#141 Release 2): every HTTP POST needs `Authorization: Bearer <token>`; without a valid token the EventSource returns **401** and nothing reaches the Sensor. This holds for every HTTP path, in-cluster callers included (the check runs in the EventSource pod). It does not cover the EventBus: it is Kafka (topic `argo-events-default`), and the Strimzi external listener `192.168.0.213:9094` has no TLS, authn or authz, so anyone on the LAN or any pod can produce a forged event the Sensor acts on without a token (its allowlist still applies). That is tracked in [#147](https://github.com/jconlon/ops-microk8s/issues/147); the EventBus stays on Kafka. The token lives in GSM (`argo-events-git-push-webhook-token`; recommended generator `openssl rand -hex 32`: hex has no shell-special characters or internal CR/LF; the current version was made by hand, so its length is not 64) and in the K8s Secret `argo-events/git-push-webhook-token` (key `token`). Callers read it from `~/.config/verticon/argo-events-token` (mode 600); env `ARGO_EVENTS_TOKEN` overrides it for CI or one-offs. They pass the header to curl on stdin (`-H @-`) so it never appears in argv.

The Secret **must exist before** the EventSource `authSecret` change is pushed. `authSecret` is a non-optional Secret volume and the Deployment uses RollingUpdate (1 replica, maxUnavailable 0): if the Secret is missing, the new pod hangs in ContainerCreating and the old, unauthenticated pod keeps serving. Auth is then silently not enforced; nothing visibly breaks.

```bash
# Create / refresh the K8s Secret (run from the repo root). The token reaches
# kubectl on stdin only; --server-side avoids a last-applied-configuration copy.
teller run --config teller/.teller-argo-events.yml -- bash -c '
  printf %s "$GIT_PUSH_WEBHOOK_TOKEN" | kubectl create secret generic git-push-webhook-token \
    --namespace argo-events --from-file=token=/dev/stdin \
    --dry-run=client -o yaml | kubectl apply --server-side -f -
'

# Verify: prints only the byte count (non-zero, at least 16; 64 only for an
# `openssl rand -hex 32` value)
kubectl get secret git-push-webhook-token -n argo-events -o jsonpath='{.data.token}' | base64 -d | wc -c
```

**Rotate**: add a new version to the GSM secret and re-run the teller command above. The EventSource re-reads the token from its mounted volume on every request, and kubelet refreshes the volume within ~60-90 s, so no restart is needed; restarting the pod (`kubectl delete pod -n argo-events -l eventsource-name=git-push`) is optional, for an immediate switch. There is a single token and no overlap window: workstations get 401 until their token file is refreshed, so refresh it on every workstation that pushes.

**Test**: use the example under "Testing the hook manually" in `scripts/hooks/README.md`. A POST without the token gets 401. With the token, a minimal payload such as `{"repo":"test","commit":"abc"}` is dropped and creates no Workflow. A valid payload creates a real Workflow.

**Git hook**: The canonical post-push hook lives in the `project-templates` repo (`scripts/hooks/post-push`). Git has no native post-push hook, so it runs only from a `just push` recipe (`git push` then `bash scripts/hooks/post-push`), as in freshrss-streams. See `scripts/hooks/README.md` for the full hook and the payload the sensor's allowlist accepts.
