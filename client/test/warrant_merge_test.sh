#!/usr/bin/env bash
set -euo pipefail

WARRANT_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/bin/warrant"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf "$TEST_ROOT"' EXIT

fail() {
    echo "not ok - $*" >&2
    exit 1
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    [[ "$haystack" == *"$needle"* ]] || fail "expected output to contain: $needle"
}

new_fixture() {
    local name="$1"
    local repo="$TEST_ROOT/$name"

    mkdir -p "$repo/.warrant/tasks"
    git -C "$repo" init -q -b main
    git -C "$repo" config user.name "Warrant Test"
    git -C "$repo" config user.email "warrant-test@example.invalid"

    printf '%s\n' \
        'prefix: W' \
        'protected_branch: main' \
        > "$repo/.warrant/config.yaml"
    printf '%s\n' \
        '---' \
        'id: W-42' \
        'title: "Test merge safety"' \
        'status: in_progress' \
        'priority: high' \
        '---' \
        '' \
        '## Intent' \
        '' \
        'Exercise warrant merge.' \
        > "$repo/.warrant/tasks/W-42.md"
    echo "base" > "$repo/base.txt"
    git -C "$repo" add .warrant base.txt
    git -C "$repo" commit -q -m "W-1: initialize merge fixture"

    echo "$repo"
}

test_fresh_topic_merges() {
    local repo
    repo="$(new_fixture fresh)"

    git -C "$repo" checkout -q -b task/W-42-fresh
    echo "fresh feature" > "$repo/feature.txt"
    git -C "$repo" add feature.txt
    git -C "$repo" commit -q -m "W-42: add fresh feature"
    git -C "$repo" checkout -q main

    (
        cd "$repo"
        "$WARRANT_BIN" merge task/W-42-fresh >/dev/null
    ) || fail "fresh topic branch should merge"

    [[ -f "$repo/feature.txt" ]] || fail "fresh topic content was not merged"
    [[ "$(git -C "$repo" rev-list --parents -n 1 HEAD | awk '{print NF}')" -eq 3 ]] || \
        fail "fresh topic should produce a two-parent merge commit"
    echo "ok - fresh topic branch merges"
}

test_stale_topic_is_rejected_without_mutation() {
    local repo
    repo="$(new_fixture stale)"

    git -C "$repo" checkout -q -b task/W-42-stale
    echo "stale feature" > "$repo/feature.txt"
    git -C "$repo" add feature.txt
    git -C "$repo" commit -q -m "W-42: add stale feature"
    git -C "$repo" checkout -q main
    echo "integration moved" > "$repo/integration.txt"
    git -C "$repo" add integration.txt
    git -C "$repo" commit -q -m "W-99: advance integration branch"

    local head_before output status
    head_before="$(git -C "$repo" rev-parse HEAD)"
    set +e
    output="$(cd "$repo" && "$WARRANT_BIN" merge task/W-42-stale 2>&1)"
    status=$?
    set -e

    [[ "$status" -ne 0 ]] || fail "stale topic branch should be rejected"
    assert_contains "$output" "stale base"
    assert_contains "$output" "git rebase main"
    [[ "$(git -C "$repo" rev-parse HEAD)" == "$head_before" ]] || \
        fail "rejected merge changed protected branch HEAD"
    [[ ! -e "$repo/.git/MERGE_HEAD" ]] || fail "rejected merge left merge state behind"
    [[ -z "$(git -C "$repo" status --short)" ]] || fail "rejected merge dirtied the worktree"
    git -C "$repo" show-ref --verify --quiet refs/heads/task/W-42-stale || \
        fail "rejected merge deleted the topic branch"
    echo "ok - stale topic branch is rejected without mutation"
}

test_required_gate_passes_against_assembled_tree() {
    local repo
    repo="$(new_fixture gate-pass)"
    printf '%s\n' 'required_gate: ./required-gate.sh' >> "$repo/.warrant/config.yaml"
    printf '%s\n' '#!/usr/bin/env bash' 'test "$(cat feature.txt)" = "gated feature"' \
        > "$repo/required-gate.sh"
    chmod +x "$repo/required-gate.sh"
    git -C "$repo" add .warrant/config.yaml required-gate.sh
    git -C "$repo" commit -q -m "W-1: configure required gate"

    git -C "$repo" checkout -q -b task/W-42-gated
    echo "gated feature" > "$repo/feature.txt"
    git -C "$repo" add feature.txt
    git -C "$repo" commit -q -m "W-42: add gated feature"
    git -C "$repo" checkout -q main

    (cd "$repo" && "$WARRANT_BIN" merge task/W-42-gated >/dev/null) || \
        fail "passing repository gate should allow merge"
    [[ -f "$repo/feature.txt" ]] || fail "validated feature was not merged"
    echo "ok - required gate validates the assembled merge tree"
}

test_required_gate_failure_aborts_without_mutation() {
    local repo
    repo="$(new_fixture gate-fail)"
    printf '%s\n' 'required_gate: ./required-gate.sh' >> "$repo/.warrant/config.yaml"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 23' > "$repo/required-gate.sh"
    chmod +x "$repo/required-gate.sh"
    git -C "$repo" add .warrant/config.yaml required-gate.sh
    git -C "$repo" commit -q -m "W-1: configure failing gate"

    git -C "$repo" checkout -q -b task/W-42-rejected
    echo "must not land" > "$repo/feature.txt"
    git -C "$repo" add feature.txt
    git -C "$repo" commit -q -m "W-42: add rejected feature"
    git -C "$repo" checkout -q main

    local head_before output status
    head_before="$(git -C "$repo" rev-parse HEAD)"
    set +e
    output="$(cd "$repo" && "$WARRANT_BIN" merge task/W-42-rejected 2>&1)"
    status=$?
    set -e

    [[ "$status" -ne 0 ]] || fail "failing repository gate should reject merge"
    assert_contains "$output" "Required repository gate failed"
    [[ "$(git -C "$repo" rev-parse HEAD)" == "$head_before" ]] || \
        fail "failed gate changed protected branch HEAD"
    [[ ! -e "$repo/.git/MERGE_HEAD" ]] || fail "failed gate left merge state behind"
    [[ ! -e "$repo/feature.txt" ]] || fail "failed gate left topic content in worktree"
    [[ -z "$(git -C "$repo" status --short)" ]] || fail "failed gate dirtied worktree"
    echo "ok - failed required gate aborts without mutation"
}

test_fresh_topic_merges
test_stale_topic_is_rejected_without_mutation
test_required_gate_passes_against_assembled_tree
test_required_gate_failure_aborts_without_mutation
echo "4 tests passed"
