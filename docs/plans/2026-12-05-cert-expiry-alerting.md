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
- [x] release Phase 1 (commit) — SHA recorded in the follow-up docs commit
- [ ] user gate → release Phase 2 (push + verify)

## Follow-ups

- **Shorter Let's Encrypt lifetimes:** Let's Encrypt plans shorter default certificate lifetimes (about 64 days, then 45 days). cert-manager renews at 2/3 of the lifetime, so renewal moves closer to expiry (about 21 and 15 days). When that happens, revisit the 14d (ExpiringSoon) and 3d (ExpiryCritical) thresholds. CertificateRenewalOverdue compares against cert-manager's own renewal time, so it is lifetime-independent.
- **N4 (no change):** confirmed on 2026-12-05 with `helm template --repo https://charts.jetstack.io cert-manager --version v1.20.3 --show-only templates/servicemonitor.yaml` (render only, with our values) that the chart renders exactly one ServiceMonitor endpoint (`targetPort: http-metrics`, `honorLabels: true`).
