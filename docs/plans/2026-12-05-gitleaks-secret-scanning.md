# 2026-12-05 — gitleaks secret scanning (issue #163)

Issue: https://github.com/jconlon/ops-microk8s/issues/163 (follow-up from #160)

## Goal

Stop secrets from being committed to this public repo. The Grafana admin password sat in plain text from 54e5331 until #160. Add gitleaks scanning: a just recipe backed by a Nushell script, a pre-commit hook, an allowlist for known false positives, and a one-time scan of the full history.

## Acceptance criteria

- `just lint-secrets` (or similar) exits 0 on the current tree and non-zero on a planted test secret.
- A one-time full-history scan has been run. Each finding is either a live secret that was rotated or an entry in the allowlist with a reason.
- Output never prints secret values (`--redact`).
- Documented in `scripts/README.md`, with a mention in CLAUDE.md.

## Status

- [x] coder — gitleaks 8.30.1 in devbox.json; `ops lint secrets [--staged|--history]` (`just lint-secrets`), `ops lint install-hook` (`just install-hooks`), `scripts/hooks/pre-commit`, `.gitleaks.toml`, `.gitleaksignore` (no entries yet). Tree scan clean; history has 1 unresolved finding (see below)
- [x] reviewer + auditor (round 1: B1 global path allowlist hid force-added files from --staged/--history; B2 symlinked hook skipped silently when its target is missing; N1-N8, auditor 4-6)
- [x] coder round 2 — B1: directory skips moved to tree-only `.gitleaks-tree.toml` (extends `.gitleaks.toml`); B2: `install-hook` writes a regular-file stub to `<git common dir>/hooks/pre-commit` that runs the checked-out `scripts/hooks/pre-commit` or blocks the commit if it is missing (also fixes N4 worktrees); custom `yaml-literal-password` rule; `.gitleaksignore` entries for the rotated FreshRSS DB and Grafana #160 passwords; N1, N3, N5-N8, auditor 4-6. Tree scan clean; `--history` 3 findings (1 AWS pending + 2 new FreshRSS, below), exit 1
- [x] reviewer + auditor round 2 (F1 blocking: placeholder `stopwords` matched as case-insensitive substrings, so `ExampleCorp2024` passed; F2-F6, N-A2-N-A7)
- [x] coder round 3 — F1: stopwords replaced by an anchored whole-value placeholder allowlist; F2/N-A3: custom regex split into double-quoted / single-quoted / plain branches (quoted: any first character, spaces allowed; plain: spaces allowed, ends at ` #`), trailing `,`, template/ref exclusions anchored (`^{{`, `^${`, `^$(`, `^<`) as allowlists; N-A2: existingSecret allowlist anchored to the key at line start; N-A4: `ops lint secrets` exits 2 on a `.gitleaksignore` entry without a full 40-hex sha (documented in its header); N-A5: stub blocks the commit if `scripts/hooks/pre-commit` lacks `ops lint secrets`; N-A6/F6: hooks README notes (working-tree config for `--staged`; stub runs the branch's script); F3: `.dot-agent-deck/` and `.claude/settings.local.json` in `.gitignore`; F4/N-A7: a symlinked hook counts as ours only if it resolves to `scripts/hooks/pre-commit` in a worktree of this repo; F5: `hooks/` in the scripts/README.md tree. AWS key fingerprint added to `.gitleaksignore` (revoked). Flow mappings, block scalars and the two-line env form are documented as not covered. 41/41 throwaway-repo checks pass. Tree scan 0 (exit 0); `--history` 2 findings (the pending FreshRSS admin/API passwords), exit 1; no new hits from the wider regex
- [x] reviewer + auditor round 3 (no blocking issues; N-R3-1..4, N3-1..4, `gitleaks:allow` note)
- [x] coder round 4 — N-R3-1: CRLF lines matched (`[ \t\r]*$`); N-R3-2: optional YAML tag (`!!str`) and/or anchor (`&a`) before the value, alias `*a` still excluded; N3-1/N-R3-3: template/placeholder allowlist anchored on the whole value (`{{ ... }}`, `${...}`, `$(...)`, letters-only `<...>`); N3-2: `\"` and `''` escapes in quoted values; N3-4/N-R3-4: quoted keys need no space after `:`, unquoted keys may contain spaces (`db password:`); N3-3: stub checks the exact line `exec nu ./ops lint secrets --staged` (`grep -qxF`), a round-3 stub is upgraded without `--force`; `gitleaks:allow` documented as a limit everywhere, and `--staged` warns (file:line, no block) when the staged diff adds one. Throwaway repos: 35/35 rule cases, 24/24 stub/hook cases (incl. B1, B2, worktree, core.hooksPath, --force backup, N-A4, F4). Tree scan 0 (exit 0); `--history` then still had the 2 FreshRSS findings (exit 1), since resolved: see **Final** below (0 findings, exit 0)
- [x] documenter — CLAUDE.md (file tree: .gitleaks*, lint.nu, hooks/; Memories `just lint-yaml`/`lint-secrets`/`install-hooks`; new "Secret scanning" section: usage, finding handling, limits) and README.md (Development Tools lint lines); no docs/*.html page covers repo tooling, so none changed
- [x] final review + audit — no blocking findings; tree, `--staged`, `--history` all 0 (exit 0), history scan ~3 s
- [x] coder final polish — `--staged` `gitleaks:allow` warning prints clean paths (`core.quotePath=false`, fixed `a/`/`b/` prefixes against `diff.mnemonicPrefix`/`diff.noprefix`, `--no-textconv`, trailing TAB stripped for paths with spaces); `.gitleaks.toml` notes on known false positives (block-scalar prose, `${A}${B}`) and the quoted-only `{{ x }}literal` case; tree-mode chunking limit in scripts/README.md and CLAUDE.md
- [x] release Phase 1 (commit) — `92aa1af` (local, not pushed)
- [x] user gate → release Phase 2 (push), 2026-12-05. Results:
  - Push: `5a0375e..1f126da` (`92aa1af` feat + `1f126da` plan SHA record). origin/main == local main == `1f126da`.
  - No cluster manifests changed, so no ArgoCD app was re-synced or waited on. `argocd app list` shows two apps
    OutOfSync (`gpu-operator`, `strimzi-kafka-operator`). Neither is a source path changed by this push.
  - `just lint-secrets --history`: no leaks, exit 0. `just lint-secrets` (tree): no leaks, exit 0.
    `just lint-yaml`: 228 files, 0 duplicate keys, 0 parse errors, exit 0.
  - Pending user steps: re-enter the devbox shell so the gitleaks binary is on PATH; `just install-hooks` (optional, opt-in).

## History scan results (2026-12-05, gitleaks 8.30.1, `--redact`; no values recorded)

Default rules, before allowlists: 5 findings.

| Rule | File | Commit | Line | Verdict |
|---|---|---|---|---|
| generic-api-key | kafka-gitops/kafka-ui/deployment.yaml | 85431e0 | 35 | False positive: in-cluster Apicurio ccompat URL (`svc:8080/apis/...`). Allowlisted in `.gitleaks.toml` (path AND line regex) |
| generic-api-key | cosmo-gitops/config/router-json-configmap.yaml | 44c7c53 | 3 | False positive: Cosmo `upstreamSchema.key`, a 40-hex schema hash. Allowlisted (path AND secret `^[0-9a-f]{40}$`) |
| generic-api-key | cosmo-gitops/config/router.json | 44c7c53 | 1 | Same as above |
| curl-auth-header | docs/plans/2026-04-22-deploy-loki-promtail-test-plan.md | b592878 | 166 | False positive: base64 of `admin:admin` (stock Grafana default; the doc says so). Allowlisted (path AND exact secret) |
| generic-api-key | postgresql-gitops/backup/aws-credentials-secret.yaml | cbe050f | 13 | `ACCESS_SECRET_KEY` of the old AWS S3 backup credentials, added 2025-11-03, file removed in 0c826b5 (2026-02-23, migration to Ceph S3, "plaintext creds in public repo"). **Revoked** (user-confirmed 2026-12-05); `.gitleaksignore` (round 3) |

After allowlists: `ops lint secrets` (tree) 0 findings; `ops lint secrets --history` 1 finding (the AWS one), so it exits 1 until that is resolved.

### Custom rule `yaml-literal-password` (round 2, history)

Literal value on a YAML key ending in `password`/`passwd`, no entropy floor (see `.gitleaks.toml` for exclusions). Values compared by hash only, never printed.

Working tree: 2 hits before allowlisting, both false positives, now allowlisted: `harbor-gitops/helm/harbor-values.yaml:15` (`existingSecretAdminPassword:` names a K8s Secret) and `monitoring/helm-reference/prometheus-all-values.yaml:1293` (kube-prometheus-stack's documented chart default `prom-operator`, verbatim reference copy, not deployed). Tree scan: 0.

History: 8 hits from the new rule (plus the AWS generic-api-key one).

| Rule | File | Commit | Line | Verdict |
|---|---|---|---|---|
| yaml-literal-password | harbor-gitops/helm/harbor-values.yaml | 85ac0ad | 18 | False positive (`existingSecretAdminPassword`, Secret name); allowlisted |
| yaml-literal-password | freshrss/helm/freshrss-values.yaml | 3774dd8 | 53 | FreshRSS DB password; rotated (user-confirmed 2026-12-05); `.gitleaksignore` |
| yaml-literal-password | freshrss/database/freshrss-app-secret.yaml | 6c08e9f | 12 | Same value; `.gitleaksignore` |
| yaml-literal-password | freshrss/database/freshrss-role-secret.yaml | 6c08e9f | 11 | Same value; `.gitleaksignore` |
| yaml-literal-password | monitoring/helm/grafana-only-values.yaml | 54e5331 | 8 | Grafana admin password; rotated in #160; `.gitleaksignore` |
| yaml-literal-password | monitoring/helm/prometheus-values.yaml | 2890495 | 62 | Same value as the #160 Grafana one (hash match), the original "Initial Prometheus and Grafana configurations" commit; rotated in #160; `.gitleaksignore` |
| yaml-literal-password | freshrss/helm/freshrss-values.yaml | 6c08e9f | 29 | `freshrss.initialization.admin.password`: the FreshRSS admin *login* password (19 chars, a different value from the DB password). Removed in e011fd1; now GSM `freshrss-admin`. Rotated (user-confirmed 2026-12-05); `.gitleaksignore` |
| yaml-literal-password | freshrss/helm/freshrss-values.yaml | 6c08e9f | 31 | `freshrss.initialization.admin.apiPassword`: the FreshRSS API (GReader) password (17 chars, a third distinct value). Now GSM `freshrss-api`. Rotated (user-confirmed 2026-12-05); `.gitleaksignore` |

`.gitleaksignore` entries added (fingerprint `commit:file:rule:line`):

- `3774dd8…:freshrss/helm/freshrss-values.yaml:yaml-literal-password:53`, `6c08e9f…:freshrss/database/freshrss-app-secret.yaml:yaml-literal-password:12`, `6c08e9f…:freshrss/database/freshrss-role-secret.yaml:yaml-literal-password:11` — "rotated (user-confirmed 2026-12-05)"
- `2890495…:monitoring/helm/prometheus-values.yaml:yaml-literal-password:62`, `54e5331…:monitoring/helm/grafana-only-values.yaml:yaml-literal-password:8` — "rotated in #160"
- `cbe050f…:postgresql-gitops/backup/aws-credentials-secret.yaml:generic-api-key:13` — "revoked (user-confirmed 2026-12-05)" (round 3; full sha from the redacted JSON report)
- `6c08e9f…:freshrss/helm/freshrss-values.yaml:yaml-literal-password:29`, `6c08e9f…:freshrss/helm/freshrss-values.yaml:yaml-literal-password:31` — "rotated (user-confirmed 2026-12-05)" (FreshRSS admin login + API passwords; full sha from `git rev-parse 6c08e9f`)

After round 2: `just lint-secrets` 0 findings (exit 0); `just lint-secrets --history` 3 findings (exit 1): AWS cbe050f (pending) and the two FreshRSS admin/API passwords at 6c08e9f (pending).

After round 3 (wider regex: quoted values with any first character or spaces, plain values with spaces, trailing `,`; anchored exclusions; placeholder words matched as whole values only): no new history or tree hits. `just lint-secrets` 0 findings (exit 0); `just lint-secrets --history` 2 findings (exit 1), both pending the user: `freshrss/helm/freshrss-values.yaml:29` and `:31` @ 6c08e9f.

**Final (2026-12-05, after the FreshRSS admin/API fingerprints were added):** `just lint-secrets --history` 0 findings (exit 0); `just lint-secrets` (tree) 0 findings (exit 0); `just lint-yaml` exit 0. No pending history findings remain.

Not covered by `yaml-literal-password` (documented in `.gitleaks.toml` and scripts/README.md): flow mappings `{password: x}`, block scalars `password: |`, the two-line env form `- name: X_PASSWORD` / `value: ...`, and non-YAML files. Stub check (round 4): the stub runs the script only if it contains the exact line `exec nu ./ops lint secrets --staged` (`grep -qxF`), so an emptied or truncated script, or one with the command only in a comment, blocks the commit. Known limit: a script that has that line but exits before reaching it (e.g. an added `exit 0` above it) is still run. Also not covered: any line containing `gitleaks:allow` (gitleaks skips it in every mode; `--staged` warns), a whole-value template/reference with a literal inside, a letters-only `<abc>`, several JSON keys on one line.

Expected when committing this change: `--staged` (the hook) warns about 14 times that staged lines add `gitleaks:allow`, because the docs and config comments mention the marker. These are warnings only and do not block the commit.

Known limit: gitleaks' built-in config has a global allowlist (`node_modules/`, lock files, images/binaries) that applies in every mode and cannot be removed while extending the defaults (`useDefault`); a key force-added under `node_modules/` is not caught. Fixing that would mean vendoring the full default config instead of `useDefault`. This repo has no JS dependencies.

### Not caught by the default rules (round 1)

- The Grafana admin password from #160 (rotated) is **not** flagged by gitleaks' default rules, so there is nothing to put in `.gitleaksignore` for it. Default rules do not catch low-entropy literal `password:` values in Helm/YAML.
- A trial custom rule (`(admin)?password: <literal>` in YAML; not added to `.gitleaks.toml`) flagged 3 more history findings, all the same 17-char value (compared by hash): `freshrss/helm/freshrss-values.yaml:53 @ 3774dd8`, `freshrss/database/freshrss-app-secret.yaml:12 @ 6c08e9f`, `freshrss/database/freshrss-role-secret.yaml:11 @ 6c08e9f`. Added 2026-02-18, removed 2026-02-21 in e011fd1 ("Remove plaintext credentials - use Google Secret Manager via teller"). Looks like the FreshRSS DB password; whether it was rotated when it moved to GSM is unknown. **Needs user confirmation/rotation.** Whether to add such a custom rule is a separate decision (it did not match the #160 Grafana value either).

### User decisions (2026-12-05)

- FreshRSS literal (3 history findings): **already rotated**. Once the custom rule exists, record the findings in `.gitleaksignore` as "rotated".
- Custom literal-password rule for YAML/Helm: **add it** to `.gitleaks.toml`. History findings it catches that are known to be rotated (FreshRSS, Grafana #160) go in `.gitleaksignore`.
- AWS S3 backup key (cbe050f): **already revoked** (user-confirmed 2026-12-05). Fingerprint added to `.gitleaksignore` in round 3 with the comment "revoked (user-confirmed 2026-12-05)".
- FreshRSS admin login + API passwords (6c08e9f, `freshrss-values.yaml:29`/`:31`, found by the new rule in round 2): **already rotated** (user-confirmed 2026-12-05). Done: both fingerprints are in `.gitleaksignore` with the comment "rotated (user-confirmed 2026-12-05)".

### Follow-ups

- Optional GitHub Actions gitleaks job on push/PR to `main` (left out of this change).
