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
- [x] release Phase 2 (2026-12-06, user-run pushes): freshrss-streams `36fab21` pushed with `just push`; CI workflow `freshrss-streams-v2ljm` Succeeded (build-and-push 4m, create-pr 8s), image `registry.verticon.com/freshrss/streams:36fab21e66ee8becc74ea059804fa3f0f8e243c5`. Image PR `jconlon/freshrss#63` (one `image:` line) merged at `58b262e` by the user; `freshrss#62` closed as superseded by the user. ArgoCD `freshrss-streams` Synced/Healthy at `58b262e`. Pod `streams-6765db6569-czqzl` on the new image, Ready, 0 restarts, started 2026-12-06T19:06:25Z.
- [x] verify (partly done 2026-12-06 19:32 UTC; completed 2026-12-07, see Result below; issue closed 2026-12-07):
  - Done: `vllmApiKey=set` in the startup line; no "API key not set" WARN; no invalid-key exception; 0 ERROR lines or exceptions; Kafka Streams RUNNING after one rebalance (RUNNING → REBALANCING → RUNNING), no loop, no topology or `application.id` error. The logs do not mention the dedup store, so its restore is not confirmed.
  - Open at 19:32 (resolved by the Result below): no summary observed. `freshrss_streams_summary_total` is 0 for success, failed and skipped on every streams pod in the last 24 h, including the previous image. Over about 26 min on the new pod, `freshrss.raw` grew 2,286,748 → 2,287,060 while `atom.entries` stayed at 110. Either new raw entries are being dropped or deduplicated before the summarizer, or the summarizer is gated. The logs record no per-entry lines, so this is not yet explained.
  - YouTube (c224583): no new entry processed, so `vi_content_kind=youtube` is not verified.
  - Still to do at 19:32 (done, see Result): explain the zero summary count, then confirm `vi_summary_status` and a summary success once a new entry is processed.
  - Result, 2026-12-07, end to end with the key enforced (#167): 6 of 6 articles tagged `review` at 18:40–18:44 UTC were fetched and summarized. vLLM returned 200, there were no 401s, and the summaries were published to `atom.entries`.
  - Result, 2026-12-08, after #169: streams calls the in-cluster router (`http://vllm-router-service.vllm.svc.cluster.local`) from its pod IP, with 200s.
  - Not caused by the key: one entry tagged at 02:16 UTC on 2026-12-07, during the #171 NVIDIA outage, was published without a summary (router 404, no backend).
  - Issue #168 closed 2026-12-07.

## Notes (for the release)
- The YouTube change `c224583` (freshrss-streams, topology routing by content kind) ships in the same image. It awaits the user's decision before it is deployed.
- freshrss#62 is to be closed as superseded when the new image PR opens. Not closed yet.
- Cleartext to `.218` is accepted in the interim, until #169.
