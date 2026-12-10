#!/usr/bin/env bash
# warrant init takes its server from flags, the environment or a defaults
# file, and task create refuses local numbering unless the repo opted in.
set -euo pipefail

WARRANT_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/bin/warrant"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

fail() {
    echo "not ok - $*" >&2
    exit 1
}

assert_contains() {
    [[ "$1" == *"$2"* ]] || fail "expected to contain: $2"
}

new_repo() {
    local repo="$TEST_ROOT/$1"
    mkdir -p "$repo"
    git -C "$repo" init -q -b main
    echo "$repo"
}

# A clean environment: no server defaults, no token, an empty config home.
run() {
    local dir="$1"; shift
    (cd "$dir" && env -u WARRANT_DEFAULT_URL -u WARRANT_DEFAULT_ORG -u WARRANT_URL \
        -u WARRANT_TOKEN XDG_CONFIG_HOME="$TEST_ROOT/xdg-empty" "$@")
}

# --help prints usage and creates nothing.
repo=$(new_repo help)
out=$(run "$repo" "$WARRANT_BIN" init --help)
assert_contains "$out" "Usage: warrant init"
[[ ! -e "$repo/.warrant" ]] || fail "init --help created .warrant"
echo "ok - init --help has no side effects"

# Without any server, init refuses and creates nothing.
repo=$(new_repo noserver)
if run "$repo" "$WARRANT_BIN" init ABC >/dev/null 2>"$TEST_ROOT/err"; then
    fail "init without a server succeeded"
fi
assert_contains "$(cat "$TEST_ROOT/err")" "no warrant server for ID allocation"
[[ ! -e "$repo/.warrant" ]] || fail "refused init still created .warrant"
echo "ok - init refuses without a server"

# Flags write a live server block, with the project named after the repo.
repo=$(new_repo My-Repo)
run "$repo" "$WARRANT_BIN" init abc --server http://ids.example --org acme >/dev/null
cfg=$(cat "$repo/.warrant/config.yaml")
assert_contains "$cfg" "prefix: ABC"
assert_contains "$cfg" $'\nserver:\n  url: http://ids.example\n  org: acme\n  project: my-repo\n  token_env: WARRANT_TOKEN'
echo "ok - init --server writes the server block"

# Environment defaults work the same way.
repo=$(new_repo envdefaults)
(cd "$repo" && env -u WARRANT_URL -u WARRANT_TOKEN XDG_CONFIG_HOME="$TEST_ROOT/xdg-empty" \
    WARRANT_DEFAULT_URL=http://env.example WARRANT_DEFAULT_ORG=envorg "$WARRANT_BIN" init EV >/dev/null)
assert_contains "$(cat "$repo/.warrant/config.yaml")" "  url: http://env.example"
echo "ok - init reads WARRANT_DEFAULT_URL and WARRANT_DEFAULT_ORG"

# So does the defaults file.
mkdir -p "$TEST_ROOT/xdg/warrant"
printf 'url=http://file.example\norg=fileorg\n' > "$TEST_ROOT/xdg/warrant/server"
repo=$(new_repo filedefaults)
(cd "$repo" && env -u WARRANT_DEFAULT_URL -u WARRANT_DEFAULT_ORG -u WARRANT_URL -u WARRANT_TOKEN \
    XDG_CONFIG_HOME="$TEST_ROOT/xdg" "$WARRANT_BIN" init FD >/dev/null)
cfg=$(cat "$repo/.warrant/config.yaml")
assert_contains "$cfg" "  url: http://file.example"
assert_contains "$cfg" "  org: fileorg"
echo "ok - init reads the defaults file"

# A server-configured repo without a token refuses to number locally.
if run "$repo" "$WARRANT_BIN" task create "x" >/dev/null 2>"$TEST_ROOT/err"; then
    fail "task create without a token succeeded"
fi
assert_contains "$(cat "$TEST_ROOT/err")" "Refusing to fall back to local numbering"
echo "ok - a server repo without a token does not number locally"

# --local opts in to local numbering, and task create then works offline.
repo=$(new_repo localrepo)
run "$repo" "$WARRANT_BIN" init LOC --local >/dev/null
assert_contains "$(cat "$repo/.warrant/config.yaml")" "local_ids: true"
out=$(run "$repo" "$WARRANT_BIN" task create "First" --intent "why")
assert_contains "$out" "LOC-1"
echo "ok - init --local numbers locally"

# An old config with neither a server nor local_ids refuses task create.
repo=$(new_repo legacy)
mkdir -p "$repo/.warrant/tasks"
printf 'prefix: OLD\ntasks_dir: .warrant/tasks\nprotected_branch: main\n' > "$repo/.warrant/config.yaml"
if run "$repo" "$WARRANT_BIN" task create "x" >/dev/null 2>"$TEST_ROOT/err"; then
    fail "task create in a serverless legacy repo succeeded"
fi
assert_contains "$(cat "$TEST_ROOT/err")" "no warrant server is configured for this repository"
[[ -z "$(ls -A "$repo/.warrant/tasks")" ]] || fail "a task file was written"
echo "ok - a legacy serverless repo refuses task create"
