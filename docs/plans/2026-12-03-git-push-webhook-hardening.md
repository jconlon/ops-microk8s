# 2026-12-03 — git-push webhook auth + image-build-push hardening (issue #141)

Issue: https://github.com/jconlon/ops-microk8s/issues/141 (found during the #138 audit)

## Scope (from issue)

1. Authenticate the git-push EventSource webhook (authSecret bearer token, secret from Google Secret Manager via teller).
2. Sensor data filters: allowlist repo / spec-repo-url / image / service.
3. image-build-push: no `{{inputs.parameters.*}}` inside sh -c / bash -c; pass via env, quote.
4. Avoid writing the PAT into global git config.
5. Narrow sensor RBAC (or document keeping it).
6. Pin images in image-build-push.
7. Possibly remove plain-HTTP MetalLB exposure 192.168.0.221.
8. Update tests (tests/argo-events, tests/argo-workflows) and callers (scripts/hooks/) for the authenticated flow.

## Acceptance criteria

See the issue checklist.

## Status

- [x] researcher: map callers, Argo Events/Workflows versions and feature support, design recommendation
- [x] user decisions (2026-12-03):
  - **Rollout: two releases.** Release 1 = sensor filters + RBAC + template hardening + image pins + tests + retire
    post-push.tmpl (no caller-visible auth change). Release 2 = webhook authSecret + teller config + remove .221 LB + kgateway
    401 test, only after U1–U4 are done.
  - D1 accepted (env `ARGO_EVENTS_TOKEN`, else `~/.config/verticon/argo-events-token`, curl `-H @-`).
  - D2 accepted (remove 192.168.0.221 — in Release 2).
  - **D3: any verticon project** — image allowlist `^registry\.verticon\.com/<project>/...` (not restricted to freshrss|library).
  - D4, D5, D6, D7, D8 accepted as recommended (D6, D8 → separate issues).
- [ ] separate issues for D6 (kaniko archived upstream) and D8 (freshrss pre-push → post-push)
- [ ] user: create webhook token in Google Secret Manager (secret value never handled by agents)
- [x] coder: implement **Release 1** (2026-12-03; uncommitted): sensor `filters.data` (D3 image regex), RBAC narrowed to
  Role + read-only ClusterRole (D4), image-build-push hardened (params via env, fail-closed validation, `--`, env-only
  credential helper, `GIT_TERMINAL_PROMPT=0`), images pinned by `tag@digest` (alpine/git v2.54.1, kaniko v1.24.0,
  ci-tools current `latest` digest per D7), `post-push.tmpl` retired (D5), tests updated (allowlist-passing positive
  payloads, new `argo-events-allowlist-rejects`, new `argo-workflows-image-build-push-hardened`).
  - Filters + new template validated live with temporary `*-r1test` resources (since deleted).
  - **Finding:** the API server runs `--authorization-mode=AlwaysAllow` (MicroK8s `rbac` addon not enabled), so RBAC is
    not enforced at all; the D4 narrowing is correct but has no effect until RBAC is enabled → needs a separate issue.
  - **Finding:** `project-templates/scripts/hooks/post-push` sends no `commit`/`service`, so new repos bootstrapped from
    it are dropped by the filters (fix in project-templates).
  - Post-push checks: `just test-suite argo-events` (allowlist step), `just test-suite argo-workflows` (hardened step),
    `just test-build-e2e`, one real push from a freshrss dev repo.
- [x] reviewer + auditor (Release 1 pass)
- [x] coder: Release 1 follow-up hardening (2026-12-03; uncommitted), from the reviewer/auditor reports:
  - Branch-only builds (F1): a 40-hex `revision` must be reachable from a branch of `repo-url`. The check uses a
    commits-only partial fetch (`--filter=tree:0`) of `refs/heads/*` into a scratch repo plus `for-each-ref --contains`,
    with `GIT_NO_LAZY_FETCH=1` (without it, git lazily fetches the PR-only commit and the check passes). A non-SHA
    revision is fetched only as `refs/heads/<name>`, so tags and PR refs are refused.
  - SA token kept out of user containers: `automountServiceAccountToken: false` + `executor.serviceAccountName:
    argo-workflow`. This needs the new Secret `argo-workflow.service-account-token`
    (`argo-workflow-executor-token.yaml`); without it, pods hang in FailedMount.
  - `commit` must be a full 40-hex SHA (sensor). The template accepts a full SHA or a branch name.
  - Validation failures print only the parameter name and length.
  - Tests: negative step loops on elapsed time (45s window, 90s timeout) and adds newline-in-repo, `..`-in-spec-manifest
    and short-commit payloads. The hardened step also asserts the token settings and the token Secret.
  - The hooks README example is marked as creating a real Workflow.
  - Validated live with temporary `t141tmp-*` resources (since deleted).
  - **Caveat:** the freshrss pre-push hooks (D8) race the push, so a build can now fail closed with "not reachable from
    any branch". Before, it failed on the fetch.
  - Post-push checks: the Secret is populated, then `just test-suite argo-events` and `just test-suite argo-workflows`
    pass in full, then `just test-build-e2e`.
