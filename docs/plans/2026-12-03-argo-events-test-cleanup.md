# 2026-12-03 — argo-events chainsaw test cleanup (issue #138)

Issue: https://github.com/jconlon/ops-microk8s/issues/138

## Goal

`just test-suite argo-events` must not leave failed `health-check*` / `git-push-test*`
Workflows (and their `Init:Error` pods) behind in `argo-workflows`.

## Acceptance criteria

- After `just test-suite argo-events`, no new `health-check*` or `git-push-test*` Workflows or pods remain in `argo-workflows`.
- The argo-events suite still passes.
- `just pods-unhealthy` is clean right after a full `just test`.

## Status

- [x] coder: add cleanup to `tests/argo-events/chainsaw-test.yaml`, run suite, delete existing leftovers
  (2026-12-03: per-run `$namespace`-derived prefix + label-scoped `finally` cleanup on both webhook steps;
  suite passes; no leftovers existed — prior partial fix ee8de91 had already cleared them)
- [x] coder: hardening pass after review (2026-12-03): fully anchored regex (prefix + 5-char suffix),
  `--wait=false` restored, WARNING on empty poll, re-list after 3s to catch late duplicates, e2e POST
  failure fails the step, payload repos switched to unresolvable `git.example.invalid` URLs;
  suite passes, no leftovers, `just pods-unhealthy` clean
- [ ] reviewer + auditor
- [ ] documenter (if needed)
- [ ] release Phase 1 (commit)
- [ ] user gate → release Phase 2 (push)
