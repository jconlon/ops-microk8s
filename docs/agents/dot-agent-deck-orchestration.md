# Multi-agent orchestration with dot-agent-deck (ops-microk8s)

This guide covers what dot-agent-deck orchestration is and how to use it in this repository. It's written for someone new to the feature.

> **Version.** Written against **dot-agent-deck v0.51.7** (upstream `main` at `a942a54e`, 2026-12-03). The upstream reference is `~/git/dot-agent-deck/docs/orchestration.md`, with `installation.md`, `project-trust.md`, `idle-workers-and-notifications.md` and `keyboard-shortcuts.md` in the same folder.
>
> On 2026-12-03, v0.51.7 was installed to `~/.local/bin/dot-agent-deck`, replacing the 0.32.0 source build in `~/git/dot-agent-deck/target/release`. A daemon started before then keeps running 0.32.0 until the TUI is relaunched and the daemon restarted. Several things below don't exist or behave differently on 0.32.0; see [Section 5](#5-upgrading-from-0320).

---

## 1. Introduction

### What an orchestration is

An **orchestration** is a team of AI agents you start together, each in its own pane:

- One **orchestrator**. You talk to it. It splits your request into tasks, hands them to the other agents, reads their reports and decides what happens next. It never does the work itself.
- Several **workers** (researcher, coder, reviewer, and so on). Each has one narrow job and its own standing instructions.

The agents use three dot-agent-deck commands, which the deck teaches them when they start. You don't type them yourself:

| Command | Who runs it | What it does |
|---|---|---|
| `dot-agent-deck delegate --to <role> --task-file <file>` | orchestrator only | Sends a task to one or more workers |
| `dot-agent-deck work-done --task-id <id> --task-file <file>` | workers | Reports the finished task back to the orchestrator |
| `dot-agent-deck ack <message-id>` | workers (automatically) | Confirms a message arrived |

The orchestration runs in the deck's **daemon**. If you detach the TUI, the team keeps working, and the reports are waiting in the orchestrator's pane when you come back.

### Why bother, compared with one agent

- **Independent review.** An agent reviewing its own change has the same blind spots it had when writing it. A separate reviewer starting from scratch catches more.
- **Focus.** One agent juggling diagnosis, editing, review, docs and deploy does each less well than agents with one brief each.
- **Context stays clean.** Long sessions fill up with logs and tool output. A worker only sees what the orchestrator hands it.
- **Cost:** it takes longer in wall-clock time. You hand off a task and come back.

### Key ideas

- **Roles** live in `.dot-agent-deck.toml` at the repo root, under `[[orchestrations]]`. Each role has:
  - `name`
  - `command`: how its agent starts
  - `agent`: which CLI the command starts, needed when you start it through a launcher such as `devbox run`
  - `description`: how the orchestrator picks a worker
  - `prompt_template`: standing instructions put at the top of every task the role gets
- **Exactly one role has `start = true`.** That's the orchestrator, and it's the pane you type into.
- **Workers know nothing the task doesn't tell them.** A worker hasn't seen your conversation or any other worker's output. Everything it needs has to be in the task: file paths, the issue number, exact error text, the previous worker's findings.
- **`clear`** (default `true`) **restarts a worker's agent before every task**, so each task starts with a fresh context. `clear = false` keeps the agent running between tasks; `release` uses it so it remembers what it committed.
- **One task per worker at a time.** A worker is busy until it reports `work-done`. The orchestrator can replace an unfinished task (`delegate --supersede`) or restart a stuck worker (`pane restart <role>`).
- **When edits apply.** A worker's `command`, `agent`, `prompt_template` and `clear` are re-read on every delegation. The orchestrator's own prompt and the workers' names and descriptions are fixed when the orchestration starts, so restart it after editing those.
- **Approving project commands.** The first time you start the orchestration, and whenever a role's command, description or prompt changes, the deck shows **Review project commands**. Read it and press `a` to approve before anything runs. This stops a changed config from silently running new commands.
- **Hand-off files.** The deck keeps its files in `.dot-agent-deck/` and adds that folder to `.git/info/exclude` itself, so git ignores it without a `.gitignore` entry:
  - `worker-task-<role>.md`: the latest task
  - `work-done-<role>.md`: the latest report
  - `orchestrator-context-<id>.md`: what the orchestrator was told

  Files older than 14 days are cleaned up, so don't keep your own notes there.

---

## 2. The `ops-flow` orchestration for this repo

### Roles

