# 2026-12-04 — argo-server unauthenticated on LAN (issue #152)

Issue: https://github.com/jconlon/ops-microk8s/issues/152

## Goal

argo-server is reachable only through kgateway (`https://workflows.verticon.com`), and its UI/API require authentication.

## Acceptance criteria

- `192.168.0.209:2746` no longer answers; the IP is free in MetalLB.
- An unauthenticated request to `https://workflows.verticon.com/api/v1/workflows/argo-workflows` gets 401.
- The argo CLI, `ops ci`, the chainsaw suites and `just test-build-e2e` still work (authenticated).
- `just test-suite argo-workflows`, `argo-events`, `kgateway` and `just test-build-e2e` pass.
- Docs updated (CLAUDE.md, README.md, docs/*.html, stale Caddy comment in the values file).

## Status

- [x] researcher (2026-12-04): only tests/argo-workflows and docs use .209; argo CLI, ops ci, test-build-e2e
  and the git-push Sensor run in kube mode (unaffected). No OIDC provider exists. argo CLI via kgateway needs
  ARGO_HTTP1=true. values.yaml sets --auth-mode=server twice (authModes + extraArgs).
- [x] user decisions (2026-12-04): auth mode `client` only; dedicated `argo-ui` SA + scoped Role, token via
  `kubernetes.io/service-account-token` Secret (GitOps, no GSM); keep kube-mode CLI, ship `ops argo token`
  (copies `Bearer <token>` to clipboard); one release (ClusterIP + client auth + SA + tests + docs).
- [x] coder (2026-12-04): values (client, ClusterIP), argo-ui-token.yaml, scripts/argo.nu + `ops`/justfile, tests
- [x] reviewer + auditor round 1 (2026-12-04): no blocking findings; non-blocking N1-N7 → round 2
- [x] coder round 2 (2026-12-04): reviewer/auditor non-blocking fixes: NodePort assertions + port-32056
  probe, invalid-token test, narrower argo-ui Role, read-only argo-events Role, artifact-download note
  (revisit with #144), xclip `-loops 1`, port-80 → HTTPS redirect + HSTS for workflows.verticon.com
  (port 80 404s for every other host: gateway-wide gap, follow-up). NetworkPolicy (N5) left as follow-up.
- [x] documenter (2026-12-04): CLAUDE.md, README.md, scripts/README.md, docs/cluster.html, docs/index.html, docs/networking.html, docs/ci-webhook-auth.html
- [x] coder round 3 (2026-12-04): argo-ui Role `pods: delete` (client-mode retry deletes pods), argo-events
  Role read-only intent documented (GitOps-managed; UI create/edit 403 after #144), NodePort-32056 probe uses
  curl exit codes (7 = closed, HTTP = FAIL, timeout = WARNING; ≥1 node must refuse) and skips if another
  Service owns 32056, `ops argo token` checks xclip before reading the Secret.
- [x] release Phase 1 (commit): 91f91c6 "fix: require auth on argo-server and remove its LAN LoadBalancer (#152)" (Refs #152)
- [x] user gate → release Phase 2 (push + verify), 2026-12-05: pushed cba5cde..91f91c6.
  - ArgoCD: argo-workflows (chart 0.45.0 + values at 91f91c6), argo-workflows-templates and kgateway-resources
    Synced/Healthy at 91f91c6.
  - Service argo-workflows-server: ClusterIP 10.152.183.49, no nodePort, no LB ingress. Server args include
    `--auth-mode=client` and no `--auth-mode=server`.
  - 192.168.0.209:2746 and node 192.168.0.137:32056 both refuse connections (curl exit 7).
  - https://workflows.verticon.com: no token → 401; bogus bearer → 401; argo-ui token → 200.
    /api/v1/version and /api/v1/info without auth → 401 (informational: nothing is answered unauthenticated).
  - http://workflows.verticon.com → 301 to https; HTTPS response carries strict-transport-security max-age=31536000.
  - README CLI example (`ARGO_SERVER=workflows.verticon.com:443 ARGO_SECURE=true ARGO_HTTP1=true ARGO_TOKEN=Bearer …
    argo list -n argo-workflows`) works and lists workflows.
  - just test-suite argo-workflows, kgateway, argo-events: PASS. just test-build-e2e: exit 0 (image verified in
    Harbor; PR #153 created and closed by the recipe's own cleanup). just pods-unhealthy: clean.
  - Leftovers: none from these tests. Pre-existing workflow freshrss-streams-bd995 (Succeeded, 5h old) is outside this work.
- [x] coder fix (2026-12-05, uncommitted): `ops argo token` put nothing usable on the clipboard. On GNOME/Wayland
  (XWayland) xclip `-loops 1` exited about 8 ms after it started, before any paste: the clipboard bridge used up the single loop.
  Dropped `-loops 1` (xclip serves every paste until replaced). A detached `ops argo clipboard-clear` job
  empties the clipboard after 60 s if its SHA-256 still matches the token (hash passed through the environment, not argv).
  Docs updated (CLAUDE.md, README.md, scripts/README.md, docs/cluster.html).
- [x] coder round 2 (2026-12-05, uncommitted): review/audit non-blocking findings. `ops argo token` checks
  xclip and setsid before reading the Secret; if the clear job cannot be started it clears the clipboard and fails.
  A new run stops any earlier clear job (pkill -u $USER), so the newest 60 s apply. clipboard-clear parses the
  delay defensively (bad value -> 60, minimum 1) and clears blind if `xclip -o` fails. xclip `-sensitive` skipped:
  the devbox xclip 0.13 rejects it. Clipboard-history caveat added to CLAUDE.md and docs/cluster.html;
  clipboard-clear listed as internal in scripts/README.md.
- [x] coder round 3 (2026-12-05, uncommitted): `setsid -f` returns before the job starts, so `ops argo token` now
  waits up to 2 s for the clear job to create an empty marker file (`$XDG_RUNTIME_DIR/ops-argo-clip-<uuid>.ready`,
  path passed through the environment; no token in it). No marker (nu could not start, a scripts/*.nu file does not
  parse, setsid failed) -> the clipboard is cleared and the command fails. A failed copy clears the clipboard blind
  and fails. pkill/pgrep use the numeric uid (`id -u`), not $USER. The clear job gets an empty stdin pipe.
  README.md notes that a new run stops the earlier clear job. Every xclip write now sends its output to /dev/null:
  the forked xclip kept nu's stdout/stderr open, so `ops argo token | ...` hung until the clipboard was replaced.
