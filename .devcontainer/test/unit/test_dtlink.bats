#!/usr/bin/env bats
# dtLink — link buttons (brief 401). The app runs `dtLink --resolve <name>` in the learner's
# environment and opens the path it prints under the learner's tenant; in a terminal
# `dtLink <name>` prints the full URL. These tests pin the security contract on the shell
# side: only link_<identifier> is ever called, nothing else from the caller reaches a shell,
# and only a path on the tenant comes back. Every refusal table has a positive control, so
# each check is shown to be able to say yes as well as no.

bats_require_minimum_version 1.5.0

setup() {
  export TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  export FAKE_REPO="$TEST_DIR/workspaces/test-enablement"
  mkdir -p "$FAKE_REPO/.devcontainer/util" "$FAKE_REPO/.devcontainer/test"
  export REPO_PATH="$FAKE_REPO"
  export RepositoryName="test-enablement"
  export FRAMEWORK_CACHE=""
  export DT_ENVIRONMENT="https://abc12345.apps.dynatrace.com"
  cat > "$FAKE_REPO/.devcontainer/util/variables.sh" <<'VARSEOF'
GREEN=""; BLUE=""; CYAN=""; YELLOW=""; ORANGE=""; RED=""; LILA=""; NORMAL=""; RESET=""
thickline=""; halfline=""; thinline=""
ENV_FILE="$REPO_PATH/.devcontainer/.env"
INSTANTIATION_TYPE="local-docker-container"
VARSEOF
  echo '# stub' > "$FAKE_REPO/.devcontainer/test/test_functions.sh"
  # The training's own links, as a real my_functions.sh would define them.
  cat > "$FAKE_REPO/.devcontainer/util/my_functions.sh" <<'MYEOF'
link_dash()      { echo "/ui/apps/dynatrace.dashboards/dashboard/abc-123"; }
link_noisy()     { echo "Loading dtctl config..."; echo "/ui/apps/dynatrace.dashboards/dashboard/n1"; echo; }
link_notready()  { echo "Finish step 2 first." >&2; return 2; }
link_broken()    { echo "boom" >&2; return 3; }
link_empty()     { :; }
link_out()       { cat "$TEST_DIR/out"; }
link_args()      { echo "/ui/x/$#"; }
link_stdin()     { local l; read -r l; echo "/ui/stdin/${l:-none}"; }
notALink()       { echo "/ui/should-never-run"; touch "$TEST_DIR/notalink.ran"; }
MYEOF
  cp "$BATS_TEST_DIRNAME/../../util/functions.sh" "$FAKE_REPO/.devcontainer/util/functions.sh"
}

teardown() {
  rm -rf "$TEST_DIR"
}

source_functions() {
  cd "$FAKE_REPO"
  source ".devcontainer/util/variables.sh"
  source ".devcontainer/util/functions.sh" >/dev/null 2>&1
}

# ── the happy path, both modes ───────────────────────────────────────────────

@test "resolve: prints exactly one DTLINK line with the function's path" {
  source_functions
  run dtLink --resolve dash
  [ "$status" -eq 0 ]
  [ "$output" = "DTLINK:/ui/apps/dynatrace.dashboards/dashboard/abc-123" ]
}

@test "url mode: prefixes the tenant's apps origin" {
  source_functions
  run dtLink dash
  [ "$status" -eq 0 ]
  [ "$output" = "https://abc12345.apps.dynatrace.com/ui/apps/dynatrace.dashboards/dashboard/abc-123" ]
}

@test "url mode: a classic live URL and a path on DT_ENVIRONMENT become the apps origin" {
  source_functions
  DT_ENVIRONMENT="https://abc12345.live.dynatrace.com/some/path" run dtLink dash
  [ "$status" -eq 0 ]
  [ "$output" = "https://abc12345.apps.dynatrace.com/ui/apps/dynatrace.dashboards/dashboard/abc-123" ]
  DT_ENVIRONMENT="https://pvf2584h.sprint.dynatracelabs.com" run dtLink dash
  [ "$output" = "https://pvf2584h.sprint.apps.dynatracelabs.com/ui/apps/dynatrace.dashboards/dashboard/abc-123" ]
  DT_ENVIRONMENT="https://pvf2584h.sprint.apps.dynatracelabs.com/" run dtLink dash
  [ "$output" = "https://pvf2584h.sprint.apps.dynatracelabs.com/ui/apps/dynatrace.dashboards/dashboard/abc-123" ]
}

@test "url mode: no DT_ENVIRONMENT says so and still shows the path (exit 65)" {
  source_functions
  DT_ENVIRONMENT="" run dtLink dash
  [ "$status" -eq 65 ]
  [[ "$output" == *"DT_ENVIRONMENT is not set"* ]]
  [[ "$output" == *"/ui/apps/dynatrace.dashboards/dashboard/abc-123"* ]]
}

@test "resolve: noise before the path is ignored — the last non-empty line is the path" {
  source_functions
  run dtLink --resolve noisy
  [ "$status" -eq 0 ]
  [ "$output" = "DTLINK:/ui/apps/dynatrace.dashboards/dashboard/n1" ]
}

# ── P2: only link_<identifier> can be called ─────────────────────────────────