Every role starts through one of the agent launchers defined in `devbox.json`, so all of them run inside the devbox environment and pick up this repo's `CLAUDE.md` and project memory. Because `devbox run` hides which agent it starts, every role also declares `agent = "claude"`. Without it, `validate` warns, and the deck can't check the agent's input box before typing into it.

| # | Role | `command` | Model | `clear` | Job |
|---|---|---|---|---|---|
| 1 | `orchestrator` | `devbox run agent-big` | Opus | — | Plans and delegates; can run `/plan` itself; owns the push gate |
| 2 | `researcher` | `devbox run agent-new` | default | `true` | Read-only diagnosis of the cluster and repo (`just` status recipes, `ops loki`, `kubectl get/describe/logs`) |
| 3 | `coder` | `devbox run agent-new` | default | `true` | Edits manifests, Helm values, nushell scripts and `just` recipes; checks with dry runs; doesn't commit |
| 4 | `reviewer` | `devbox run agent-new` | default | `true` | Checks the diff for correctness and repo conventions; reports only |
| 5 | `auditor` | `devbox run agent-new` | default | `true` | Checks for secrets, RBAC, newly exposed services or IPs, unpinned images; reports only |
| 6 | `documenter` | `devbox run agent-new` | default | `true` | Keeps `README.md`, `CLAUDE.md`, `scripts/README.md`, `MAINTENANCE.md` and `docs/*.html` current |
| 7 | `release` | `devbox run agent-small` | Haiku | `false` | Commits (phase 1); pushes and checks the deploy (phase 2, only after your go-ahead) |

Two launchers are deliberately not used. `agent` resumes the last session (`--continue`), which defeats starting fresh. `agent-plan` runs plan mode, which stops for approval.

> **Tip:** with `clear = true` the coder restarts for each task, so when the reviewer's findings come back, the orchestrator has to restate the original change along with the findings. If that gets clumsy, set `clear = false` on `coder` so it keeps working on its own change. The upstream docs recommend exactly this for a coder that addresses review findings.

### Workflow

```mermaid
flowchart TD
    You(["You: request / issue #"])
    Orch[["orchestrator"]]
    Res["researcher"]
    Cod["coder"]
    Rev["reviewer"]
    Aud["auditor"]
    Doc["documenter"]
    Gate{{"You approve the push"}}
    Rel1["release: phase 1<br/>commit, no push"]
    Rel2["release: phase 2<br/>push → ArgoCD sync → tests → issue comment"]

    You --> Orch
    Orch -->|unclear scope / diagnosis| Res --> Orch
    Orch --> Cod --> Orch
    Orch -->|in parallel| Rev
    Orch -->|in parallel| Aud
    Rev --> Orch
    Aud --> Orch
    Orch -.->|blocking findings| Cod
    Orch -->|docs affected| Doc --> Orch
    Orch --> Rel1 --> Orch
    Orch --> Gate --> Rel2 --> Orch
```

### Why there's a mandatory stop before pushing

**In this repo, pushing to `main` is a deploy.** ArgoCD syncs automatically from `main`, so a push changes the live cluster within a minute or two. There's no pull-request gate in between. So the orchestrator always:

1. lets `release` **commit** (phase 1), then
2. stops and shows you the change, the ArgoCD apps it affects and what to check, and
3. delegates the **push** (phase 2) only after you say go.

### Rules built into the role instructions

These come from `CLAUDE.md` and project memory, and are repeated in the prompts because workers start fresh every task:

- Never run `helm` or `helm repo add` locally, and never `kubectl apply` to deploy. Everything goes through git and ArgoCD.
- New reusable commands are **nushell scripts** under `scripts/`, wired up as `just` recipes.
- Never put secrets in commands.
- Don't remove scripts from `devbox.json`. Outside agents call them.
- Commit messages say `Refs #N`, **never** `Fixes`/`Closes #N`. GitHub would auto-close the issue, even across repos.
- Never close GitHub issues unless you ask.

---

## 3. How to use it

### Step 0: prerequisites (once)

