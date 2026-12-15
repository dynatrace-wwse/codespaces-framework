#!/usr/bin/env bats
# Tests for checkTrainingVariables / _trainingVariablesDeclared / printTrainingVariablesError (brief 445)
#
# D4 (owner 2026-12-15): a missing required variable NEVER stops the start — it is an
# ERROR naming the variable and where to set it. Values are never printed.

setup() {
  export TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  export FAKE_REPO="$TEST_DIR/workspaces/test-enablement"
  mkdir -p "$FAKE_REPO/.devcontainer/util" "$FAKE_REPO/.devcontainer/test" "$FAKE_REPO/.devcontainer/yaml"
  export REPO_PATH="$FAKE_REPO"
  export FRAMEWORK_CACHE=""
  unset ORBITAL_JOB_ID CODESPACES CODESPACE_NAME WORKSHOP_DISPENSER_URL WORKSHOP_ROOM_PASSWORD WORKSHOP_OPTIONAL_X
  cat > "$FAKE_REPO/.devcontainer/util/variables.sh" <<'VARSEOF'
GREEN="" BLUE="" CYAN="" YELLOW="" ORANGE="" RED="" LILA="" NORMAL="" RESET=""
thickline="" halfline="" thinline=""
INSTANTIATION_TYPE="${INSTANTIATION_TYPE:-local-docker-container}"
VARSEOF
  echo '# stub' > "$FAKE_REPO/.devcontainer/test/test_functions.sh"
  echo '# stub' > "$FAKE_REPO/.devcontainer/util/my_functions.sh"
  cp "$BATS_TEST_DIRNAME/../../util/functions.sh" "$FAKE_REPO/.devcontainer/util/functions.sh"
  cp "$BATS_TEST_DIRNAME/../../util/greeting.sh" "$FAKE_REPO/.devcontainer/util/greeting.sh"
  cat > "$FAKE_REPO/.devcontainer/yaml/dt-tokens.yaml" <<'YEOF'
migrationStatus: pending
tokens:
  - name_suffix: operator
    env_var: DT_OPERATOR_TOKEN
    scopes:
      - entities.read
variables:
  - env_var: WORKSHOP_DISPENSER_URL   # plain
    source: assigned
    secret: false
    required: true
    description: Dispenser endpoint (advanced track).
  - env_var: "WORKSHOP_ROOM_PASSWORD"
    secret: true
    description: Room password.
  - env_var: WORKSHOP_OPTIONAL_X
    required: false
verification_tokens: []
YEOF
}

teardown() { rm -rf "$TEST_DIR"; }

source_functions() {
  cd "$FAKE_REPO"
  source .devcontainer/util/variables.sh
  source .devcontainer/util/functions.sh
}

@test "declared variables are read with their required flag (default true)" {
  source_functions
  run _trainingVariablesDeclared
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "WORKSHOP_DISPENSER_URL true" ]
  [ "${lines[1]}" = "WORKSHOP_ROOM_PASSWORD true" ]
  [ "${lines[2]}" = "WORKSHOP_OPTIONAL_X false" ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "no variables block → nothing declared, nothing reported" {
  source_functions
  sed -i '/^variables:/,/^verification_tokens/{/^verification_tokens/!d}' .devcontainer/yaml/dt-tokens.yaml
  run _trainingVariablesDeclared
  [ -z "$output" ]
  run checkTrainingVariables
  [ "$status" -eq 0 ]
  [[ "$output" != *ERROR* ]]
}

@test "missing required → ERROR naming it, start continues (exit 0), Orbital hint" {
  export ORBITAL_JOB_ID=job-1
  source_functions
  export WORKSHOP_DISPENSER_URL="https://canary.invalid/x"
  run checkTrainingVariables
  [ "$status" -eq 0 ]
  [[ "$output" == *"ERROR: training variable WORKSHOP_ROOM_PASSWORD is required but not set"* ]]
  [[ "$output" == *"Content Service → Trainings → Variables"* ]]
  [[ "$output" == *"WORKSHOP_OPTIONAL_X is not set (optional)"* ]]
  [[ "$output" == *"WORKSHOP_DISPENSER_URL is set"* ]]
  # The value is never printed.
  [[ "$output" != *"canary.invalid"* ]]
  [ "$(cat "$HOME/.cache/dt-framework/training-vars-missing")" = "WORKSHOP_ROOM_PASSWORD" ]
}

@test "Codespaces hint names Codespaces secrets" {
  export CODESPACES=true
  source_functions
  run checkTrainingVariables
  [[ "$output" == *"Codespaces secret for this repository"* ]]
  [[ "$output" != *"Content Service"* ]]
}

@test "all set → no ERROR and an empty state file" {
  source_functions
  export WORKSHOP_DISPENSER_URL=x WORKSHOP_ROOM_PASSWORD='p$#"q w' WORKSHOP_OPTIONAL_X=y
  run checkTrainingVariables
  [ "$status" -eq 0 ]
  [[ "$output" != *ERROR* ]]
  [[ "$output" != *'p$#'* ]]
  [ ! -s "$HOME/.cache/dt-framework/training-vars-missing" ]
}

@test "greeting shows the ERROR only while the value is still missing" {
  source_functions
  checkTrainingVariables >/dev/null
  source .devcontainer/util/greeting.sh >/dev/null 2>&1 <<<"" || true
  run printTrainingVariablesError
  [[ "$output" == *"ERROR: this training needs WORKSHOP_DISPENSER_URL WORKSHOP_ROOM_PASSWORD"* ]]
  export WORKSHOP_DISPENSER_URL=x WORKSHOP_ROOM_PASSWORD=y
  run printTrainingVariablesError
  [ -z "$output" ]
}

@test "variablesNeeded summary hint is environment-aware" {
  export ORBITAL_JOB_ID=job-1
  source_functions
  run variablesNeeded WORKSHOP_NOPE_X:true
  [ "$status" -eq 1 ]
  [[ "$output" == *"Content Service → Trainings → Variables"* ]]
}

@test "wiring: finalizePostCreation runs checkTrainingVariables" {
  source_functions
  verifyContainerCreation() { :; }
  postCodespaceTracker() { :; }
  run finalizePostCreation
  [ "$status" -eq 0 ]
  [[ "$output" == *"ERROR: training variable WORKSHOP_DISPENSER_URL is required but not set"* ]]
}