@test "P2: names that are not a plain identifier are refused (64) and nothing runs" {
  source_functions
  local bad
  for bad in 'a;b' 'a b' '$(touch x)' '`id`' 'a-b' '../x' 'x/y' '1abc' '_x' '' \
             "$(printf 'x\ny')" 'a|b' 'a&&b' "a'b" 'a"b' 'a*' \
             'a234567890123456789012345678901234567890123456789'; do
    run dtLink --resolve "$bad"
    [ "$status" -eq 64 ] || { echo "accepted: [$bad] status=$status"; return 1; }
    [[ "$output" != *DTLINK:* ]] || { echo "printed a link for [$bad]"; return 1; }
  done
  # positive control: the longest allowed name passes the name check (then: no such link)
  run -127 dtLink --resolve 'a23456789012345678901234567890123456789012345678'
  [ "$status" -eq 127 ]
}

@test "P2: only the link_ prefix is callable — another function of the same name is never run" {
  source_functions
  run -127 dtLink --resolve notALink
  [ "$status" -eq 127 ]
  [[ "$output" == *"no link 'notALink'"* ]]
  [ ! -e "$TEST_DIR/notalink.ran" ]
}

@test "P2: a missing link exits 127 with a message naming it" {
  source_functions
  run -127 dtLink --resolve nosuch
  [ "$status" -eq 127 ]
  [[ "$output" == *"no link 'nosuch' in this training"* ]]
}

# ── P3: no arguments, no stdin ───────────────────────────────────────────────

@test "P3: extra arguments are refused, the function gets none, and stdin is closed" {
  source_functions
  run dtLink --resolve args extra
  [ "$status" -eq 64 ]
  run dtLink --resolve args
  [ "$output" = "DTLINK:/ui/x/0" ]
  run bash -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null 2>&1; echo injected | dtLink --resolve stdin'
  [ "$output" = "DTLINK:/ui/stdin/none" ]
}

# ── exit codes passed through ────────────────────────────────────────────────

@test "not ready: exit 2 and the function's own reason on stderr, no DTLINK line" {
  source_functions
  run dtLink --resolve notready
  [ "$status" -eq 2 ]
  [[ "$output" == *"Finish step 2 first."* ]]
  [[ "$output" != *DTLINK:* ]]
}

@test "error: the function's exit code is passed through" {
  source_functions
  run dtLink --resolve broken
  [ "$status" -eq 3 ]
  [[ "$output" != *DTLINK:* ]]
}

@test "empty output is refused (65)" {
  source_functions
  run dtLink --resolve empty
  [ "$status" -eq 65 ]
  [[ "$output" != *DTLINK:* ]]
}

# ── P4: only a path on the tenant comes back ─────────────────────────────────

@test "P4: anything but a path on the tenant is refused (65), in both modes" {
  export LANG=C.UTF-8 LC_ALL=C.UTF-8   # a UTF-8 locale must not widen the byte ranges
  source_functions
  local bad
  local long="/$(printf 'a%.0s' $(seq 1 2048))"
  for bad in 'javascript:alert(1)' 'JavaScript:alert(1)' 'data:text/html,x' \
             'https://evil.example/x' '//evil.example/x' '/\evil.example' '/x\y' \
             '/%2F%2Fevil.example' '/%2fevil' '/%5Cevil' ' /x' '/x y' "$(printf '/x\ty')" \
             'ui/apps/x' '/x"onmouseover=1' '/x<script>' '/x`id`' "$long" \
             "$(printf '/caf\xc3\xa9')"; do
    printf '%s' "$bad" > "$TEST_DIR/out"
    run dtLink --resolve out
    [ "$status" -eq 65 ] || { echo "resolve accepted: [$bad]"; return 1; }
    [[ "$output" != *DTLINK:* ]] || { echo "resolve printed a link for [$bad]"; return 1; }
    run dtLink out
    [ "$status" -eq 65 ] || { echo "url mode accepted: [$bad]"; return 1; }
  done
  # positive controls: real tenant paths, query and fragment included, and the 2048 limit itself
  for good in '/ui/apps/dynatrace.dashboards/dashboard/abc-123' \
              '/ui/apps/dynatrace.notebooks/notebook/x?view=1#cell-2' \
              '/ui/apps/dynatrace.distributedtracing/explorer?traceId=4bf92f3577b34da6&tf=now-2h%3Bnow' \
              "${long:0:2048}"; do
    printf '%s' "$good" > "$TEST_DIR/out"
    run dtLink --resolve out
    [ "$status" -eq 0 ] || { echo "refused a good path: [$good]"; return 1; }
    [ "$output" = "DTLINK:$good" ]
  done
}

# ── the learner's shell ──────────────────────────────────────────────────────

@test "zsh: resolve, url mode, a refused name and a refused path all behave the same" {
  command -v zsh >/dev/null || skip "zsh not installed"
  run zsh -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null 2>&1
    dtLink --resolve noisy; echo "rc=$?"
    dtLink dash; echo "rc=$?"
    dtLink --resolve "a;b" 2>/dev/null; echo "rc=$?"
    printf "%s" "//evil.example" > "$TEST_DIR/out"; dtLink --resolve out 2>/dev/null; echo "rc=$?"
    printf "/caf\xc3\xa9" > "$TEST_DIR/out"; LANG=C.UTF-8 dtLink --resolve out 2>/dev/null; echo "rc=$?"
    command -v sed >/dev/null && echo "path-intact"'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "DTLINK:/ui/apps/dynatrace.dashboards/dashboard/n1" ]
  [ "${lines[1]}" = "rc=0" ]
  [ "${lines[2]}" = "https://abc12345.apps.dynatrace.com/ui/apps/dynatrace.dashboards/dashboard/abc-123" ]
  [ "${lines[3]}" = "rc=0" ]
  [ "${lines[4]}" = "rc=64" ]
  [ "${lines[5]}" = "rc=65" ]
  [ "${lines[6]}" = "rc=65" ]
  [ "${lines[7]}" = "path-intact" ]
}
