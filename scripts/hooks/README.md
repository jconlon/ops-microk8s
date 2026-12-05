# Git Hooks

## pre-commit — gitleaks secret scan (issue #163)

`scripts/hooks/pre-commit` is a thin sh wrapper that runs
`ops lint secrets --staged` (gitleaks on the staged changes, `--redact`) and
blocks the commit on any finding. It puts the repo's devbox profile on `PATH`,
so it also works outside an active devbox shell once `devbox install` has run.

- **Opt-in, per clone.** Nothing runs until you install it once with
  `just install-hooks`. That writes a small regular-file stub (copied, not a
  symlink) to `<git common dir>/hooks/pre-commit`, shared by all worktrees of
  the clone. At commit time the stub runs `scripts/hooks/pre-commit` from the
  checked-out tree. If that script is missing (a branch from before #163), the
  stub **blocks the commit** with a message instead of silently skipping the
  scan. A symlink was not used because git silently skips a symlinked hook
  whose target is gone (old checkout, removed worktree, moved clone). See
  `scripts/README.md` for the refusal and `--force` rules.
  The stub also blocks the commit if the script lacks the exact line
  `exec nu ./ops lint secrets --staged` (emptied, truncated, or the command
  only in a comment), so a broken script fails closed. An older stub is
  upgraded by re-running `just install-hooks` (no `--force` needed).
- **Config comes from the working tree.** `--staged` scans the staged
  changes, but reads `.gitleaks.toml` and `.gitleaksignore` from the working
  tree, not from the index: an unstaged edit to either file changes what the
  hook checks.
- **Runs the checked-out branch's script.** The stub executes whatever
  `scripts/hooks/pre-commit` the current branch has, so do not commit on a
  branch you do not trust (check it out read-only or review the script
  first).
- **Bypass:** `git commit --no-verify` skips it for one commit.
- **`gitleaks:allow`:** gitleaks skips every finding on a line that contains
  `gitleaks:allow` (for example in a trailing comment), for every rule and in
  every mode, `--history` included. The hook prints a warning with
  `file:line` when the staged changes add such a line, but does not block the
  commit. In review, grep diffs for `gitleaks:allow`.
- **Not run by:** rebase, cherry-pick, `git am`, and merges that complete
  without conflicts do not run pre-commit. Commits made that way are not
  scanned by the hook.
- **Backstop:** `just lint-secrets --history` scans every commit. A CI job
  (gitleaks on push/PR to `main`) is a possible follow-up that would enforce
  this for every clone.

## post-push — CI build trigger

The canonical CI hook lives in the **project-templates** repo:
`~/git/project-templates/scripts/hooks/post-push`
(https://github.com/jconlon/project-templates). `just create-project` in the
`freshrss` repo copies it into new dev repos. This repo no longer ships its own
hook template: the old `post-push.tmpl` sent only `repo`/`commit`, which the
sensor's allowlist now drops (issue #141).

**Git has no native post-push hook.** Git never runs `.git/hooks/post-push`, so
copying the script there does nothing on its own. The hook runs after a
successful push only when a `just push` wrapper calls it, as freshrss-streams
does (`~/git/freshrss-streams/justfile`):

```just
# Push to origin and fire CI webhook — use instead of git push to ensure CI triggers
push:
    git push
    bash scripts/hooks/post-push
```

`just` stops at the first failing line, so the hook runs only if `git push`
succeeded. A plain `git push` does not trigger CI. The only callers are
freshrss-streams and repos generated from the project-templates `template/java`
branch, both via `just push`. (freshrss-producer and freshrss-enricher-article
are deprecated — replaced by the Kafka Connect JDBC source connector and
freshrss-streams, jconlon/freshrss#35 — so they are not callers; their old
native **pre-push** hooks were removed and they must never trigger CI. That
makes the producer/enricher part of issue #143 moot.)

The hook POSTs a JSON payload to the Argo Events webhook at
`https://events.verticon.com/push` with an `Authorization: Bearer <token>`
header. The `git-push` Sensor checks the payload against its allowlist and
submits a Workflow from the `image-build-push` ClusterWorkflowTemplate in
`argo-workflows`.

### Authentication (issue #141)

The webhook requires a bearer token. An HTTP POST without a valid token gets
**HTTP 401** from the EventSource and never reaches the Sensor. This holds for
every HTTP path, in-cluster callers included, because the check runs in the
EventSource pod. It does **not** cover the EventBus: the EventBus is Kafka
(topic `argo-events-default`), and the Strimzi external listener
`192.168.0.213:9094` has no TLS, authn or authz. Anyone on the LAN, or any pod,
can therefore produce a forged event that the Sensor acts on without a token
(its allowlist still applies). This is tracked in
[#147](https://github.com/jconlon/ops-microk8s/issues/147); the EventBus stays
on Kafka.

Background, threat model, token lifecycle and per-repo impact:
[`docs/ci-webhook-auth.html`](../../docs/ci-webhook-auth.html).

- **Source of truth:** Google Secret Manager secret
  `argo-events-git-push-webhook-token` (recommended generator:
  `openssl rand -hex 32`, whose hex output has no shell-special characters and
  no internal CR/LF; the current version was made by hand, so do not expect a
  64-byte length). In the cluster it is
  the Secret `argo-events/git-push-webhook-token` (key `token`), created with
  `teller/.teller-argo-events.yml` (command in that file and in
  `scripts/README.md`).
- **Where a hook gets it:** primarily the file
  `${XDG_CONFIG_HOME:-$HOME/.config}/verticon/argo-events-token` (mode 600;
  the hook warns if group or other can read it). Env `ARGO_EVENTS_TOKEN` overrides the file
  for CI or one-offs. Prefer the file: an exported env var is inherited by every
  child process (git, curl, editors). Populating the file on each workstation
  belongs in the dotfiles repo. Do not run `teller` inside the hook (slow, needs
  gcloud auth on every push).
- **How it is sent:** the header goes to curl on **stdin** (`-H @-`), so the
  token never appears in argv (`ps`), shell history or hook output. The hook
  refuses any non-`https://` URL, so the token never goes out in cleartext.
- **Rotate:** add a new version in GSM and re-run the teller command. The
  EventSource re-reads the token from its mounted volume on every request, and
  kubelet refreshes the volume within ~60-90 s, so no restart is needed;
  restarting the pod (`kubectl delete pod -n argo-events -l eventsource-name=git-push`)
  is optional, for an immediate switch. There is a single token and no overlap
  window: hooks get 401 until their token file is refreshed, so refresh it on
  every workstation right after the rotation.

- **Token file permissions:** any mode whose last two octal digits (group,
  other) are 0 (`600`, `400`, `4600`, ...) is accepted silently; anything else
  gets a warning. A token that is empty after stripping CR/LF (an empty or
  newline-only file, or such an env value) is skipped with a message rather than
  sent as `Bearer `.

#### Full hook

This is the complete hook, not just the webhook tail. **Replace the whole
file**: today's project-templates hook sends no `commit` or `service`, so pasting
only the curl part into it still produces a payload the Sensor drops (with HTTP
200). The hook:

- builds all six payload fields and checks each one with the Sensor's own
  regexes (`argo-events-gitops/resources/sensors/git-push-sensor.yaml`), skipping
  with a message instead of sending a payload that would be dropped silently
  (SSH or non-`jconlon` origins, an unsubstituted template, build-only mode, a
  bad image or service);
- refuses non-`https://` URLs (`--proto '=https'` as well), gives up after 15 s;
- reads the token from the file (env `ARGO_EVENTS_TOKEN` overrides it), strips
  CR/LF from either source, skips a token that is empty after stripping, and
  sends it on curl's stdin;
- runs with `LC_ALL=C`, so its bash regex checks match ASCII only, like the
  Sensor's Go RE2 regexes, and tolerates an unset `HOME`;
- exits 0 on every path, so it never fails the push.

For another repo, change only `SPEC_PROJECT`, `DEV_SERVICE` and (if the
manifest is not a Deployment) `SPEC_MANIFEST`.

```bash
#!/usr/bin/env bash
# CI post-push hook — fires the Argo Events webhook after a successful push.
#
# Git has no native post-push hook: git never runs .git/hooks/post-push.
# Run this from a `just push` recipe right after `git push` succeeds, as
# freshrss-streams does:
#     push:
#         git push
#         bash scripts/hooks/post-push
#
# Triggers the image-build-push ClusterWorkflowTemplate via Argo Events.
# SPEC_PROJECT_NAME and DEV_SERVICE_NAME are substituted by `just create-project`
# with the spec repo name and service name respectively; both are required.
# The webhook needs a bearer token (ops-microk8s #141): see
# ops-microk8s/scripts/hooks/README.md. Every exit path is exit 0, so the hook
# never fails the push.

set -euo pipefail
# C locale: bash [[ =~ ]] ranges like [a-z] then match ASCII only, as the Sensor's
# Go RE2 regexes do (under a UTF-8 locale they also match letters such as é or ß).
export LC_ALL=C

WEBHOOK_URL="https://events.verticon.com/push"
REMOTE_URL=$(git remote get-url origin 2>/dev/null || echo "unknown")
COMMIT=$(git rev-parse HEAD 2>/dev/null || echo "unknown")

SPEC_PROJECT="SPEC_PROJECT_NAME"
DEV_SERVICE="DEV_SERVICE_NAME"

# The git-push Sensor allowlist needs a service and an image, so build-only mode
# (SPEC_PROJECT or DEV_SERVICE empty) would be dropped silently while the
# webhook still returns 200. Skip it with a clear message instead.
if [ -z "$SPEC_PROJECT" ] || [ -z "$DEV_SERVICE" ]; then
    echo ">>> CI webhook skipped: build-only mode (SPEC_PROJECT or DEV_SERVICE empty) is not accepted by the git-push allowlist"
    exit 0
fi

IMAGE="registry.verticon.com/${SPEC_PROJECT}/${DEV_SERVICE}:${COMMIT}"
SPEC_REPO_URL="https://github.com/jconlon/${SPEC_PROJECT}"
SPEC_MANIFEST="argo/manifests/${DEV_SERVICE}/deployment.yaml"
# generateName prefix for the Workflow, e.g. freshrss-producer-
SERVICE="${SPEC_PROJECT}-${DEV_SERVICE}-"

# Check every field with the git-push Sensor's own regexes
# (argo-events-gitops/resources/sensors/git-push-sensor.yaml): the Sensor drops
# a failing payload silently while the webhook still returns 200.
RE_REPO='^https://github\.com/jconlon/[A-Za-z0-9][A-Za-z0-9._-]*$'
RE_COMMIT='^[0-9a-f]{40}$'
RE_IMAGE='^registry\.verticon\.com/[a-z0-9]+([._-][a-z0-9]+)*(/[a-z0-9]+([._-][a-z0-9]+)*)*:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$'
RE_SERVICE='^[a-z0-9]([a-z0-9-]{0,40})$'
RE_MANIFEST='^(([A-Za-z0-9_][A-Za-z0-9._-]*/)*[A-Za-z0-9_][A-Za-z0-9._-]*\.ya?ml)?$'
if ! [[ $REMOTE_URL =~ $RE_REPO ]]; then
    echo ">>> CI webhook skipped: origin $REMOTE_URL is not https://github.com/jconlon/<repo>"
    exit 0
fi
if ! [[ $SPEC_REPO_URL =~ $RE_REPO ]]; then
    echo ">>> CI webhook skipped: spec repo $SPEC_REPO_URL is not https://github.com/jconlon/<repo>"
    exit 0
fi
if ! [[ $COMMIT =~ $RE_COMMIT ]]; then
    echo ">>> CI webhook skipped: commit $COMMIT is not a full 40-hex SHA"
    exit 0
fi
if ! [[ $IMAGE =~ $RE_IMAGE ]]; then
    echo ">>> CI webhook skipped: image $IMAGE does not match the allowlist (registry.verticon.com/<project>/<name>:<tag>, lowercase)"
    exit 0
fi
if ! [[ $SERVICE =~ $RE_SERVICE ]]; then
    echo ">>> CI webhook skipped: service $SERVICE is not a lowercase DNS label of at most 41 chars (template not substituted?)"
    exit 0
fi
if ! [[ $SPEC_MANIFEST =~ $RE_MANIFEST ]]; then
    echo ">>> CI webhook skipped: spec manifest $SPEC_MANIFEST is not a relative .yaml/.yml path"
    exit 0
fi

echo ">>> Firing CI webhook: $WEBHOOK_URL"
echo "    repo:          $REMOTE_URL"
echo "    commit:        $COMMIT"
echo "    service:       $SERVICE"
echo "    image:         $IMAGE"
echo "    spec-repo-url: $SPEC_REPO_URL"
echo "    spec-manifest: $SPEC_MANIFEST"

PAYLOAD=$(printf '{"repo":"%s","commit":"%s","service":"%s","image":"%s","spec-repo-url":"%s","spec-manifest":"%s"}' \
    "$REMOTE_URL" "$COMMIT" "$SERVICE" "$IMAGE" "$SPEC_REPO_URL" "$SPEC_MANIFEST")

# --- CI webhook (ops-microk8s #141): bearer token, https only. Never fails the push. ---

# Refuse anything but https: the token must never cross the network in cleartext.
case "$WEBHOOK_URL" in https://*) ;; *) echo "    refusing non-https webhook URL"; exit 0;; esac

# Token: the file (no group/other permission bits) is the primary source.
# ARGO_EVENTS_TOKEN overrides it for CI or one-offs (an exported env var is
# inherited by every child process, so prefer the file).
# ${HOME:-} so an unset HOME cannot abort the hook under set -u.
TOKEN_FILE="${XDG_CONFIG_HOME:-${HOME:-}/.config}/verticon/argo-events-token"
# A token that is empty after stripping CR/LF is skipped, never sent as "Bearer ".
# The checks read only its first byte and never print it.
if [ -n "${ARGO_EVENTS_TOKEN:-}" ]; then
    if [ -z "$(printf %s "$ARGO_EVENTS_TOKEN" | tr -d '\r\n' | head -c1)" ]; then
        echo "    env ARGO_EVENTS_TOKEN is empty after stripping CR/LF — CI build not triggered"
        exit 0
    fi
    TOKEN_SOURCE="env ARGO_EVENTS_TOKEN"
elif [ -r "$TOKEN_FILE" ]; then
    if [ -z "$(tr -d '\r\n' < "$TOKEN_FILE" | head -c1)" ]; then
        echo "    webhook token file $TOKEN_FILE is empty — CI build not triggered"
        exit 0
    fi
    TOKEN_SOURCE="$TOKEN_FILE"
    MODE=$(stat -c %a "$TOKEN_FILE" 2>/dev/null || stat -f %Lp "$TOKEN_FILE" 2>/dev/null || echo "?")
    # Accept any mode whose last two digits (group, other) are 0: 600, 400, 4600, ...
    case "$MODE" in
        *00) ;;
        *) echo "    warning: $TOKEN_FILE has mode $MODE (group/other can read it: chmod 600 it)" ;;
    esac
else
    echo "    no webhook token ($TOKEN_FILE, or env ARGO_EVENTS_TOKEN) — CI build not triggered"
    exit 0
fi

# printf is a shell builtin, so the token is never in any process's argv;
# curl reads the header from stdin (-H @-). CR/LF are stripped from both sources.
auth_header() {
    if [ -n "${ARGO_EVENTS_TOKEN:-}" ]; then
        printf 'Authorization: Bearer %s\n' "$(printf %s "$ARGO_EVENTS_TOKEN" | tr -d '\r\n')"
    else
        printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n' < "$TOKEN_FILE")"
    fi
}

STATUS=$(auth_header | curl -s -o /dev/null -w "%{http_code}" \
    --proto '=https' --connect-timeout 5 --max-time 15 \
    -X POST "$WEBHOOK_URL" \
    -H @- \
    -H "Content-Type: application/json" \
    -d "$PAYLOAD" 2>/dev/null) || STATUS="000"

case "$STATUS" in
    200) echo "    webhook accepted (200) — CI build triggered if the payload passes the allowlist" ;;
    401) echo "    webhook rejected (401) — token missing or wrong; check $TOKEN_SOURCE" ;;
    *)   echo "    webhook returned HTTP $STATUS — check https://workflows.verticon.com" ;;
esac
exit 0
```

### Payload

All six fields are required. A payload that is missing a field, or whose field
fails the allowlist, is **silently dropped**: the webhook still returns HTTP 200,
but no Workflow is created. The allowlist lives in
`argo-events-gitops/resources/sensors/git-push-sensor.yaml`.

| Field | Allowed values |
|---|---|
| `repo` | `https://github.com/jconlon/<repo>` (`.git` suffix OK; SSH remotes are dropped) |
| `commit` | full 40-char lowercase hex SHA, reachable from a branch of `repo` (the build fails for PR-only, fork or unpushed commits) |
| `image` | `registry.verticon.com/<project>/<name>:<tag>` |
| `service` | `[a-z0-9][a-z0-9-]{0,40}`; becomes the Workflow's `generateName` |
| `spec-repo-url` | `https://github.com/jconlon/<repo>`, or `""` for build-only |
| `spec-manifest` | relative path to a `.yaml`/`.yml` file (no `..`), or `""` |

### Testing the hook manually

> **Warning:** this is not a dry run. A payload that passes the allowlist
> creates a **real Workflow** in `argo-workflows`. If `repo` exists and `commit`
> is on one of its branches, that Workflow builds the image and pushes it to
> Harbor (and opens a PR when `spec-repo-url` is set). Use a repo that does not
> exist, as below, to exercise only the trigger. Then delete the Workflow:
> `argo delete -n argo-workflows <name>`.

```bash
# Token from the file, sent on stdin (never in argv).
{ printf 'Authorization: Bearer '; tr -d '\r\n' < "${XDG_CONFIG_HOME:-$HOME/.config}/verticon/argo-events-token"; printf '\n'; } \
  | curl -sS -o /dev/null -w '%{http_code}\n' -X POST https://events.verticon.com/push \
      -H @- -H 'Content-Type: application/json' \
      -d '{"repo":"https://github.com/jconlon/does-not-exist-myapp","commit":"0123456789abcdef0123456789abcdef01234567","service":"myapp-","image":"registry.verticon.com/library/myapp:0123456","spec-repo-url":"","spec-manifest":""}'
# Expected: 200 (also returned for dropped payloads — check for the Workflow).
# Without the header: 401, and nothing is created.
# The Workflow then fails in git-clone (repository not found), so nothing is built.
```

Then check for the triggered workflow:
```bash
argo list -n argo-workflows | grep myapp-
```

### Monitoring

- Argo Workflows UI: https://workflows.verticon.com
- Argo Events logs: `kubectl logs -n argo-events -l eventsource-name=git-push`
- Sensor logs: `kubectl logs -n argo-events -l sensor-name=git-push`
