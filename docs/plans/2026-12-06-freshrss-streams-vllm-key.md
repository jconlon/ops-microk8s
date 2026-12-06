# 2026-12-06: freshrss-streams sends the vLLM API key (issue #168)

Issue: https://github.com/jconlon/ops-microk8s/issues/168. Prerequisite for #167 (decision D3).

Repos:
- `~/git/freshrss-streams`: Java code, `StreamsApp.java`.
- `~/git/freshrss`: manifests, `argo/manifests/streams/`.

## Goal
freshrss-streams reads an optional `VLLM_API_KEY` env var. When it is set, every vLLM request carries `Authorization: Bearer <key>`; when it is unset, nothing changes.

The Deployment gets the env var from `secretKeyRef {name: vllm-api-key, key: token, optional: true}` in namespace `freshrss`. That Secret already exists: it was created 2026-12-06 from GSM `vllm-api-key`, and is the same value as `vllm/vllm-api-key`.

## Status
- [x] Secret `freshrss/vllm-api-key` exists (24 bytes, no CR/LF, matches `vllm/`)
- [x] coder (freshrss-streams code + freshrss manifest) — 2026-12-06, uncommitted in both repos
- [x] reviewer + auditor (round 1: B1 blocking, N4, auditor N2, startup WARN, avsc doc nit)
- [x] coder round 2 — 2026-12-06: B1 fixed (key validated to visible ASCII 0x21-0x7E in the constructor, fixed message with no value or cause), N4 (`VllmClient.authorizationHeader` shared with `VllmLiveIT`), N2 (IT default `https://vllm.verticon.com`; skips if a key is set and the URL is not https), startup WARN when no key. Avro doc nit left unchanged: auto-register is on, so a doc-only edit would likely register a new `atom.entries-value` version. Still uncommitted
- [x] release Phase 1 (commit, no push, no CI): freshrss-streams `36fab21` (master, ahead 1 of origin `192388f`); freshrss `e76b7a4` (master, ahead 1 of origin `878e003`, `argo/manifests/streams/deployment.yaml` only). `just test` (63 tests, 0 failures) and `just lint` pass in freshrss-streams; the gitleaks scan of the staged diff found no leaks.
- [ ] release Phase 2: freshrss-streams build/deploy (`just push`, which triggers the CI post-push hook), then the freshrss manifest. Needs the user's go-ahead.
- [ ] verify: streams running with the key env present; summaries still work (before #167 enforcement)

## Notes (for the release)
- The YouTube change `c224583` (freshrss-streams, topology routing by content kind) ships in the same image. It awaits the user's decision before it is deployed.
- freshrss#62 is to be closed as superseded when the new image PR opens. Not closed yet.
- Cleartext to `.218` is accepted in the interim, until #169.
