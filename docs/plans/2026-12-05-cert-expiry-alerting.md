# 2026-12-05: cert-manager certificate expiry and Ready alerting (issue #159)

Issue: https://github.com/jconlon/ops-microk8s/issues/159 (follow-up from #154)

## Goal

Every kgateway host sends HSTS max-age=31536000. A failed Let's Encrypt renewal is therefore a hard browser lockout, so it must alert well before expiry.

## Acceptance criteria

- Prometheus scrapes the cert-manager controller metrics: `certmanager_certificate_expiration_timestamp_seconds` and `certmanager_certificate_ready_status` exist for every Certificate in kgateway-system.
- A PrometheusRule with:
  - a warning when expiry is under 14 days;
  - a critical when expiry is under 3 days, or when Ready=False for 1h.
- The rule is loaded by Prometheus, and alerts route to the existing Alertmanager receivers.
- A test (chainsaw) asserts that the metrics are present and the rule is loaded. The test proves the expressions evaluate: for example, a lowered threshold returns results via the Prometheus API, without firing a real alert.
- `just test` is green.

## Status

- [x] coder — cert-manager chart ServiceMonitor (honorLabels: true) + PrometheusRule `cert-manager-alerts` in monitoring/rules (cluster-rules app) + 4 read-only Prometheus checks in tests/cert-manager
- [ ] reviewer + auditor
- [x] coder round 2 — N1-N5: comment covers all three Deployments; CertificateRenewalOverdue (renewal >2d late) and CertificateExpired (< 0) added, ExpiryCritical now >= 0 and < 3d, NotReady uses condition!="True" (Unknown alerts too); tests retry 6x20s and compare per-name sets
- [x] documenter
- [x] coder round 3 — N1: lifetime comments no longer hard-code 90 days (renewal at 2/3 of lifetime), revisit note added; N2: ExpiringSoon now [3d, 14d) so it never stacks with ExpiryCritical; N3: test comment says the expression queries copy the rule by hand; N4: no change (see below)
- [x] release Phase 1 (commit) — `68a88d4` (local, not pushed)
- [x] user gate → release Phase 2 (push + verify), 2026-12-05. Results:
  - Push: `670a5c1..0cdb6c2` (`a7b1e96` #164 plan, `68a88d4` feat, `0cdb6c2` SHA record). Pushed manually by the user.
    Hard refresh of `cert-manager` and `cluster-rules` used. Both Synced/Healthy, no conditions. `cert-manager`
    shows revisions `v1.20.3` (chart) and `0cdb6c2` (values). No phantom OutOfSync.
  - cert-manager pods rolled once: `cert-manager-547dbb4589-kfrnn`, `cert-manager-cainjector-674887cfd8-nfkfg`,
    `cert-manager-webhook-6c7d9cdc9-zmtqq`. All Running and Ready, 0 restarts.
  - Certificates: 17/17 Ready. Every `notAfter` is identical to the pre-push baseline (none reissued).
  - ServiceMonitor `cert-manager/cert-manager` exists.
  - Prometheus: `up{namespace="cert-manager"}` = 1 for all 3 targets. `count(certmanager_certificate_expiration_timestamp_seconds{namespace="kgateway-system"})` = 17.
    `/api/v1/rules` group `cert-manager`: 6 rules, all health=ok (CertificateRenewalOverdue, CertificateExpiringSoon,
    CertificateExpiryCritical, CertificateExpired, CertificateNotReady, CertManagerCertificateMetricsAbsent).
    `/api/v1/alerts`: no cert alert firing or pending.
  - Tests: `just test-suite cert-manager` PASS 1/1. `kgateway` PASS 1/1. `just test` PASS 18/18.
    `just pods-unhealthy`: no unhealthy pods.
  - Pending user check: none beyond the delivery work tracked in #165 (desktop-only).

## Follow-ups

- **Shorter Let's Encrypt lifetimes:** Let's Encrypt plans shorter default certificate lifetimes (about 64 days, then 45 days). cert-manager renews at 2/3 of the lifetime, so renewal moves closer to expiry (about 21 and 15 days). When that happens, revisit the 14d (ExpiringSoon) and 3d (ExpiryCritical) thresholds. CertificateRenewalOverdue compares against cert-manager's own renewal time, so it is lifetime-independent.
- **N4 (no change):** confirmed on 2026-12-05 with `helm template --repo https://charts.jetstack.io cert-manager --version v1.20.3 --show-only templates/servicemonitor.yaml` (render only, with our values) that the chart renders exactly one ServiceMonitor endpoint (`targetPort: http-metrics`, `honorLabels: true`).
