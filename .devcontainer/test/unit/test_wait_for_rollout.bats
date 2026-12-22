#!/usr/bin/env bats
# waitForRollout: one budget for "the workload exists" and "its rollout is done",
# and an error that says what really happened.

setup() {
  export REPO_PATH="$BATS_TEST_TMPDIR" STATE="$BATS_TEST_TMPDIR/calls"
  : > "$STATE"
  # Only the function under test, with plain printers.
  eval "$(sed -n '/^waitForRollout() {$/,/^}$/p' "$BATS_TEST_DIRNAME/../../util/functions.sh")"
  printInfo() { echo "INFO $*"; }
  printError() { echo "ERROR $*"; }
}

@test "waitForRollout: ready at once" {
  kubectl() { return 0; }
  run waitForRollout ns deployment/x 5
  [ "$status" -eq 0 ]
  [[ "$output" =~ "deployment/x in ns is ready after "[0-9]+s ]]
}

@test "waitForRollout: a workload that appears late is waited for, not failed" {
  kubectl() {
    [ "$3" = get ] || return 0
    echo x >> "$STATE"
    [ "$(wc -l < "$STATE")" -ge 3 ] && return 0
    echo 'Error from server (NotFound): deployments.apps "x" not found' >&2; return 1
  }
  run waitForRollout ns deployment/x 10
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$STATE")" -eq 3 ]
  [[ "$output" != *ERROR* ]]
}

@test "waitForRollout: a workload that never appears fails at the budget, with the reason" {
  kubectl() { echo 'Error from server (NotFound): deployments.apps "x" not found' >&2; return 1; }
  SECONDS=0
  run waitForRollout ns deployment/x 2
  [ "$status" -eq 1 ]
  [ "$SECONDS" -ge 2 ]
  [[ "$output" == *"was not created"*"budget 2s"*"NotFound"* ]]
}

@test "waitForRollout: a real timeout fails with the elapsed time and kubectl's reason" {
  kubectl() {
    [ "$3" = rollout ] || return 0
    sleep 1; echo "error: timed out waiting for the condition" >&2; return 1
  }
  run waitForRollout ns deployment/x 1
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not ready (gave up after "*"budget 1s): error: timed out waiting for the condition"* ]]
}

@test "waitForRollout: time spent waiting for the workload comes off the rollout budget" {
  kubectl() {
    case "$3" in
      get) echo x >> "$STATE"; [ "$(wc -l < "$STATE")" -ge 3 ] ;;
      rollout) echo "ARGS $*" >> "$STATE.args" ;;
    esac
  }
  run waitForRollout ns deployment/x 10
  [ "$status" -eq 0 ]
  t=$(sed -n 's/.*--timeout=\([0-9]*\)s.*/\1/p' "$STATE.args")
  [ "$t" -le 8 ] && [ "$t" -ge 1 ]
}
