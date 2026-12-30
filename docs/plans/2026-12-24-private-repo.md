# Make the ops-microk8s GitHub repo private (#204)

Tracking file for the cut-over. Background and the full list of what reads the repo: #204. The safe `add-repo` command: #205.

**Risk:** 65 of the 70 ArgoCD Applications read this repo without a login. If it goes private before ArgoCD has a working credential, they stop syncing. Running workloads are not affected.

## A. Prepare (repo still public)

- [x] USER: create the PAT (2026-12-24): fine-grained, this repo only, Contents read-only, in GSM as `argocd-repo-ops-microk8s` version 2 (enabled). Version 1 was not a GitHub token (401) and is already disabled. #205 calls the secret `argocd-repo-ops-microk8s-token`; the name without `-token` is the real one.
  - Correction (USER, 2026-12-29): the PAT covers two repos, `jconlon/ops-microk8s` and `jconlon/freshrss`, not this repo only.
- [x] Version 2 checked through teller (2026-12-24): one line, no whitespace, `github_pat_` prefix, and GitHub answers 200 on this repo. This proves the token is valid, not that it can read the repo once private.
- [x] PAT expiry: **none**. USER chose a token without an expiration (decided 2026-12-24). This matches GitHub, which sends no `github-authentication-token-expiration` header for version 2. The token stays valid until it is revoked, so revoke it on GitHub if it may have leaked.
- [x] (done 2026-12-24 with option (a): no `insecure` key left, the repo is Successful with INSECURE false, the 3 freshrss-repo apps are Synced, `just test-suite argocd` passes 3 of 3) Fix the freshrss credential, Secret `argocd/repo-26402675` (`insecure: true`). Either option from #205:
  - (a) no token needed: `kubectl patch secret repo-26402675 -n argocd --type json -p '[{"op":"remove","path":"/data/insecure"}]'`
  - (b) put its token in GSM, map it in `teller/.teller-argocd.yml` as `ARGOCD_REPO_TOKEN_FRESHRSS`, and run `just argocd-add-repo https://github.com/jconlon/freshrss`
  - Update 2026-12-29: the freshrss token stopped working on 2026-12-28, when USER changed a GitHub token. On 2026-12-29 USER replaced it with the shared PAT, successfully: `just argocd-add-repo https://github.com/jconlon/freshrss --env-var ARGOCD_REPO_TOKEN_OPS_MICROK8S`. Option (b)'s separate GSM secret and `ARGOCD_REPO_TOKEN_FRESHRSS` mapping do not exist, on purpose. After a rotation of the PAT, both repos need `add-repo` again (steps in `teller/.teller-argocd.yml`).