- [x] coder: Release 1 final polish (2026-12-03; uncommitted):
  - `activeDeadlineSeconds: 3600` on image-build-push. Builds so far take under a minute (longest
    build-and-push pod log span in Loki's 30-day window was ~40s); this bounds FailedMount or a hung clone.
  - Executor token Secret comment: rotation (delete → ArgoCD selfHeal recreates → token controller fills it), invalidated
    when the SA is recreated, no `secrets:` on the SA, #144 to scope the SA.
  - Promisor belt-and-braces (auditor N6): the scratch repo drops `remote.origin.promisor`, `partialclonefilter` and
    `extensions.partialclone` after the fetch; `GIT_NO_LAZY_FETCH=1` is kept. Auto-gc/maintenance is off in the scratch
    repo (a detached maintenance run raced `rm -rf /tmp/reach`, seen once live); cleanup is non-fatal.
  - for-each-ref outcomes are told apart (reviewer N4): a missing commit (`no such commit`/`malformed object name`,
    i.e. PR-only, fork or nonexistent SHA) or an empty result → "not reachable from any branch"; any other error →
    "branch reachability check errored (exit N): <stderr>" (filtered with `tr -cd`, capped at 200 chars). All fail closed.
  - Hardened test: fails if any template sets `automountServiceAccountToken: true`; the token Secret check counts bytes
    (`| wc -c`) instead of holding the token in a variable.
  - Validated live on alpine/git v2.54.1 with temporary `t141n6-*` CWT copies (since deleted): a SHA on main passes; two
    PR-only SHAs and two nonexistent SHAs fail closed, also in a copy without `GIT_NO_LAZY_FETCH` (config alone holds).
- [x] user: U1 done — GSM secret `projects/1000827005146/secrets/argo-events-git-push-webhook-token` created.
- [x] coder: implement Release 2 (2026-12-03; uncommitted): `teller/.teller-argo-events.yml` (GSM →
  `argo-events/git-push-webhook-token`, key `token`); EventSource `authSecret` + rewritten header comment;
  `git-push-lb-service.yaml` deleted (frees `192.168.0.221`; `argo-events-resources` has `prune: true`, so ArgoCD deletes the
  live LB); HTTPRoute `events` → `git-push-eventsource-svc:12000` (same namespace, no ReferenceGrant), match tightened to
  `Exact /push` + `POST`; tests: argo-events posts via `https://events.verticon.com/push` (`--resolve` .224) with the token
  piped from the Secret into `curl -H @-`, LB step replaced by "no LB / ClusterIP svc" + "authSecret set, token present"
  steps, new `argo-events-auth-rejects` (no token → 401, wrong token → 401, no Workflow in 30s); kgateway events step expects
  401. Docs: CLAUDE.md, README.md, scripts/README.md, scripts/hooks/README.md (auth section + D1 hook snippet),
  docs/index.html, docs/cluster.html, docs/networking.html, argo-events-values.yaml.
  - Validated: `kubectl apply --dry-run=server` (EventSource, HTTPRoute), `chainsaw lint` (both tests), teller YAML parse,
    `just --list`; curl `-H @-` header mechanics and the hook snippet tested against a localhost stub with a fake token.
  - **Not** validated live: authSecret behaviour (Secret `git-push-webhook-token` did not exist yet, U2 pending).
  - Post-push only: `just test-suite argo-events`, `just test-suite kgateway`, `just test-suite argo-workflows`,
    `just test-build-e2e`, one real push (U6).
- [ ] user: U2 (teller → K8s Secret), U3 (external hooks), U4 (workstation token file) — all **before** the push
- [x] reviewer + auditor (Release 2): no blocking code findings; B1/B2/S2 (fail-open wording), rotation wording,
  stdin secret creation, S1 (unauthenticated Kafka EventBus, pre-existing) and S4 (https guard) fed into the pass below.
- [x] coder: Release 2 follow-up pass (2026-12-03; uncommitted): corrected the missing-Secret failure mode to "new pod
  hangs in ContainerCreating, old unauthenticated pod keeps serving" (EventSource comment, teller file, docs); rotation
  is restart-optional (token re-read per request, kubelet refresh ~60-90 s, single token so 401 until token files are
  refreshed); teller command now pipes the token on stdin with `--from-file=token=/dev/stdin` + `apply --server-side`,
  plus a `wc -c` verify command; HTTP-only scoping of the "only entry point / creates nothing" claims plus the Kafka
  EventBus caveat (now #147); hook snippet: https-only guard, `--proto =https
  --connect-timeout 5 --max-time 15`, file-primary token with env override, mode-600 warning, 401 message names the
  token source. Stub-tested with a fake token (200 / no token / empty / wrong file / wrong env / http refused / 000).
  - [x] orchestrator: opened #147 (Kafka EventBus authn/authz; the user decided the EventBus stays on Kafka, no NATS).
- [x] coder: Release 2 final pass (2026-12-03; uncommitted): "tracked in a follow-up issue" replaced with #147 in the
  EventSource comment, HTTPRoute comment, CLAUDE.md, scripts/README.md, scripts/hooks/README.md and docs/cluster.html;
  CLAUDE.md says "only external HTTP entry point" (A5); scripts/hooks/README.md and scripts/README.md now say git has
  no native post-push hook, so the hook runs from a `just push` wrapper (A2; pre-push → post-push is #143);
  scripts/hooks/README.md carries the full replacement hook: every payload field checked with the Sensor's own regexes
  (repo, spec-repo-url, commit, image, service, manifest), empty token file skipped, CR/LF stripped from the env token
  too (A4), mode check accepts any mode with no group/other bits, manual test honours `XDG_CONFIG_HOME`. Hooks for the
  4 external repos in `.dot-agent-deck/i141-hook-snippets.md` (not applied). Stub-tested with a fake token: 200 valid
  file/env token; 401 wrong file/env token; skipped with no token, empty file, http://, SSH/foreign/nested origin,
  bad image, build-only; 000 nothing listening; `bash -n` passes for all.
  - [ ] user: copy the 4 hooks into their repos; project-templates also needs a `just push` recipe in the generated
    justfile, or new repos never fire the hook.
- [x] reviewer + auditor (Release 2 final pass): nothing blocking; non-blocking polish applied below.
- [x] coder: Release 2 polish (2026-12-04; uncommitted): every hook (README Full hook + the 4 snippets) now
  `export LC_ALL=C` (under en_US.UTF-8 bash `[a-z]` matched `é`, Go RE2 does not → pre-check could pass values the
  Sensor drops); `${XDG_CONFIG_HOME:-${HOME:-}/.config}` so an unset HOME can't abort under `set -u`; mode check is
  `*00)` (last two digits; 600/400/4600 silent, 644 warns); a token empty after stripping CR/LF (file or env) is skipped,
  never sent as `Bearer `; "only external HTTP entry point" in the HTTPRoute comment, docs/cluster.html and the
  argo-events chainsaw comment. Snippet notes: new repos clone from `template/*` branches, so the hook + `push` recipe
  must land on every `template/*` branch plus main; stale `cp … .git/hooks/post-push` steps listed (freshrss
  create-project, project-templates template branches, freshrss-streams, freshrss-producer); pre-push headers say
  "native pre-push today, move to scripts/hooks/post-push + `just push` after #143"; SPEC_MANIFEST paths for producer
  and enricher-article don't exist in freshrss yet (track under #143). README Full hook byte-identical to the
  project-templates snippet (`cmp`). Stub-tested with a fake token, exit 0 checked directly on every path.
  - [ ] user (under #143): fix the missing producer/enricher-article manifests in freshrss and the stale post-push
    install steps.
- [x] **Decision (2026-12-04): freshrss-producer and freshrss-enricher-article are deprecated, not webhook callers.**
  Both were deprecated on 2026-06-08 (GitHub README commits): producer replaced by the Kafka Connect JDBC source
  connector, enricher-article replaced by freshrss-streams (freshrss pipeline redesign, jconlon/freshrss#35). Neither is
  deployed, which is why their manifests are missing from jconlon/freshrss (`argo/manifests/` has only `streams/` and
  `kafka-connectors/`). The user dropped the #141 hook commits in both repos and removed their installed
  `.git/hooks/pre-push`; they do not get the authenticated hook and must never trigger CI (a leftover old hook would
  just get 401 once Release 2 is live). Rows b, c and their part of e above, U3's producer/enricher bullets, D8, and the
  producer/enricher part of #143 are moot. Callers going forward: freshrss-streams (`master` `192388f`) and repos
  generated from project-templates `template/java` (`main` `3e2ab4c`, `template/java` `365b33d` + `f9f3556`,
  `template/spec` `809c5a3`), both via `just push`; those commits are committed and about to be pushed by the user.
- [ ] documenter
- [ ] release Phase 1 (commit)
- [ ] user gate → push → verify

## Research findings

Researcher pass, 2026-12-03. Read-only: no files changed except this one and no cluster mutations. The webhook was not POSTed to. Secret values were not read; only secret names and keys were listed.

### 0. Deployed versions

| Component | Version | Evidence |
|---|---|---|
| Argo Events | **v1.9.10** (chart `argo-events` 2.4.21) | `argoCD-apps/argo-events/argo-events-app.yaml:13`; `kubectl get deploy -n argo-events` → `quay.io/argoproj/argo-events:v1.9.10` (controller, `git-push-eventsource-*`, `git-push-sensor-*`) |
| Argo Workflows | **v3.6.0** (chart `argo-workflows` 0.45.0) | `argoCD-apps/argo-workflows/argo-workflows-app.yaml:13`; `argocli:v3.6.0`, `workflow-controller:v3.6.0` |

Both versions support every feature this design needs (webhook `authSecret`, sensor `filters.data` and `dataLogicalOperator`).

### 1. Webhook callers

All real callers use **`https://events.verticon.com/push`** (the hostname), never the MetalLB IP. **None of them send any auth today.**

| # | Caller | Where it lives | URL | Payload | Change needed for auth |
|---|---|---|---|---|---|
| a | `freshrss-streams` **post-push** hook | `~/git/freshrss-streams/scripts/hooks/post-push` (tracked) → installed at `.git/hooks/post-push`; `justfile:73` also runs `bash scripts/hooks/post-push` after `git push` | `https://events.verticon.com/push` (hard-coded `WEBHOOK_URL`) | all 6 fields; `service="streams"` (no trailing dash) | add `Authorization: Bearer` header from a local token source |
| b | `freshrss-producer` **pre-push** hook (pre-, not post-push) | `~/git/freshrss-producer/scripts/hooks/pre-push` → `.git/hooks/pre-push` | same | all 6; `service="freshrss-producer-"` | same |
| c | `freshrss-enricher-article` **pre-push** hook | `~/git/freshrss-enricher-article/scripts/hooks/pre-push` → `.git/hooks/pre-push` | same | all 6; `service="freshrss-enricher-article-"` | same |
| d | **Template** that new dev repos are bootstrapped from | `~/git/project-templates/scripts/hooks/post-push:12` (`WEBHOOK_URL="https://events.verticon.com/push"`, placeholders `SPEC_PROJECT_NAME`/`DEV_SERVICE_NAME`), copied and installed by `~/git/freshrss/justfile:147-154` | same | all 6 | update the template so future repos get the auth header |
| e | Manual `curl` examples in project CLAUDE.md files | `~/git/freshrss-producer/.claude/CLAUDE.md:66`, `~/git/freshrss-enricher-article/.claude/CLAUDE.md:74`, `~/git/project-templates/.claude/CLAUDE.md:57` | hostname | partial (no `commit`/`service`) | docs: add the header |
| f | This repo's generic hook | `scripts/hooks/post-push.tmpl:17-27` (`ARGO_EVENTS_URL`, default hostname) | hostname | **only `repo` and `commit`** | add the header. With the filters below, this payload is **dropped** (no `image`, `service`, `spec-*`), so it is already effectively dead. Either add the fields or retire the template in favour of (d) |
| g | `scripts/hooks/README.md:33-37`, `scripts/README.md:628` | docs | hostname | partial | docs: add the header |
| h | Chainsaw `tests/argo-events/chainsaw-test.yaml:157-221` | this repo | **`http://192.168.0.221:12000/push`** (IP) | 6 fields, with `image:"test:latest"` and repo `https://git.example.invalid/...` | see §9 |
| i | Chainsaw `tests/kgateway/chainsaw-test.yaml:315-328` | this repo | `https://events.verticon.com/push` via `--resolve ...:443:192.168.0.224` | `{"repo":"test","commit":"abc123"}` | see §9 (becomes a 401 assertion) |

Other evidence:
- `~/git/freshrss/.claude/CLAUDE.md:85` documents the `192.168.0.221:12000` IP. It is documentation only; nothing calls it.
- No GitHub-side webhook config was found. All callers are local git hooks.
- `~/dotfiles` has no reference to the webhook.
- All dev repos use HTTPS remotes (`https://github.com/jconlon/<repo>.git`), so a `^https://github\.com/jconlon/` allowlist fits them. An SSH remote (`git@github.com:`) would be filtered out, and that is intended.
- Doc drift: `CLAUDE.md:98`, `scripts/hooks/README.md:7`, `scripts/hooks/post-push.tmpl:13` and `tests/argo-events/chainsaw-test.yaml:145,205` still say "`git-push-build` WorkflowTemplate". The sensor actually triggers the `image-build-push` ClusterWorkflowTemplate (`git-push-sensor.yaml:31-33`).

### 2. image-build-push callers (direct, bypassing the sensor)

| Caller | Params passed |
|---|---|
| `scripts/ci.nu:125-134` (`just test-build-e2e` / `ops ci build-e2e`) | `repo-url=https://github.com/jconlon/ops-microk8s`, `image=registry.verticon.com/library/kaniko-e2e-test:e2e-<epoch>`, `context=tests/e2e-build`, `spec-repo-url=https://github.com/jconlon/ops-microk8s`, `spec-manifest=tests/e2e-build/test-manifest.yaml` (revision defaults to `main`) |
| `CLAUDE.md:94` / `README.md:384` (ci-tools rebuild) | `repo-url=https://github.com/jconlon/ops-microk8s`, `image=registry.verticon.com/library/ci-tools:latest`, `context=images/ci-tools` |
| `CLAUDE.md:95` / `README.md:362` (generic) | `repo-url=<repo>`, `image=registry.verticon.com/<project>/<name>:<tag>`, `context=<subdir>` |
| Sensor `git-push` | repo-url, revision (= commit SHA), image, spec-repo-url, spec-manifest |

- No other WorkflowTemplate, CronWorkflow or `templateRef` references `image-build-push`.
- `tests/argo-workflows/chainsaw-test.yaml:59-67` only asserts that the CWT exists.

**Impact:** passing params as env vars changes nothing for any caller. The allowlists proposed below accept every value listed above:
- `revision` = `main` or a 40-hex SHA
- `context` = `tests/e2e-build` or `images/ci-tools`
- `dockerfile` = `Dockerfile`
- tags `latest` and `e2e-<epoch>`

Direct `argo submit` bypasses the sensor filters, so the **template must validate too** (defence in depth). Anyone with Argo Workflows UI/CLI create rights can submit params directly.

### 3. Upstream feature check (context7, docs for v1.9.11, the closest indexed release to v1.9.10)

**(a) Webhook `authSecret` (bearer).** Supported on the generic `webhook` EventSource (`docs/eventsources/webhook-authentication.md`). `WebhookContext.authSecret` is a `SecretKeySelector` holding a bearer token. Clients send `Authorization: Bearer <token>`. The Secret must be in the EventSource's namespace (`argo-events`). Exact YAML:

```yaml
webhook:
  git-push:
    port: "12000"
    endpoint: /push
    method: POST
    authSecret:
      name: git-push-webhook-token
      key: token
```

Unauthenticated requests are rejected at the EventSource, before anything reaches the EventBus. Assume rotation needs an EventSource pod restart until verified.

**(b) Sensor data filters.**
- `dependencies[].filters.data[]` takes `{path, type: string, value: [...]}`. For `type: string`, every `value` entry is **evaluated as a regex**. Several entries in one filter's `value` list are OR'd.
- Multiple `data` filters combine with `filters.dataLogicalOperator`: default `and`, lowercase only. Different filter kinds (data, expr, time…) combine with `filtersLogicalOperator`, also default `and`.
- **Any error counts as false**, e.g. a path missing from the body. So a payload missing a filtered field is dropped.
- Non-matching events do not satisfy the dependency. The trigger does not fire and the event is discarded. The webhook caller still gets **HTTP 200**, because the EventSource already accepted the event. Tests must therefore check that no Workflow appears, not the HTTP status.
- Go RE2 `MatchString` is **unanchored**, so every regex must use `^…$`. RE2 has no lookahead.

**(c) HMAC for generic webhooks.** **None.** HMAC/signature validation exists only on the typed sources, e.g. `github.webhookSecret`, `bitbucketserver.webhookSecret`. The generic `webhook` type offers only `authSecret` (bearer). Switching to the `github` EventSource type would mean GitHub-originated webhooks with GitHub's payload shape, which does not fit the local-hook design. So: bearer token over TLS.

### 4. Secret pattern (teller)

- Configs look like `teller/.teller-argo-workflows.yml` and `teller/.teller-cert-manager.yml`:
  - a `providers.google_secretmanager.env.<VAR>.path` pointing at `projects/1000827005146/secrets/<name>/versions/latest`
  - a commented usage block that runs `teller run --config teller/.teller-X.yml -- bash -c 'kubectl create secret generic ... --from-literal=key="$VAR" --dry-run=client -o yaml | kubectl apply -f -'`
- The `project:` field varies (`ops-microk8s` vs `dot`).
- GSM secret names are kebab-case, `<service>-<purpose>` (`harbor-argo-robot`, `cert-manager-dns01-verticon`, `github-pat`).
- No just recipe or script applies teller configs. It is manual, documented in `scripts/README.md:375-400`. That table is incomplete, so add the new config to it.
- Secrets that exist now:
  - `argo-events` has **no secrets**.
  - `argo-workflows` has `github-pat` (key `token`), `harbor-credentials`, `argo-workflows-s3-credentials`.

Proposed `teller/.teller-argo-events.yml`. It holds paths only; the user creates the GSM secret:

```yaml
# Teller config for Argo Events — bearer token for the git-push webhook (issue #141)
# Prerequisite: create GSM secret `argo-events-git-push-webhook-token` (random, e.g. 32+ bytes base64/hex)
project: ops-microk8s

providers:
  google_secretmanager:
    env:
      GIT_PUSH_WEBHOOK_TOKEN:
        path: projects/1000827005146/secrets/argo-events-git-push-webhook-token/versions/latest

# Create the K8s secret the git-push EventSource's authSecret references:
#
# teller run --config teller/.teller-argo-events.yml -- bash -c '
#   printf %s "$GIT_PUSH_WEBHOOK_TOKEN" | kubectl create secret generic git-push-webhook-token \
#     --namespace argo-events --from-file=token=/dev/stdin \
#     --dry-run=client -o yaml | kubectl apply --server-side -f -
# '
# After rotation: the token is re-read per request and kubelet refreshes the volume within ~60-90 s;
# restart the EventSource pod (kubectl delete pod -n argo-events -l eventsource-name=git-push) only for
# an immediate switch.
```

- K8s Secret: **`git-push-webhook-token`** in `argo-events`, key **`token`**.
- EventSource: `authSecret: {name: git-push-webhook-token, key: token}`.
- **Ordering:** the Secret MUST exist before the EventSource change is pushed. authSecret is a non-optional Secret
  volume and the Deployment uses RollingUpdate (1 replica, maxUnavailable 0): if the Secret is missing, the new pod
  hangs in ContainerCreating and the old, unauthenticated pod keeps serving, so auth is silently not enforced.

### 5. Plain-HTTP MetalLB IP 192.168.0.221

- **Only user: the chainsaw test** `tests/argo-events/chainsaw-test.yaml`:
  - `:133-141` asserts the LB IP
  - `:164,213-216` POSTs to it
- Docs mention it: `git-push-eventsource.yaml:3`, `git-push-lb-service.yaml`, `argo-events-gitops/helm/argo-events-values.yaml:4`, `~/git/freshrss/.claude/CLAUDE.md:85`.
- All hooks use the hostname.
- The kgateway HTTPRoute backend is currently the LB Service `git-push-eventsource-lb` (`events-httproute.yaml:20-21`). The controller-created ClusterIP Service **`git-push-eventsource-svc`** (port 12000, selector `eventsource-name=git-push`, owned by the EventSource) also exists. Re-point the route to it, then delete `git-push-eventsource-lb`, which frees `192.168.0.221`.
- DNS: `events.verticon.com` resolves to `192.168.0.224` from mullet (`getent hosts`). Chainsaw runs as a **local binary on mullet** (`justfile:12,16`, devbox `chainsaw`), so its `script` steps use the host resolver and host network, not cluster pods. A GET to `https://events.verticon.com/push` returns 400, so the route works. Hook callers already use the hostname.
- **Conclusion:** everything can move to `https://events.verticon.com/push`. Removing the IP is safe.

### 6. Sensor RBAC

- The v1.9 ArgoWorkflow trigger shells out to the **`argo` CLI** inside the sensor pod. Sensor logs print `argo submit` output: `Name:/Namespace:/ServiceAccount: unset/Parameters:`.
- `argo submit` in kube mode runs the workflow server logic in-process. It creates the Workflow and validates it, resolving `workflowTemplateRef` with `clusterScope: true` and therefore reading the ClusterWorkflowTemplate.
- Needed:
  - **Role** `argo-events-workflow-submit` in `argo-workflows`: `workflows` → `create, get, list, watch`. The trigger uses `operation: submit` only, so `update`/`patch`/`delete` are not needed. Add `workflowtemplates` → `get, list, watch` (validation may list namespaced templates).
  - **ClusterRole** for `clusterworkflowtemplates` → `get, list, watch` only. It is a cluster-scoped resource, so it needs a ClusterRole + ClusterRoleBinding. A RoleBinding cannot grant it.
- The upstream `sensor-rbac.yaml` example uses `*` for generality. Nothing in our sensor's `template.serviceAccountName: argo-events-sensor-sa` setup needs more.
- **Risk:** unverified whether `argo submit` touches other resources, e.g. `workflowtaskresults` or the controller configmap for instanceID. Mitigation:
  - after sync, run `just test-suite argo-events`, which proves a Workflow is created
  - check sensor logs for `forbidden`
  - roll back by restoring the ClusterRole
- `kubectl auth can-i --as=system:serviceaccount:argo-events:argo-events-sensor-sa` can verify it if impersonation is allowed for the admin kubeconfig.
- The Workflow itself runs as `argo-workflow`, which the CWT sets at `:7`. The sensor resource template fixes everything except the 6 mapped fields.

### 7. Image pinning

Digests were taken read-only from the registry APIs on 2026-12-03. No pods from the template were running, so there were no `imageID`s to read. No `crane`/`skopeo` on PATH; `curl` against registry v2 APIs was used.

| Image | Today | Recommend | Digest (index) |
|---|---|---|---|
| `alpine/git` | `:latest` (= v2.54.1) | `alpine/git:v2.54.1@sha256:27279f417b0d0f6267fe22468fb12ecc2dd84783e6b44a6642d1c31f61e174b7` | from Docker Hub |
| `gcr.io/kaniko-project/executor` | `:latest` (= **v1.24.0**) | `gcr.io/kaniko-project/executor:v1.24.0@sha256:4e7a52dd1f14872430652bb3b027405b8dfd17c4538751c620ac005741ef9698` | `:latest` and `v1.24.0` have the same digest, so pinning changes no behaviour |
| `registry.verticon.com/library/ci-tools` | `:latest` | rebuild with an immutable tag, e.g. `:2026-12-03` or `:gh2.69.0-<gitsha>`, then pin `tag@digest` | current `latest` = `sha256:2b7a695f04d136f3fe0c5b1627368237a34ba5868d38b77efdf433b1f225e2dc` (pushed 2026-05-03) |

Notes:
- **Kaniko:** Google archived `GoogleContainerTools/kaniko` in 2025. The last gcr tag is `v1.24.0` (`v1.25.0` does not exist on gcr), so it will get no more security fixes. Chainguard maintains a fork (`chainguard-dev/kaniko`). Moving to it, or to BuildKit rootless/buildah, is a **separate decision**. Pin `v1.24.0@digest` now. Not verified here: the fork's image location and tags.
- **ci-tools** is built in-house from `images/ci-tools/Dockerfile` (`FROM alpine:3.21`, with gh v2.69.0 and yq v4.45.1 downloaded **without checksum verification**). Recommended:
  - pin the base `alpine:3.21@sha256:…`
  - add `sha256sum -c` for the gh and yq tarballs
  - build with an immutable tag via the existing `argo submit … -p image=registry.verticon.com/library/ci-tools:<tag>`
  - pin `tag@digest` in the CWT
  - optionally enable Harbor tag immutability for `library/ci-tools`
- Pinning by digest means Renovate-style bumps become manual. That is acceptable at this scale.
- `tests/e2e-build/Dockerfile` (`FROM alpine:latest`) is build input, not a credential-holding runtime, so it is low priority.

### 8. Token handling in git-clone / create-pr

Today:
- `git-clone` (`image-build-push.yaml:79`) writes `https://x-access-token:${GITHUB_TOKEN}@github.com/` into **`~/.gitconfig`** via `url.insteadOf`. The token ends up on disk and in any `git config -l` output.
- `create-pr` runs `gh auth setup-git`, which writes only the helper `!gh auth git-credential` to global config. The token stays in env, so this is already fine.

Recommended for `git-clone`:
- Configure a credential helper **through env vars only**: `GIT_CONFIG_COUNT`/`GIT_CONFIG_KEY_n`/`GIT_CONFIG_VALUE_n`, supported since git 2.31; alpine/git is 2.54.
- The helper body contains the literal `$GITHUB_TOKEN`, which the helper's own `sh` expands at call time. The token value is therefore never in argv, never in a config file, and never in the script text.

```yaml
env:
  - name: GITHUB_TOKEN
    valueFrom: {secretKeyRef: {name: github-pat, key: token}}
  - {name: GIT_CONFIG_COUNT, value: "1"}
  - {name: GIT_CONFIG_KEY_0, value: "credential.https://github.com.helper"}
  - {name: GIT_CONFIG_VALUE_0, value: '!f() { test "$1" = get || exit 0; echo username=x-access-token; echo "password=$GITHUB_TOKEN"; }; f'}
  - {name: GIT_TERMINAL_PROMPT, value: "0"}
  - {name: REPO_URL, value: "{{inputs.parameters.repo-url}}"}
  - {name: REVISION, value: "{{inputs.parameters.revision}}"}
```

- The helper is scoped to `https://github.com` and answers only `get`.
- `GIT_TERMINAL_PROMPT=0` makes a missing or nonexistent repo fail fast instead of hanging.
- The same env block works in `create-pr`. Alternatively keep `gh auth setup-git`, which is acceptable.
- `gh` needs only `GH_TOKEN` or `GITHUB_TOKEN` in env. It reads `GITHUB_TOKEN` automatically.
- `gh pr create` infers the repo from the clone's `origin`. Consider `--repo "$SPEC_REPO_SLUG"` to be explicit.

**Script shape (both containers): validate first, fail closed, quote everything, `--` before positionals:**

```sh
set -eu
case "$REPO_URL" in https://github.com/jconlon/*) ;; *) echo "repo-url not allowed"; exit 1;; esac
echo "$REVISION" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$' || { echo "bad revision"; exit 1; }
git init /workspace
git -C /workspace remote add origin -- "$REPO_URL"   # verify '--' accepted by `remote add`; else rely on validation
git -C /workspace fetch --depth=1 origin "$REVISION"
git -C /workspace checkout FETCH_HEAD
```

- In `create-pr`, `IMAGE`, `SPEC_REPO_URL` and `SPEC_MANIFEST` are interpolated into the **`sed` expression** (`image-build-push.yaml:139`), separate from the shell problem. A `|` or `&` in `IMAGE` changes the sed program. Validate `IMAGE` against the image regex (no `|`, `&` or `\`) before `sed`, or replace sed with `yq`, which is already in ci-tools.
- Also validate `SPEC_MANIFEST`:
  - relative path, no leading `/` or `-`
  - no `..` segment (segments must not start with `.`)
  - ends in `.yaml`/`.yml`
- Use `git clone -- "$SPEC_REPO_URL" /spec-repo` and `git add -- "$SPEC_MANIFEST"`.
- Kaniko's `args` (`--destination={{…image}}` etc.) are an argv list with no shell, so there is no shell injection. `--context-sub-path`/`--dockerfile` could still point elsewhere in the clone, which is low risk. The CWT-level `context` and `dockerfile` validation should match `^[A-Za-z0-9_][A-Za-z0-9._/-]*$` with no `..`. That check is easiest in the init container, which already runs a shell: pass `CONTEXT`/`DOCKERFILE` as env and validate there.

### 9. Tests

Today:
- `tests/argo-events/chainsaw-test.yaml`:
  - asserts the ArgoCD apps, EventBus (Kafka), EventSource and Sensor conditions
  - asserts the LB IP `192.168.0.221` (`:133-141`)
  - `argo-events-webhook-reachable` POSTs `image:"test:latest"` + `repo:https://git.example.invalid/...` to the IP and expects 200 (`:157-170`)
  - `argo-events-e2e-trigger` POSTs and polls for a Workflow with a per-run prefix (`:203-245`)
  - both clean up in `finally` (#138)
  - asserts the CWT exists
- `tests/kgateway/chainsaw-test.yaml:315-328` POSTs `{"repo":"test","commit":"abc123"}` without auth and expects 200.
- `tests/argo-workflows/chainsaw-test.yaml` only checks apps, deployments, the LB IP `.209`, secrets present and the CWT exists. **No change needed** beyond an optional new assert (below).

Needed changes:
1. **Token source:** read it inside the script from the K8s Secret. There is precedent: `tests/argo-workflows/chainsaw-test.yaml` already pipes secret data from `kubectl get secret … -o jsonpath` without echoing it. Keep it out of argv and logs by feeding the header to curl on stdin:

   ```sh
   TOKEN=$(kubectl get secret git-push-webhook-token -n argo-events -o jsonpath='{.data.token}' | base64 -d)
   printf 'Authorization: Bearer %s\n' "$TOKEN" | curl -sS -o /dev/null -w '%{http_code}' -H @- -X POST https://events.verticon.com/push ...
   ```

   Never use `set -x`, and never echo `$TOKEN` or the header. Chainsaw prints script stdout/stderr, so only the status code should be printed.
2. **URL:** switch both POSTs from `http://192.168.0.221:12000/push` to `https://events.verticon.com/push`. Resolution works from mullet; the `--resolve` trick from the kgateway test is optional.
3. **Payloads must pass the allowlist** or the positive test will never see a Workflow:
   - `repo`: `https://github.com/jconlon/chainsaw-nonexistent-${NS#chainsaw-}`. This is allowlisted but the repo does not exist, so the clone fails with "repository not found", nothing builds and nothing is pushed. `GIT_TERMINAL_PROMPT=0` makes it fail fast.
   - `commit`: 40-hex, e.g. `$(printf '%040x' "$(date +%s)")`
   - `image`: `registry.verticon.com/library/chainsaw-test:<hex>`
   - `service`: the per-run prefix
   - `spec-*`: `""`
   - Drop the `test:latest` payload.
4. **New negative steps:**
   - (a) POST **without** a token: expect **401** and no Workflow with that run's prefix after ~20s.
   - (b) POST **with** a valid token but a non-allowlisted field (`repo: https://git.example.invalid/x.git` or `image: evil.example/x:1`): expect HTTP 200, because the EventSource accepted it, but **no Workflow** with that prefix within ~20s.
   - Keep the `finally` cleanup on both, in case filters regress.
5. Remove the `argo-events-service-has-ip` step (`:133-141`) when the LB Service is deleted. Optionally replace it with an assert that `git-push-eventsource-lb` is absent.
6. `tests/kgateway/chainsaw-test.yaml:315-328`: change it to expect **401** for the unauthenticated POST. That proves the route is reachable and auth is enforced, with no token handling and no Workflow side effects.
7. Optional static guard in `tests/argo-workflows`: a script step asserting that `kubectl get clusterworkflowtemplate image-build-push -o yaml` contains no `{{inputs.parameters` inside `command`/`args` of `sh`/`bash`. A simpler check is no `{{inputs.parameters.` outside `env[].value` and kaniko `args`.
8. `just test-build-e2e` (`scripts/ci.nu`) needs no param change. Run it after the CWT edit to prove clone → build → push → PR still works with the env-var scripts and pinned images.

### Recommended design (ordered implementation steps)

**Phase A: secret and auth (needs user step U1 first)**
1. Add `teller/.teller-argo-events.yml` (§4). Add it to the teller table in `scripts/README.md` and to the CLAUDE.md File Structure.
2. **User**: create the GSM secret, then run the teller command to create `argo-events/git-push-webhook-token` (U1, U2).
3. **User**: update the callers outside this repo to send the header (U3), **before** step 4 lands, so CI is not silently dropped.
4. EventSource `git-push-eventsource.yaml`: add `authSecret: {name: git-push-webhook-token, key: token}` and rewrite the header comment, which is stale (still mentions Caddy and "no auth").

**Phase B: sensor**
5. `git-push-sensor.yaml`: add `filters.data` to `git-push-dep` (default `and`). Every regex is anchored, and all six fields must exist:

   ```yaml
   filters:
     data:
       - path: body.repo
         type: string
         value: ['^https://github\.com/jconlon/[A-Za-z0-9][A-Za-z0-9._-]*$']
       - path: body.commit
         type: string
         value: ['^[0-9a-f]{7,40}$']
       - path: body.image
         type: string
         value: ['^registry\.verticon\.com/[a-z0-9]+([._-][a-z0-9]+)*(/[a-z0-9]+([._-][a-z0-9]+)*)*:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$']
       - path: body.service
         type: string
         value: ['^[a-z0-9]([a-z0-9-]{0,40})$']
       - path: body.spec-repo-url
         type: string
         value: ['^(https://github\.com/jconlon/[A-Za-z0-9][A-Za-z0-9._-]*)?$']
       - path: body.spec-manifest
         type: string
         value: ['^(([A-Za-z0-9_][A-Za-z0-9._-]*/)*[A-Za-z0-9_][A-Za-z0-9._-]*\.ya?ml)?$']
   ```

   - `service` allows a trailing `-` (`freshrss-producer-`) and none (`streams`). Max 41 chars, so a generateName of ≤63 fits.
   - `spec-manifest` segments cannot start with `.`, which blocks `..`.
   - Optionally restrict `image` projects to `(freshrss|library)/` (decision D3).
   - Verify gjson path handling of the hyphenated keys `spec-repo-url`/`spec-manifest`. The existing `dataKey: body.spec-repo-url` already works with gjson, so it should.
6. Narrow RBAC (§6): replace the `*` ClusterRole with a Role (workflows: create/get/list/watch; workflowtemplates: get/list/watch) in `argo-workflows` plus a small ClusterRole (clusterworkflowtemplates: get/list/watch). Fix the comment at `git-push-sensor.yaml:89-93`.

**Phase C: template**
7. `image-build-push.yaml`:
   - all `{{inputs.parameters.*}}` move to `env` (git-clone: `REPO_URL`, `REVISION`, `CONTEXT`, `DOCKERFILE`; create-pr: `IMAGE`, `SPEC_REPO_URL`, `SPEC_MANIFEST`)
   - validation block at the top of each script
   - `--` before positionals
   - credential helper via `GIT_CONFIG_*` env (§8); remove the `url.insteadOf` line
   - `GIT_TERMINAL_PROMPT=0`
   - validated `IMAGE` before `sed` (or `yq`)
   - The `when:` at `:41` interpolates `spec-repo-url` into a govaluate expression, which is a non-shell injection surface. It is low risk once the sensor and the init/create-pr validation exist. Consider `when: "{{workflow.parameters.spec-repo-url}} != ''"`. Simplest is to keep it and rely on validation, or have create-pr no-op when the value is empty.
8. Pin images (§7): alpine/git and kaniko by `tag@digest` now; ci-tools after rebuilding with an immutable tag (step 9).
9. ci-tools: pin the base image, add checksums, build `:<immutable-tag>`, pin it in the CWT. Updating the `CLAUDE.md:94` rebuild command is a separate commit, or within this one.

**Phase D: exposure, tests, docs**
10. `events-httproute.yaml`:
    - backendRef → `git-push-eventsource-svc:12000`
    - optionally tighten the match to `Exact /push` + `method: POST`
    - delete `git-push-lb-service.yaml`
    - update `argo-events-values.yaml:4` and the EventSource comment
11. Tests per §9 (argo-events rewrite + negative cases; kgateway → expect 401).
12. Update `scripts/hooks/post-push.tmpl` to the 6-field payload with an auth header. Alternatively, delete it and point to `project-templates` as the canonical hook (D5).
13. Docs:
    - `scripts/hooks/README.md`, `scripts/README.md:622-630`, `CLAUDE.md:96-99` (also fix the stale `git-push-build` name)
    - `README.md:786`
    - `docs/networking.html`/`docs/cluster.html` if they list `.221`
14. Verify:
    - `just test-suite argo-events`, `just test-suite kgateway`, `just test-suite argo-workflows`
    - `just test-build-e2e`
    - one real push from a freshrss dev repo

**Rollout ordering.** ArgoCD auto-syncs from HEAD, so a single push lands everything. U1–U3 must happen **before** pushing. Otherwise:
- the EventSource fails because the Secret is missing, or
- real hooks get 401s, which the hooks swallow silently (they never fail the push).

### Decisions the user must make

| # | Decision | Recommendation |
|---|---|---|
| D1 | Where hook callers get the token | Hook reads `ARGO_EVENTS_TOKEN` from env, else a file `${XDG_CONFIG_HOME:-$HOME/.config}/verticon/argo-events-token` (mode 600). The file is populated once from GSM via a dotfiles teller config. Don't run `teller` inside the hook (slow, needs gcloud auth on every push). Send it as `-H @-` from stdin so it isn't in `ps` argv. |
| D2 | Remove the plain-HTTP MetalLB IP `192.168.0.221` | **Yes.** Only the chainsaw test uses it; all hooks use the hostname. Re-point the HTTPRoute to `git-push-eventsource-svc`. |
| D3 | How tight the `image` allowlist is | Restrict to `registry.verticon.com/(freshrss\|library)/…` (known projects). Loosen when a new project is added. The alternative is any project under `registry.verticon.com/`, which is looser and has less upkeep. |
| D4 | Sensor RBAC | Narrow it (Role + small ClusterRole, §6), verify with the e2e test, and keep the old ClusterRole in git history for a quick rollback. |
| D5 | `scripts/hooks/post-push.tmpl` in this repo | Retire it in favour of `project-templates/scripts/hooks/post-push`, which is the template actually used. It only sends `repo`/`commit`, which the filters will drop. Alternatively update it to the 6-field + auth form. |
| D6 | Kaniko's future (archived upstream) | Pin `v1.24.0@digest` now. Open a separate issue to evaluate the Chainguard fork or buildah/BuildKit. |
| D7 | ci-tools tag scheme | Immutable date or gitsha tag + digest pin, plus Harbor tag-immutability rule on `library/ci-tools`. |
| D8 | pre-push vs post-push in freshrss-producer/enricher-article | Those hooks fire **before** the push reaches GitHub, so the build can race the push and fetch a SHA that isn't there yet. This is out of scope for #141 but worth a project issue: switch them to post-push like `freshrss-streams`. |

### Manual user actions

- **U1.** Create GSM secret `argo-events-git-push-webhook-token` in project `1000827005146` with a random value (e.g. `openssl rand -hex 32` piped straight into `gcloud secrets create … --data-file=-`). Agents must not handle the value.
- **U2.** Run the teller command from `teller/.teller-argo-events.yml` (after it is committed) to create `argo-events/git-push-webhook-token`, key `token`. Do this **before** pushing the EventSource change.
- **U3.** Update the hook callers outside this repo to send `Authorization: Bearer <token>` (per D1):
  - `~/git/project-templates/scripts/hooks/post-push` (template for new repos)
  - `~/git/freshrss-streams/scripts/hooks/post-push` + re-copy to `.git/hooks/post-push`
  - `~/git/freshrss-producer/scripts/hooks/pre-push` + `.git/hooks/pre-push`
  - `~/git/freshrss-enricher-article/scripts/hooks/pre-push` + `.git/hooks/pre-push`
  - curl examples in the `.claude/CLAUDE.md` files of freshrss-producer, freshrss-enricher-article, project-templates; the `192.168.0.221` row in `~/git/freshrss/.claude/CLAUDE.md:85`
- **U4.** Put the token on each workstation that pushes (per D1, e.g. a dotfiles teller config writing `~/.config/verticon/argo-events-token`). That belongs in the **dotfiles** repo, which is out of scope here.
- **U5.** Rebuild ci-tools with an immutable tag (or let the coder do it via `argo submit`), and optionally enable Harbor tag immutability for `library/ci-tools`.
- **U6.** After rollout: run one real push from a freshrss dev repo to confirm the authenticated path end to end.
