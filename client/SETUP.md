# Warrant — Project Setup Guide

## Quick Start (local-first, no server)

```bash
# Add warrant to your PATH
export PATH="/path/to/warrant/client/bin:$PATH"

# Initialize in your project
cd your-project
warrant init PRJ

# Install git hooks (enforces task IDs in commit messages)
install-hooks

# Create your first task
warrant task create "First task" --intent "Why it matters" --priority high
```

That's it. Tasks live in `.warrant/tasks/` as markdown files. Git history is the audit trail.

## Prerequisites

- `bash` 4+ (for associative arrays in `release-notes`)
- `git`
- `jq` (optional, only needed for server features)

## Configuration

Warrant reads from `.warrant/config.yaml` (or `backlog/config.yml` in backlog mode):

```yaml
# .warrant/config.yaml
prefix: PRJ
tasks_dir: .warrant/tasks
protected_branch: main

# Optional fail-closed command. `warrant merge` runs it against the assembled
# merge tree before committing, and the pre-push hook reruns it for protected
# branch pushes.
required_gate: ./scripts/ci-required.sh

# Server (optional — enables ID allocation, CAS, leases, hash chain)
# server:
#   url: http://localhost:8090
#   org: myorg
#   project: myproject
#   token_env: WARRANT_TOKEN
```

### Backlog mode

For projects using [Backlog.md](https://github.com/MrLesk/Backlog.md):

```bash
warrant init --backlog PRJ
```

This creates `backlog/config.yml` with title-based filenames and a completed directory. When the `backlog` CLI is installed, warrant delegates task operations to it automatically.

## Git Hooks

```bash
install-hooks
```

Installs:
- **commit-msg** — ensures every commit starts with a task ID (`PRJ-42: ...`)
- **pre-push** — warns if commits don't reference a task
- **post-push** — records commits to the compliance hash chain (requires server)

To skip for a specific commit (rare — merge commits, initial commit):

```bash
git commit --no-verify -m "Merge branch 'main'"
```

## Daily Workflow

### Create a task

```bash
warrant task create "Fix token refresh" \
  --intent "Users get 401 on long sessions" \
  --priority high \
  --labels bug,auth
# > Created .warrant/tasks/PRJ-1.md
```

### Start work (creates branch automatically)

```bash
warrant task start PRJ-1
# > Created branch: task/PRJ-1-fix-token-refresh
# > PRJ-1: open > in_progress
```

### Commit with task ID

```bash
git commit -m "PRJ-1: fix token refresh logic"
# The commit-msg hook verifies the task ID
```

### Complete the task

```bash
warrant task review PRJ-1   # in_progress > in_review
warrant task done PRJ-1     # in_review > done
```

### Check trace

```bash
warrant trace PRJ-1
```

### Generate release notes

```bash
warrant release-notes                          # since latest tag
warrant release-notes --since v0.1.0           # since specific tag
warrant release-notes -o RELEASE.md            # write to file
```

## The Work Queue (requires server)

One queue for the fleet: which tasks are open, in what order, and who holds
each. The server keeps the order and the claim (backlog-server, CL-9); the
open tasks come from the committed task files in every repository.

### Find and take the next task

```bash
warrant next                 # the top tasks this environment may pick
warrant next --repo R        # only repository R
warrant next --claim         # take the top task of this repository and start it
warrant queue                # the whole queue, with holders
warrant task list --all-repos --repo R
```

Order: Erik's next list, then priority (high, medium, low, unknown), then age.
`warrant next` lists a task only when it is `open`, nobody holds it, and the
ownership map says this environment may work on its project: an active
project the environment owns, on a host it runs on. Projects reached as
`ssh-owner` need `--include-ssh`. The environment is `GDS_AGENT_ID`.

Without an ownership map for the session, the scope is the current
repository. An ownership copy older than one hour that cannot be refreshed
still displays and blocks picking. Nothing is claimed from a stale task list.

### The claim

`warrant task start` takes a lease on the server before it touches the task
file or creates the branch. `review`, `done`, `block` and `warrant merge`
release it. The lease owner is the session's Post address
(`gds-post whoami`), or `user@host` where Post is absent. The lease is keyed
by the repository name and the task id, and records the commit the task was
read at.

- Held by another session: `task start` stops and names the holder.
- Server not reached, or no token: `task start` says that no lease was taken
  and stops. `--unleased` continues without one, visibly.
- A lease that has run past its time still blocks other sessions. Its owner
  comes back to it (`warrant lease renew ID`) or releases it. Someone else
  removes it only with a recorded reason:
  `warrant lease clear ID --kind reconciled|override --reason TEXT`.
- A claim is a coordination mark. It grants no approval to merge or deploy.

```bash
warrant lease status          # this repository's leases
warrant lease list            # every lease
warrant lease renew --mine    # renew all leases of this session (for hooks)
warrant lease release --mine
```

The default lease lasts 8 hours. Commands that touch a held task renew it.
After a claim or a release the client sets or clears the Post doing line
(`gds-post doing`), best effort.

### The next list

```bash
warrant queue next                      # show it
warrant queue next add W-12 --first     # this repository's W-12 goes first
warrant queue next add W-12 --repo warrant
warrant queue next remove W-12
warrant queue next clear
```

Each change replaces the list with a version check. If someone else changed
it in between, nothing is written and the command says so.

### Check a repository against the ownership map

```bash
warrant doctor
```

Prints the project's owner, whether this environment may pick its tasks, and
any drift between the repository's prefix or server and the map.

## Server Setup (optional)

Only needed for ID allocation, status CAS, leases, or the compliance hash chain.

### Get credentials

Create a `.warrant/.env` file (gitignored):

```bash
WARRANT_URL=https://ledger.example.com
WARRANT_ORG=acme
WARRANT_PROJECT=backend
WARRANT_TOKEN=cl_xxxx
```

Or set `token_env` in config.yaml to read the token from an environment variable.

### First-time setup

```bash
./bin/warrant-setup
```

Creates org, project, and user on the server.

### Hash chain commands (require server)

```bash
warrant record              # record recent commits to compliance hash chain
warrant verify              # verify repo integrity against server chain
```

## CI Integration

### GitHub Actions

```bash
warrant setup-github
```

Copies `ci/warrant-check.yml` to `.github/workflows/warrant.yml`. This validates commit messages contain task IDs on every PR.

Add `WARRANT_TOKEN` as a repository secret if using server features.

## Troubleshooting

### "No tasks directory found"

Run `warrant init PREFIX` in your project root.

### Hook rejects commit

The commit message must start with a task ID: `PRJ-NNN: description`

Bypass with `git commit --no-verify` for exceptional cases (merge commits, initial commit).

### "Task not found"

Check that the task file exists in `.warrant/tasks/` (or `backlog/tasks/` in backlog mode). If using server mode, verify `WARRANT_ORG` and `WARRANT_PROJECT` are correct.