1. **Run the deck at v0.51.x:** `dot-agent-deck --version`, and the daemon restarted on it ([Section 5](#5-upgrading-from-0320)).
2. **`.dot-agent-deck.toml`** exists at the repo root with the `ops-flow` orchestration. To create or update it, start an agent on the repo with Mode set to **No mode**, press `Ctrl+d`, select its card and press `g` (**Generate**, or **Update** once the file exists). Approve the proposal it shows you.
3. **Validate it:**
   ```bash
   dot-agent-deck validate        # expect: Config is valid.
   ```
   A `[warning]` about a role "the deck cannot tell which agent … launches" means that role is missing `agent = "claude"`. A warning that "workspace modes were removed" means there's a leftover `[[modes]]` block; delete it.
4. **Start the deck's daemon from your own shell, not from inside `devbox shell`.** The daemon reads its saved approvals from the state directory its environment points at. Starting it inside a project's environment can point it at a location the project chose. One deck runs every orchestration. Start it with `cd ~/git/ops-microk8s && dot-agent-deck`, and check it with `dot-agent-deck daemon status`. Other teams start in the same deck from their own folder: open the New Agent form (Ctrl+n), pick their folder and set Mode to their orchestration. Orchestrations in different folders run side by side. Two orchestrations in the same folder share the role-named `.dot-agent-deck` files and the working tree, so give each its own folder or git worktree.
5. **Log in to ArgoCD** (`release` needs it for phase 2): `just argocd-login`.

### Step 1: open the orchestration tab

1. Start the deck from your own shell: `cd ~/git/ops-microk8s && dot-agent-deck`.
2. Press `Ctrl+n` to open the New Agent form.
3. Navigate to `~/git/ops-microk8s` (`Enter` steps into a folder, `Space` selects it).
4. On the **Mode** field, press `Left`/`Right` until it shows **`Orch: ops-flow`**. The Command field disappears, because each role runs its own `command`.
5. Press `Enter`.
6. **Review project commands** appears the first time, and again after any change to a role's command, description or prompt. Read what each role will run and be told, then press `a`.

A tab named `ops-flow` opens with seven role cards in the left sidebar. The orchestrator's card has an **ORCHESTRATOR** badge, and its pane is focused.

**Check:** `dot-agent-deck daemon status` lists one row per role. The orchestrator's row reads `orchestrator (orchestrator)`, and the CWD column shows the repo.

> **Memory warning (mullet).** This starts **seven Claude Code processes** on mullet, a control-plane node. With `clear = true`, workers also restart at every task. If mullet is under memory pressure, close the tab when you're done (`Ctrl+w`), or trim roles for small jobs (see Step 6).

### Step 2: give the orchestrator a task

Type into the orchestrator pane as you would with any agent. Good requests give a **goal, an issue number and limits**. Examples for this repo:

| Kind of task | Example request |
|---|---|
| Upgrade | "Upgrade FreshRSS to 1.31.1 (see #130 for the previous upgrade). Check the release notes for breaking changes first." |
| Diagnosis | "The `freshrss` pipeline test fails with high consumer lag. Find out why. Don't change anything yet." |
| Fix from an issue | "Work issue #134. The manifests are in the jconlon/freshrss repo under `argo/manifests/kafka-connectors`." |
| Repo hygiene | "Find inline bash left in the justfile and port it to nushell `ops` commands, with docs." |
| New service | "Add an HTTPRoute and certificate for a new hostname foo.verticon.com pointing at service foo in namespace foo. Follow README 'Adding a New DNS Name'." |

For big or multi-day work, have the orchestrator keep a **tracking file** in `docs/plans/YYYY-MM-DD-<topic>.md` (not in `.dot-agent-deck/`, which gets cleaned up). Workers can be pointed at it, and the orchestrator can re-read it if its context is lost.

### Step 3: watch it work

Each hand-off shows up in two places:

- **On the worker's card:** `✉1 queued` until it picks up the task, then `✉ delivered`, then a working status. The task is saved as `.dot-agent-deck/worker-task-<role>.md`.
- **In the orchestrator's pane:** the report arrives as `<role> completed task <id>`, and is saved as `.dot-agent-deck/work-done-<role>.md`.

Navigating the tab (press `Ctrl+d` first if you're typing in a pane):

| Key | Action |
|---|---|
| `1`–`9` | Focus role card N and its pane (order follows the config; `1` is the orchestrator) |
| `Ctrl+z` | Zoom the focused pane to full screen; press again to return. The sidebar is hidden while zoomed. |
| `Ctrl+l` | Toggle the sidebar width |
| `Left` / `Right` | Previous / next tab |
| `Ctrl+PageDown` / `Ctrl+PageUp` | Switch tabs from anywhere, even while typing in a pane |

When the tab is in the background, its label takes the colour of its most urgent role: red for Error, magenta for Needs Input, green for Working, blue for Thinking.

If a worker doesn't report within 120 minutes, the orchestrator is told. Change that with `worker_response_timeout_minutes` at the top of the config file.

### Step 4: answer questions and approve the push

The orchestrator stops and asks you in two kinds of situation:

- **It's missing context**, for example which of two approaches you want. Answer in the orchestrator pane.
- **The push gate.** You'll get a summary like: *"release committed abc1234: bumps FreshRSS to 1.31.1 in `freshrss/helm/freshrss-values.yaml`. Affects ArgoCD app `freshrss`. After the push I'll wait for Synced/Healthy and run `just test-suite freshrss` and `kafka-connect`. Go?"*

  Check the commit with `git show HEAD`, then reply **"go"**, or say what to change. Nothing reaches the cluster until you do.

After phase 2, `release` reports the push, the ArgoCD sync result and the test results, and posts a comment on the issue. **Closing the issue is up to you.**

### Step 5: step in when needed

- **Redirect:** tell the orchestrator something like "skip the documenter for this" or "have the researcher check Loki first."
- **Talk to a worker directly:** press `Ctrl+d`, then its number, then `Enter` to type into its pane. Use this sparingly, for two reasons. The orchestrator won't know what you said unless you tell it. And text left unsent in a worker's input box holds up its next task: the card says `there may be an unsent draft`.
- **A worker is stuck at a permission prompt:** answer it in the worker's pane. The card shows `not yet taken: the agent may be waiting at a prompt`.
- **Stop everything:** `Ctrl+w` on the tab, then confirm. This stops every role. Committed work stays in git. If you stopped after phase 1, the commit is **local and not pushed**.

### Step 6: tune it

- **Drop a role** for a kind of task, for example `auditor` for doc-only work, by deleting its `[[orchestrations.roles]]` block. Fewer roles also means fewer processes on mullet.
- **Add a role mid-run:** add it to the file, then ask the orchestrator to run `dot-agent-deck pane spawn <role>`.
- **Change a worker's model or prompt:** edit its `command` or `prompt_template`. This applies at the next task. A prompt or command change may ask you to approve project commands again.
- **Change the orchestrator's prompt or a worker's description:** edit them, then close and reopen the tab, because the orchestrator only reads them at start.
- **Tighten a prompt** when a worker keeps doing something you don't want. That's the main way the setup improves over time.

---

## 4. Worked example: what a FreshRSS upgrade looks like

This mirrors the manual session of 2026-12-03 (#130, #134).

1. **You:** "Upgrade FreshRSS to the latest release; issue #130."
2. **orchestrator → researcher:** "Find the pinned tag in `freshrss/helm/freshrss-values.yaml`, the latest FreshRSS release and its breaking changes. Confirm the `-alpine` image tag exists."
   *researcher reports: pinned 1.30.4; latest 1.31.0; only break is PHP 8.2+, handled by the image.*
3. **orchestrator → coder:** "Bump the tag to 1.31.0 in `freshrss/helm/freshrss-values.yaml` (findings: …). Don't commit."
4. **orchestrator → reviewer + auditor** (one `delegate` with two `--to`): "Review/audit the diff in `freshrss/helm/freshrss-values.yaml`; context: …"
5. **orchestrator → release (phase 1):** "Commit with `chore: upgrade FreshRSS to 1.31.0`, `Refs #130`."
6. **Gate:** the orchestrator shows the summary and **stops**. You reply "go".
7. **orchestrator → release (phase 2):** push → `argocd app wait freshrss --sync --health` → `just test-suite freshrss`, `just test-suite kafka-connect` → comment on #130.
8. You close #130 when satisfied.

---

## 5. Upgrading from 0.32.0

What changed between the 0.32.0 running here and v0.51.7, as it affects this guide:

| Area | 0.32.0 (running) | v0.51.7 (this guide) |
|---|---|---|
| Workspace modes (`[[modes]]`) | Supported | **Removed** (#1199). Ignored, and `validate` warns about it. |
| `clear = true` | Not implemented; workers kept their sessions | Worker restarts before every task |
| Roles behind `devbox run` | No `agent` key | `agent = "claude"` recommended; `validate` warns without it |
| First start of an orchestration | Starts immediately | **Review project commands** approval |
| Mode chip | orchestration name | `Orch: <name>` |
| `.dot-agent-deck/` and git | Not handled | Added to `.git/info/exclude` automatically |
| Delivery | Text typed into the pane | Inbox with `✉` badges, acknowledgements and retries |
| Orchestrator after compaction or `/clear` | Nothing re-sent | Deck re-sends the role automatically (Claude Code) |

**How to upgrade.** You currently run a source build from `~/git/dot-agent-deck/target/release`. It's found only because `~/.local/bin` (which comes earlier on `PATH`) has no `dot-agent-deck`, just a `dot-agent-deck-old` (0.24.5). 0.32.0 has no `dot-agent-deck upgrade` command, and a fresh source build needs Rust 1.99.1, while mullet has 1.95.0. The simplest route is the release binary:

```bash
curl -fsSL -o ~/.local/bin/dot-agent-deck \
  https://github.com/vfarcic/dot-agent-deck/releases/latest/download/dot-agent-deck-linux-amd64
chmod +x ~/.local/bin/dot-agent-deck
# check it against the release's published checksum
curl -fsSL https://github.com/vfarcic/dot-agent-deck/releases/latest/download/checksums.txt | grep linux-amd64
sha256sum ~/.local/bin/dot-agent-deck          # the two hashes must match
~/.local/bin/dot-agent-deck --version          # expect 0.51.x
```

Upstream's stronger check, `gh attestation verify … --signer-workflow …`, needs a newer `gh` than the 2.50 in this environment.

Don't run `hooks refresh` while agents are still running on the old daemon; their hooks would then call a release the old daemon may not understand. Relaunching the TUI from the new copy refreshes the hooks itself.

Because `~/.local/bin` comes earlier on `PATH`, the new copy is picked up automatically; `which dot-agent-deck` should then show `~/.local/bin/dot-agent-deck`. The old 0.32.0 build stays in `target/release` as a fallback until you rebuild there. Upstream recommends a copy on `PATH` rather than running from `target/`, because agent hooks record the binary's path. Future upgrades can use `dot-agent-deck upgrade` or the TUI's upgrade notice.

Relaunch the TUI from your own shell (not `devbox shell`). If agents are still running on the old daemon, the TUI reports `Daemon version mismatch`. Press `S` to restart the daemon, which stops those agents, or keep the old daemon and upgrade later. Release binaries, Homebrew and Nix installs are also options; see `docs/installation.md`.

---

## 6. Things to know

| Topic | Detail |
|---|---|
| Push = deploy | Never let anyone skip the gate before phase 2. If you stopped between phases, the commit is local only. |
| Fresh worker per task | Every task must carry its full context, including on retries after review findings. |
| Seven processes on mullet | Close the tab when done; drop roles for small jobs. |
| Same session name for every role | Every launcher passes `--name ops-microk8s`, so all panes share that name in Claude Code's session list. Tell them apart by role card. |
| Approvals | Any change to a role's command, description or prompt brings up **Review project commands** before the next start or delegation. |
| Don't store notes in `.dot-agent-deck/` | Cleaned after 14 days. Use `docs/plans/`. |
| Commit wording | `Refs #N` only. `Fixes #N` auto-closes issues (this happened with #134). |

### Troubleshooting

| Symptom | Fix |
|---|---|
| `DOT_AGENT_DECK_PANE_ID environment variable not set` | `delegate`/`work-done` was run outside a pane the deck started. |
| "…is the `<role>` role, not this orchestration's orchestrator" | A worker tried to delegate. Only the `start = true` role can. |
| `delegate` says "reached no worker for role(s)" | Role name typo (case-sensitive), the pane was closed, or the role was added or renamed after start: `pane spawn <role>`, or restart the orchestration. |
| "…NOT sent: every worker it reached still owes a work-done" | The worker hasn't reported its last task. Wait, `delegate --supersede`, or `pane restart <role>`. |
| Role card reads **No agent** | The role uses a launcher without `agent = "claude"`. |
| Worker stops at an approval prompt every task | Its permissions don't allow writing files, `work-done` or `ack` by their full path. Allow them, or answer in its pane. |
| `✉N waiting…` on a card | The card says what's needed, usually "send it a prompt" or "clear the unsent draft". |
| Orchestrator missed a report | Read `.dot-agent-deck/work-done-<role>.md`. |
| Prompt change has no effect | Worker prompts apply at the next task. The orchestrator's prompt and worker descriptions need the orchestration restarted. Check spelling: unknown keys are ignored silently. |

### Quick reference

| Action | Keys / command |
|---|---|
| Start the deck | `cd ~/git/ops-microk8s && dot-agent-deck` |
| New orchestration tab | `Ctrl+n` → pick repo → Mode = `Orch: ops-flow` → `Enter` → approve with `a` |
| Command mode | `Ctrl+d` |
| Focus role N / zoom it | `Ctrl+d`, `1`–`9` / `Ctrl+z` |
| Type into the selected pane | `Enter` (back out with `Ctrl+d`) |
| Next / previous tab | `Ctrl+PageDown` / `Ctrl+PageUp` |
| Close the orchestration (all roles) | `Ctrl+w`, then confirm |
| Check the config | `dot-agent-deck validate` |
| See every role's status | `dot-agent-deck daemon status` |
