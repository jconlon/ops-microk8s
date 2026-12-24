# Make the ops-microk8s GitHub repo private (#204)

Tracking file for the cut-over. Background and the full list of what reads the repo: #204. The safe `add-repo` command: #205.

**Risk:** 65 of the 70 ArgoCD Applications read this repo without a login. If it goes private before ArgoCD has a working credential, they stop syncing. Running workloads are not affected.

## A. Prepare (repo still public)

- [x] USER: create the PAT (2026-12-24): fine-grained, this repo only, Contents read-only, in GSM as `argocd-repo-ops-microk8s` version 1. #205 calls it `argocd-repo-ops-microk8s-token`; the name without `-token` is the real one.
- [ ] USER: fill in the PAT's expiry date (GitHub's token settings page shows it). Do not switch while this is blank. **PAT expires on: ____-__-__**
- [ ] USER: fix the freshrss credential, Secret `argocd/repo-26402675` (`insecure: true`). Until then the test `argocd-repo-secrets-tls-verified` is red, and a suite that is already red can hide a real failure during the cut-over. Either option from #205:
  - (a) no token needed: `kubectl patch secret repo-26402675 -n argocd --type json -p '[{"op":"remove","path":"/data/insecure"}]'`
  - (b) put its token in GSM, map it in `teller/.teller-argocd.yml` as `ARGOCD_REPO_TOKEN_FRESHRSS`, and run `just argocd-add-repo https://github.com/jconlon/freshrss`
- [ ] `just test` is fully green after that fix, `argocd-repo-secrets-tls-verified` included
- [ ] #205 code committed and pushed: `ops argocd add-repo`, `teller/.teller-argocd.yml`, `ops lint argocd`
- [ ] Sync test committed and pushed: `ops argocd sync-check` and the test `argocd-apps-syncing` (passed on 2026-12-24, 70 of 70 Synced)
- [ ] USER: delete the three old argocd contexts, which skip TLS verification: `argocd context 10.152.183.205 --delete`, `argocd context argocd.local --delete`, `argocd context 192.168.0.200 --delete`. If one of them was the current context, `ops argocd login` in the next step sets a new one.
- [ ] USER: `ops argocd login` (answer no to any TLS warning), then `just argocd-add-repo https://github.com/jconlon/ops-microk8s`
- [ ] Verify: `ops argocd list-repo` shows the repo with INSECURE false and status Successful; `just argocd-sync-check --strict` passes, the 65 apps included
- [ ] USER: on GitHub's token settings page, check that the ArgoCD PAT lists this repo with Contents: read. ArgoCD cannot prove this while the repo is public, because GitHub lets any valid token read a public repo.
- [ ] USER: check the type, repo access and expiry of `github-pat` (Argo Workflows; it needs contents and pull request write on this repo)
- [ ] USER: decide on `.github/workflows/claude-code-review.yml` (19 of its 21 runs failed; private runs use the Actions allowance)
- [ ] `just lint-secrets --history` is clean, and `just install-hooks` has been run in each working clone

## B. Switch (USER, at a quiet time, nothing being pushed)

- [ ] Every step in A is done: the PAT expiry date is filled in and `just test` is green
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

1. Fix the PAT (access or expiry), add it as a new GSM version, and run `just argocd-add-repo` again.
2. If that does not help quickly, USER makes the repo public again; ArgoCD then needs a hard refresh. An invalid stored PAT can still block access to a public repo: if so, remove the credential with `argocd repo rm https://github.com/jconlon/ops-microk8s --server argocd.verticon.com --argocd-context argocd.verticon.com`.

## E. Docs, after the switch

- [ ] `CLAUDE.md`, "Secret scanning": replace "This repo is public". The rule stays: the history was public, and GitHub no longer scans the repo.
- [ ] `README.md`, ArgoCD bootstrap: a rebuilt cluster needs the repo credential before `argoCD-apps/argocd-self-managed.yaml` and the app-of-apps are applied (bootstrap fallback in `teller/.teller-argocd.yml`)
- [ ] Comments that call the repo public: `monitoring/helm/grafana-only-values.yaml:9` and `argo-workflows-gitops/templates/image-build-push.yaml:164`
- [ ] PAT rotation and expiry in `README.md`, `CLAUDE.md` and `docs/` (the runbook is in `teller/.teller-argocd.yml`)

## Open decisions (USER)

- [ ] Accept losing GitHub secret scanning and push protection? gitleaks becomes the only scan.
- [ ] How to be reminded before the ArgoCD PAT expires (calendar entry or an alert)
- [ ] `github-pat`: expiry date, and who renews it
- [ ] `claude-code-review.yml`: fix or remove
- [ ] GitHub plan: protected branches on a private repo need GitHub Pro
- [ ] Clones on other machines need a GitHub login to pull
- [ ] freshrss credential (Secret `repo-26402675`): rotate its token if the old `add-repo` was ever used? (Fixing `insecure: true` is a step in A.)
- [ ] `ops argocd login` still passes the admin password in argv: open a follow-up issue?
