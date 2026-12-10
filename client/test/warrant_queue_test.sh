#!/usr/bin/env bash
# W-1347: warrant next, and leases in the task lifecycle, against a stand-in
# for backlog-server's work queue (fake_queue_server.py).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WARRANT_BIN="$(cd "$HERE/.." && pwd)/bin/warrant"
TEST_ROOT="$(mktemp -d)"
STATE="$TEST_ROOT/state"
PORT=$(( 20000 + RANDOM % 20000 ))
URL="http://127.0.0.1:${PORT}"
TOKEN="cl_testtoken"
SERVER_PID=""
cleanup() { [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$TEST_ROOT"; }
trap cleanup EXIT

fail() { echo "not ok - $*" >&2; exit 1; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "expected to contain: $2 -- got: $1"; }
refute_contains() { [[ "$1" != *"$2"* ]] || fail "expected not to contain: $2 -- got: $1"; }

start_server() {
    python3 -I "$HERE/fake_queue_server.py" "$PORT" "$STATE" &
    SERVER_PID=$!
    for _ in $(seq 1 50); do
        curl -s -o /dev/null "$URL/api/queue/org/next" && return 0
        sleep 0.1
    done
    fail "fake server did not start"
}
stop_server() { kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; SERVER_PID=""; }

task_file() {  # repo id status priority
    cat > "$1/.warrant/tasks/$2.md" <<TASK
---
id: $2
title: "Title of $2"
status: $3
priority: $4
---

## Intent

Test.
TASK
}

# Two clones of project "alpha" (two sessions), one of "beta".
make_repo() {  # dir remote-name prefix
    local repo="$TEST_ROOT/$1"
    mkdir -p "$repo/.warrant/tasks"
    git -C "$repo" init -q -b main
    git -C "$repo" config user.name Fixture
    git -C "$repo" config user.email fixture@example.invalid
    git -C "$repo" remote add nas "ssh://nas.invalid/volume1/git/$2.git"
    printf 'prefix: %s\ntasks_dir: .warrant/tasks\nprotected_branch: main\nserver:\n  url: %s\n  org: org\n  project: other-name\n  token_env: WARRANT_TOKEN\n' "$3" "$URL" > "$repo/.warrant/config.yaml"
}
commit_all() { git -C "$1" add -A; git -C "$1" commit -qm "fixture"; }

mkdir -p "$STATE" "$TEST_ROOT/empty-bin"
make_repo alpha-1 alpha A
task_file "$TEST_ROOT/alpha-1" A-1 open high
task_file "$TEST_ROOT/alpha-1" A-2 open medium
task_file "$TEST_ROOT/alpha-1" A-3 blocked high
task_file "$TEST_ROOT/alpha-1" A-4 open low
commit_all "$TEST_ROOT/alpha-1"
git clone -q "$TEST_ROOT/alpha-1" "$TEST_ROOT/alpha-2"
git -C "$TEST_ROOT/alpha-2" config user.name Fixture
git -C "$TEST_ROOT/alpha-2" config user.email fixture@example.invalid
git -C "$TEST_ROOT/alpha-2" remote add nas "ssh://nas.invalid/volume1/git/alpha.git"
REV=$(git -C "$TEST_ROOT/alpha-1" rev-parse HEAD)

cat > "$STATE/tasks.json" <<JSON
{"tasks": [
 {"repository": "alpha.git", "id": "A-1", "title": "Title of A-1", "status": "open", "priority": "high", "revision": "$REV"},
 {"repository": "alpha.git", "id": "A-2", "title": "Title of A-2", "status": "open", "priority": "medium", "revision": "$REV"},
 {"repository": "alpha.git", "id": "A-3", "title": "Title of A-3", "status": "blocked", "priority": "high", "revision": "$REV"},
 {"repository": "alpha.git", "id": "A-4", "title": "Title of A-4", "status": "open", "priority": "low", "revision": "$REV"},
 {"repository": "beta.git", "id": "B-1", "title": "Title of B-1", "status": "open", "priority": "high", "revision": "$REV"},
 {"repository": "gamma.git", "id": "G-1", "title": "Title of G-1", "status": "open", "priority": "high", "revision": "$REV"},
 {"repository": "delta.git", "id": "D-1", "title": "Title of D-1", "status": "open", "priority": "high", "revision": "$REV"},
 {"repository": "retired.git", "id": "R-1", "title": "Title of R-1", "status": "open", "priority": "high", "revision": "$REV"},
 {"repository": "pinned.git", "id": "P-1", "title": "Title of P-1", "status": "open", "priority": "high", "revision": "$REV"}
]}
JSON
# env-1 owns alpha and beta, reaches gamma as ssh-owner, only reads delta.
cat > "$STATE/ownership.json" <<JSON
{"schema": "ownership-map/v1", "revision": 7,
 "environments": {"env-1": {"agent_work": true}},
 "filter": {"environment": "env-1", "via": {"alpha": "owner", "beta": "owner", "gamma": "ssh-owner",
            "delta": "read-only", "retired": "owner", "pinned": "owner"}},
 "projects": {"alpha": {"status": "active", "hosts": []}, "beta": {"status": "active", "hosts": []},
              "gamma": {"status": "active", "hosts": []}, "delta": {"status": "active", "hosts": []},
              "retired": {"status": "retire-candidate", "hosts": []},
              "pinned": {"status": "active", "hosts": [{"host": "other-env"}]}}}
JSON

# No gds-post on PATH, a private cache and config home, a named owner.
run_as() {  # owner dir command...
    local owner="$1" dir="$2"; shift 2
    (cd "$dir" && env -u WARRANT_URL -u WARRANT_ORG -u WARRANT_PROJECT -u WARRANT_REPOSITORY \
        WARRANT_TOKEN="$TOKEN" WARRANT_OWNER="$owner" GDS_AGENT_ID=env-1 \
        WARRANT_CACHE_DIR="$TEST_ROOT/cache-$owner" XDG_CONFIG_HOME="$TEST_ROOT/xdg-empty" \
        WARRANT_QUEUE_TIMEOUT=3 "$@" 2>&1)
}
S1="env-1/claude-1"; S2="env-1/codex-2"
A1="$TEST_ROOT/alpha-1"; A2="$TEST_ROOT/alpha-2"

start_server

# --- warrant next: what this environment may pick ---------------------------
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" next -n 20)
assert_contains "$out" "A-1"; assert_contains "$out" "A-2"; assert_contains "$out" "B-1"
refute_contains "$out" "A-3"      # blocked
refute_contains "$out" "D-1"      # read-only
refute_contains "$out" "G-1"      # ssh-owner needs the flag
refute_contains "$out" "R-1"      # retire-candidate
refute_contains "$out" "P-1"      # host constraint not met
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" next -n 20 --include-ssh)
assert_contains "$out" "G-1"
echo "ok - next lists open, unheld tasks of owned active projects only"

# --- task start takes the lease before anything changes ---------------------
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" task start A-2)
assert_contains "$out" "Lease: alpha A-2 held by $S1"
assert_contains "$(run_as "$S1" "$A1" "$WARRANT_BIN" lease status A-2)" "active"
grep -q "\"revision\"" <<<"$(curl -s "$URL/api/leases/org")" || fail "no revision on the lease"
assert_contains "$(curl -s "$URL/api/leases/org")" "$REV"
echo "ok - task start takes the lease, keyed by repository name, with the revision"

before=$(git -C "$A2" status --porcelain; git -C "$A2" branch --show-current)
if out=$(run_as "$S2" "$A2" "$WARRANT_BIN" task start A-2); then fail "second owner started a held task"; fi
assert_contains "$out" "being worked on by $S1"
[[ "$before" == "$(git -C "$A2" status --porcelain; git -C "$A2" branch --show-current)" ]] || fail "refused start changed the checkout"
echo "ok - a held task is refused and the checkout is untouched"

# --- two sessions claiming at once get two different tasks ------------------
git -C "$A1" checkout -q main
run_as "$S1" "$A1" "$WARRANT_BIN" next --claim > "$TEST_ROOT/c1.out" &
P1=$!
run_as "$S2" "$A2" "$WARRANT_BIN" next --claim > "$TEST_ROOT/c2.out" &
P2=$!
wait $P1 || fail "first claim failed: $(cat "$TEST_ROOT/c1.out")"
wait $P2 || fail "second claim failed: $(cat "$TEST_ROOT/c2.out")"
T1=$(grep -oE 'Lease: alpha A-[0-9]+' "$TEST_ROOT/c1.out" | tail -1)
T2=$(grep -oE 'Lease: alpha A-[0-9]+' "$TEST_ROOT/c2.out" | tail -1)
[[ -n "$T1" && -n "$T2" && "$T1" != "$T2" ]] || fail "claims were '$T1' and '$T2'"
[[ "$(git -C "$A1" branch --show-current)" == task/A-* ]] || fail "claim did not start the task in session 1"
[[ "$(git -C "$A2" branch --show-current)" == task/A-* ]] || fail "claim did not start the task in session 2"
echo "ok - concurrent next --claim gives two sessions two different tasks"

# --- review, done and block release ------------------------------------------
ID1="${T1##* }"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" task review "$ID1")
assert_contains "$out" "Lease released: alpha $ID1"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" task block A-2)
assert_contains "$out" "Lease released: alpha A-2"
refute_contains "$(curl -s "$URL/api/leases/org")" "$S1"
echo "ok - review and block release the lease"

# --- an expired lease still blocks; clear is explicit ------------------------
git -C "$A1" checkout -q main
task_file "$A1" A-9 open high
run_as "$S1" "$A1" "$WARRANT_BIN" lease acquire A-9 "$S1" 1 >/dev/null
sleep 2
if out=$(run_as "$S2" "$A1" "$WARRANT_BIN" task start A-9); then fail "expired lease was taken over"; fi
assert_contains "$out" "expired lease of $S1"
if out=$(run_as "$S2" "$A1" "$WARRANT_BIN" lease clear A-9 --kind override); then fail "clear without a reason"; fi
out=$(run_as "$S2" "$A1" "$WARRANT_BIN" lease clear A-9 --kind override --reason "session gone, Erik said so")
assert_contains "$out" "Lease removed"
echo "ok - an expired lease is fenced until cleared with a kind and a reason"

# --- lease renew --mine, for session hooks -----------------------------------
run_as "$S1" "$A1" "$WARRANT_BIN" lease acquire A-9 >/dev/null
out=$(run_as "$S1" "$TEST_ROOT" "$WARRANT_BIN" lease renew --mine)
refute_contains "$out" "Lease renewed"       # outside a repo there is no server config
mkdir -p "$TEST_ROOT/xdg/warrant"; printf 'url=%s\norg=org\n' "$URL" > "$TEST_ROOT/xdg/warrant/server"
out=$(cd "$TEST_ROOT" && env WARRANT_TOKEN="$TOKEN" WARRANT_OWNER="$S1" XDG_CONFIG_HOME="$TEST_ROOT/xdg" "$WARRANT_BIN" lease renew --mine 2>&1)
assert_contains "$out" "Lease renewed: alpha A-9"
out=$(cd "$TEST_ROOT" && env WARRANT_TOKEN="$TOKEN" WARRANT_OWNER="$S1" XDG_CONFIG_HOME="$TEST_ROOT/xdg" "$WARRANT_BIN" lease release --mine 2>&1)
assert_contains "$out" "Lease released: alpha A-9"
echo "ok - renew --mine and release --mine work from the user config, outside a repository"

# --- the next list ------------------------------------------------------------
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" queue next add A-4 --first)
assert_contains "$out" "version 1"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" queue next add B-1 --repo beta.git)
assert_contains "$out" "version 2 (2 entries)"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" queue next)
assert_contains "$out" "1  alpha"; assert_contains "$out" "2  beta"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" queue show -n 1)
assert_contains "$out" "A-4"      # first on the next list leads, whatever its priority
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" task list --all-repos --repo alpha)
assert_contains "$out" "next"; assert_contains "$out" "A-3"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" queue next remove A-4)
assert_contains "$out" "version 3 (1 entries)"
echo "ok - the next list is edited with a version check and leads the order"

# --- stale input and stale ownership block picking ---------------------------
git -C "$A1" checkout -q main
python3 -I - "$STATE/tasks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["state"] = "stale"; d["age_seconds"] = 400
json.dump(d, open(sys.argv[1], "w"))
PY
if out=$(run_as "$S1" "$A1" "$WARRANT_BIN" next --claim); then fail "claimed from a stale list"; fi
assert_contains "$out" "stale"
python3 -I - "$STATE/tasks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["state"] = "fresh"
json.dump(d, open(sys.argv[1], "w"))
PY
echo "ok - nothing is claimed from a stale task list"

# --- no token ever in output; server down means no silent claim --------------
stop_server
task_file "$A1" A-10 open high
if out=$(run_as "$S1" "$A1" "$WARRANT_BIN" task start A-10); then fail "started without a lease"; fi
assert_contains "$out" "No lease was taken"
assert_contains "$out" "--unleased"
[[ "$(git -C "$A1" branch --show-current)" == main ]] || fail "refused start changed the branch"
out=$(run_as "$S1" "$A1" "$WARRANT_BIN" task start A-10 --unleased)
assert_contains "$out" "Continuing unleased"
[[ "$(git -C "$A1" branch --show-current)" == task/A-10-* ]] || fail "--unleased did not start the task"
echo "ok - an unreachable server refuses the start unless --unleased is given"

# The ownership copy is old and cannot be refreshed: display only.
git -C "$A1" checkout -q main
echo $(( $(date +%s) - 7200 )) > "$TEST_ROOT/cache-$S1/ownership-env-1.checked"
if out=$(run_as "$S1" "$A1" "$WARRANT_BIN" next --claim); then fail "claimed with a stale ownership map and no server"; fi
echo "ok - with the server away nothing is picked"

all_output=$(cat "$TEST_ROOT"/*.out; echo "$out")
refute_contains "$all_output" "$TOKEN"
grep -q "POST /api/leases/acquire True" "$STATE/requests.log" || fail "lease calls were not authorized"
echo "ok - the token reaches the server and no output"

echo "10 tests passed"