- [x] All 18 test suites pass after that fix (2026-12-24), `argocd-repo-secrets-tls-verified` included. They were run three at a time: 17 passed, and `kafka` failed once (the test consumer read nothing within its 10 s limit) and then passed twice when run alone.
- [x] #205 code committed and pushed (`3389450`): `ops argocd add-repo`, `teller/.teller-argocd.yml`, `ops lint argocd`
- [x] Sync test committed and pushed (`3389450`): `ops argocd sync-check` and the test `argocd-apps-syncing` (passed on 2026-12-24, 70 of 70 Synced)
- [x] (done 2026-12-24; only `argocd.verticon.com` is left, it is current, and has no `insecure`, `plain-text` or `core`) USER: delete the three old argocd contexts, which skip TLS verification: `argocd context 10.152.183.205 --delete`, `argocd context argocd.local --delete`, `argocd context 192.168.0.200 --delete`. If one of them was the current context, `ops argocd login` in the next step sets a new one.
- [x] (done 2026-12-24, add-repo run by USER) `ops argocd login` (answer no to any TLS warning), then `just argocd-add-repo https://github.com/jconlon/ops-microk8s`
- [x] (done 2026-12-24: Successful, INSECURE false, Secret `argocd/repo-4064178268`; 70 of 70 apps Synced; `just test-suite argocd` 3 of 3) Verify: `ops argocd list-repo` shows the repo with INSECURE false and status Successful; `just argocd-sync-check --strict` passes, the 65 apps included
- [x] (confirmed by USER on GitHub's token page, 2026-12-24) The ArgoCD PAT lists this repo with Contents: read-only. At first USER saw a token there with no permissions and no repository access. ArgoCD cannot prove the access while the repo is public, because GitHub lets any valid token read a public repo; the `add-repo` run in section C is the real test.
- [x] (checked 2026-12-24) `github-pat` (Argo Workflows): GitHub answers 200 with scopes `project, repo`, so it is a scope-based token (classic type), not a fine-grained one. `repo` covers private repos, contents and pull request write. GitHub sends no expiry header, so it appears to have no expiration.
- [x] `.github/workflows/claude-code-review.yml` removed (USER, 2026-12-24; 19 of its 21 runs had failed). `claude.yml` stays.
- [x] `just lint-secrets --history` is clean (2026-12-24), and the pre-commit hook is installed in the mullet clone
- [ ] USER: run `just install-hooks` in any other working clone

## B. Switch (USER, at a quiet time, nothing being pushed)

- [ ] Every step in A is done and `just test` is green
- [ ] GitHub: Settings > General > Danger Zone > Change visibility > Private

## C. Verify straight away

Hard-refresh before trusting the sync check. Old results stay visible until ArgoCD compares again, and on normal reconciles ArgoCD ignores repo errors for a grace period of about 180 s, so an app can still look Synced although its repo cannot be read. A requested refresh bypasses the grace period.

- [ ] Anonymous request returns 404: `curl -s -o /dev/null -w '%{http_code}\n' https://github.com/jconlon/ops-microk8s`
- [ ] USER: run `just argocd-add-repo https://github.com/jconlon/ops-microk8s` again. This is the real access test: it fails if the PAT cannot read the private repo.
- [ ] `argocd repo list --refresh hard --server argocd.verticon.com --argocd-context argocd.verticon.com` shows Successful
- [ ] Hard-refresh one app with the plain URL and one Rook/Ceph app with the `.git` URL (`argocd app get <app> --hard-refresh --server argocd.verticon.com --argocd-context argocd.verticon.com`), then all of them
- [ ] `just argocd-sync-check --strict` passes
- [ ] Push a small commit and watch ArgoCD apply it
- [ ] `just test` is fully green
- [ ] `just test-build-e2e`

## D. Rollback

1. Fix the PAT (access or expiry), add it as a new GSM version, and run `just argocd-add-repo` again, for both repos that use it (ops-microk8s and freshrss; commands in `teller/.teller-argocd.yml`).
2. If that does not help quickly, USER makes the repo public again; ArgoCD then needs a hard refresh. An invalid stored PAT can still block access to a public repo: if so, remove the credential with `argocd repo rm https://github.com/jconlon/ops-microk8s --server argocd.verticon.com --argocd-context argocd.verticon.com`.

## E. Docs, after the switch

- [ ] `CLAUDE.md`, "Secret scanning": replace "This repo is public". The rule stays: the history was public, and GitHub no longer scans the repo.
- [ ] `README.md`, ArgoCD bootstrap: a rebuilt cluster needs the repo credential before `argoCD-apps/argocd-self-managed.yaml` and the app-of-apps are applied (bootstrap fallback in `teller/.teller-argocd.yml`); the freshrss `add-repo` command follows once ArgoCD is up
- [ ] Comments that call the repo public: `monitoring/helm/grafana-only-values.yaml:9` and `argo-workflows-gitops/templates/image-build-push.yaml:164`
- [ ] PAT rotation and expiry in `README.md`, `CLAUDE.md` and `docs/` (the runbook is in `teller/.teller-argocd.yml`)

## Open decisions (USER)

- [ ] Accept losing GitHub secret scanning and push protection? gitleaks becomes the only scan.
- [x] Reminder before the ArgoCD PAT expires: not needed, the token has no expiration (USER, 2026-12-24)
- [x] `github-pat` expiry: GitHub reports none (2026-12-24), so no renewal is planned
- [x] `claude-code-review.yml`: removed (USER, 2026-12-24)
- [ ] GitHub plan: protected branches on a private repo need GitHub Pro
- [ ] Clones on other machines need a GitHub login to pull
- [ ] freshrss credential (Secret `repo-26402675`): rotate its token if the old `add-repo` was ever used? (Fixing `insecure: true` is a step in A.) 2026-12-29: ArgoCD no longer uses that token, the shared PAT replaced it (see A). USER: check that the old token is revoked.
- [ ] `ops argocd login` still passes the admin password in argv: open a follow-up issue?
