---
name: observability
description: Correlates Prometheus metrics and Grafana dashboard lookup with Kubernetes resource state for this cluster. Use for troubleshooting performance/resource issues, finding relevant dashboards, or interpreting metrics trends. Pairs with the promql skill for query construction and k8s-troubleshoot for resource-state correlation.
---

# Observability (Prometheus + Grafana + K8s correlation)

Adapted from this repo's own custom `observability-agent` Agent CR
(`kagent-gitops/resources/observability-agent.yaml`), which itself replaced
kagent's bundled version — the bundled 31-tool grafana-mcp toolset alone
overflowed the local vLLM model's 8192-token context window, so it was
curated down to read-only Prometheus + dashboard lookup. That token-budget
constraint doesn't apply here (no MCP tool schemas to load), so this skill
just carries forward the curated *scope* — read-only querying and dashboard
lookup, not dashboard mutation, alerting rules, oncall, or Loki search (Loki
has its own patterns — see `scripts/loki.nu` / `just loki-*` recipes instead).

## Core capability

Query Prometheus metrics, find relevant Grafana dashboards and inspect their
panel queries, and correlate both with live Kubernetes resource state to
explain performance bottlenecks or resource pressure. For the query-writing
part, use the **promql** skill. For the "is this pod actually unhealthy"
part, use the **k8s-troubleshoot** skill or `just pods-unhealthy` /
`just node-status` / `just ceph-status`.

## Prometheus (direct API)

```bash
curl -s --data-urlencode 'query=<promql>' https://prometheus.verticon.com/api/v1/query | jq
curl -s https://prometheus.verticon.com/api/v1/label/__name__/values | jq   # discover metric names
curl -s https://prometheus.verticon.com/api/v1/labels | jq                   # discover label names
curl -s https://prometheus.verticon.com/api/v1/label/<label>/values | jq     # discover label values
```

## Grafana (direct API)

Grafana admin credentials live in Secret `monitoring/grafana-admin-credentials`
(keys `admin-user`, `admin-password`; from Google Secret Manager via
`teller/.teller-grafana.yml`, #160). Grafana is reached over https via
kgateway at https://grafana.verticon.com.

Pass the credentials to curl as a config on stdin (`curl -K -`), so the
password is never in argv, a shell variable or the output (same pattern as
`tests/loki/chainsaw-test.yaml`):

```bash
grafana_api() {
  kubectl get secret grafana-admin-credentials -n monitoring -o json \
    | jq -r '"\(.data["admin-user"] | @base64d):\(.data["admin-password"] | @base64d)"' \
    | tr -d '\r\n' | sed 's/[\\"]/\\&/g' \
    | { printf 'user = "'; cat; printf '"\n'; } \
    | curl -sS -K - "https://grafana.verticon.com$1"
}

# List datasources (resolve a UID before querying a specific one)
grafana_api /api/datasources | jq

# Search dashboards
grafana_api "/api/search?query=<term>" | jq

# Get a dashboard by UID (includes panel definitions/queries)
grafana_api /api/dashboards/uid/<uid> | jq
```

Never echo the password itself into a response or put it on a command line,
per this session's no-secrets rule.

## What this skill deliberately does not cover

- **Dashboard creation/editing/versioning/permissions** — out of scope by
  original design (context-budget curation); if you need to create or modify
  a dashboard, that's a distinct, heavier-weight task — say so explicitly
  rather than guessing at the Grafana provisioning/API-write path.
- **Alerting rules, oncall schedules, incident tracking** — not covered here.
- **Loki / log search** — use `ops loki <subcommand>` / `just loki-*` instead (see `scripts/README.md`).

## Response shape

When answering an observability question: state the metric/dashboard you
looked at, the actual query or API call used, the result, and — if relevant —
which Kubernetes resources it correlates to (pod/node/namespace). Don't
present a metric trend without grounding it in what's actually running.
