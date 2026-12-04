# Git Hooks

## post-push — CI build trigger

The canonical CI hook lives in the **project-templates** repo:
`~/git/project-templates/scripts/hooks/post-push`
(https://github.com/jconlon/project-templates). `just create-project` in the
`freshrss` repo copies it into new dev repos and installs it as
`.git/hooks/post-push`. This repo no longer ships its own hook template: the old
`post-push.tmpl` sent only `repo`/`commit`, which the sensor's allowlist now
drops (issue #141).

After a successful `git push`, the hook POSTs a JSON payload to the Argo Events
webhook at `https://events.verticon.com/push`. The `git-push` Sensor checks the
payload against its allowlist and submits a Workflow from the
`image-build-push` ClusterWorkflowTemplate in `argo-workflows`.

### Payload

All six fields are required. A payload that is missing a field, or whose field
fails the allowlist, is **silently dropped**: the webhook still returns HTTP 200,
but no Workflow is created. The allowlist lives in
`argo-events-gitops/resources/sensors/git-push-sensor.yaml`.

| Field | Allowed values |
|---|---|
| `repo` | `https://github.com/jconlon/<repo>` (`.git` suffix OK; SSH remotes are dropped) |
| `commit` | full 40-char lowercase hex SHA, reachable from a branch of `repo` (the build fails for PR-only, fork or unpushed commits) |
| `image` | `registry.verticon.com/<project>/<name>:<tag>` |
| `service` | `[a-z0-9][a-z0-9-]{0,40}`; becomes the Workflow's `generateName` |
| `spec-repo-url` | `https://github.com/jconlon/<repo>`, or `""` for build-only |
| `spec-manifest` | relative path to a `.yaml`/`.yml` file (no `..`), or `""` |

### Testing the hook manually

> **Warning:** this is not a dry run. A payload that passes the allowlist
> creates a **real Workflow** in `argo-workflows`. If `repo` exists and `commit`
> is on one of its branches, that Workflow builds the image and pushes it to
> Harbor (and opens a PR when `spec-repo-url` is set). Use a repo that does not
> exist, as below, to exercise only the trigger. Then delete the Workflow:
> `argo delete -n argo-workflows <name>`.

```bash
curl -X POST https://events.verticon.com/push \
  -H 'Content-Type: application/json' \
  -d '{"repo":"https://github.com/jconlon/does-not-exist-myapp","commit":"0123456789abcdef0123456789abcdef01234567","service":"myapp-","image":"registry.verticon.com/library/myapp:0123456","spec-repo-url":"","spec-manifest":""}'
# Expected: HTTP 200 (also returned for dropped payloads — check for the Workflow).
# The Workflow then fails in git-clone (repository not found), so nothing is built.
```

Then check for the triggered workflow:
```bash
argo list -n argo-workflows | grep myapp-
```

### Monitoring

- Argo Workflows UI: https://workflows.verticon.com
- Argo Events logs: `kubectl logs -n argo-events -l eventsource-name=git-push`
- Sensor logs: `kubectl logs -n argo-events -l sensor-name=git-push`
