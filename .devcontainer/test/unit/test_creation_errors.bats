#!/usr/bin/env bats
# On Orbital, verifyContainerCreation must report what went wrong during post-create.sh.
# It used to collect nothing there and always say "No errors detected".

setup() {
  export TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" REPO="$TEST_DIR/repo"
  mkdir -p "$HOME" "$REPO/.devcontainer/util" "$REPO/.devcontainer/test"
  cp "$BATS_TEST_DIRNAME"/../../util/*.sh "$REPO/.devcontainer/util/"
  echo '# stub' > "$REPO/.devcontainer/test/test_functions.sh"
  echo '# stub' > "$REPO/.devcontainer/util/my_functions.sh"
  cat > "$REPO/.devcontainer/post-create.sh" <<'S'
#!/bin/bash
source .devcontainer/util/functions.sh
[ -n "$FAIL" ] && printError "image build failed"
bash .devcontainer/child-post-create.sh
verifyContainerCreation
S
  cat > "$REPO/.devcontainer/child-post-create.sh" <<'S'
#!/bin/bash
source .devcontainer/util/functions.sh
[ -n "$FAIL" ] && printError "child step failed"
true
S
  cd "$REPO"
  unset CODESPACES REMOTE_CONTAINERS GITHUB_WORKFLOW GITHUB_STEP_SUMMARY CREATION_ERROR_LOG REPO_PATH FRAMEWORK_CACHE INSTANTIATION_TYPE
  export ORBITAL_ENVIRONMENT=true
}

teardown() { rm -rf "$TEST_DIR"; }

@test "orbital: a printError during post-create is counted and named, a child script's too" {
  FAIL=1 run bash .devcontainer/post-create.sh
  [[ "$output" == *"2 issues detected"* ]]
  [[ "$output" == *"image build failed"* ]]
  [[ "$output" == *"child step failed"* ]]
  [[ "$output" != *"No errors detected"* ]]
}

@test "orbital: a clean setup still says no errors" {
  FAIL= run bash .devcontainer/post-create.sh
  [[ "$output" == *"No errors detected"* ]]
}

@test "orbital: the next setup starts from an empty record" {
  FAIL=1 run bash .devcontainer/post-create.sh
  FAIL= run bash .devcontainer/post-create.sh
  [[ "$output" == *"No errors detected"* ]]
}

@test "orbital: a learner's terminal reads the record and does not add to it" {
  FAIL=1 run bash .devcontainer/post-create.sh
  run bash -c 'source .devcontainer/util/functions.sh; printError "learner typo"; verifyContainerCreation'
  [[ "$output" == *"2 issues detected"* ]]
}

@test "not orbital: nothing is recorded" {
  unset ORBITAL_ENVIRONMENT
  FAIL=1 run bash .devcontainer/post-create.sh
  [ ! -e "$HOME/.cache/dt-framework/creation-errors.log" ]
}
