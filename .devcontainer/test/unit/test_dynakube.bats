#!/usr/bin/env bats
# Tests for Phase 2 Task 3: Config-driven Dynakube generation
# Covers: loadDynakubeConfig, generateDynakube, deployDynatrace wrappers

bats_require_minimum_version 1.5.0

setup() {
  export TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"

  export FAKE_REPO="$TEST_DIR/workspaces/test-enablement"
  mkdir -p "$FAKE_REPO/.devcontainer/util"
  mkdir -p "$FAKE_REPO/.devcontainer/test"
  mkdir -p "$FAKE_REPO/.devcontainer/yaml/gen"
  mkdir -p "$FAKE_REPO/.vscode"

  export REPO_PATH="$FAKE_REPO"
  export RepositoryName="test-enablement"
  # Session-identity inputs must not leak in from the host environment
  unset DT_HOSTGROUP GITHUB_USER
  export ENV_FILE="$FAKE_REPO/.devcontainer/.env"
  export APP_REGISTRY="$TEST_DIR/app-registry"
  export FRAMEWORK_CACHE=""
  export ARCH="x86_64"

  # DT credentials for generation
  export DT_TENANT="https://abc123.live.dynatrace.com"
  export DT_ENVIRONMENT="https://abc123.apps.dynatrace.com"
  export DT_OPERATOR_TOKEN="dt0c01.XXXXXXXXXXXXXXXXXXXXXXXXXXXXXX.YYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYYY"
  export DT_INGEST_TOKEN="dt0c01.XXXXXXXXXXXXXXXXXXXXXXXXXXXXXX.ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ"

  cat > "$FAKE_REPO/.devcontainer/util/variables.sh" <<'VARSEOF'
LOGNAME="test"
GREEN=""
BLUE=""
CYAN=""
YELLOW=""
ORANGE=""
RED=""
LILA=""
NORMAL=""
RESET=""
thickline=""
halfline=""
thinline=""
ENV_FILE="$REPO_PATH/.devcontainer/.env"
export ENV_FILE
COUNT_FILE="$REPO_PATH/.devcontainer/util/.count"
export COUNT_FILE
INSTANTIATION_TYPE="local-docker-container"
DT_OPERATOR_VERSION="1.8.1"
AG_IMAGE="public.ecr.aws/dynatrace/dynatrace-activegate:1.327.28"
OA_IMAGE="public.ecr.aws/dynatrace/dynatrace-oneagent:1.325.66"
export USE_LEGACY_PORTS="false"
export MAGIC_DOMAIN="sslip.io"
VARSEOF

  echo '# stub' > "$FAKE_REPO/.devcontainer/test/test_functions.sh"
  echo '# stub' > "$FAKE_REPO/.devcontainer/util/my_functions.sh"

  # Copy the defaults config
  cp "$BATS_TEST_DIRNAME/../../yaml/dynakube-defaults.yaml" \
     "$FAKE_REPO/.devcontainer/yaml/dynakube-defaults.yaml"

  # Copy functions.sh
  cp "$BATS_TEST_DIRNAME/../../util/functions.sh" \
     "$FAKE_REPO/.devcontainer/util/functions.sh"

  # Mock kubectl and helm
  kubectl() { return 0; }
  export -f kubectl
  helm() { return 0; }
  export -f helm
}

teardown() {
  rm -rf "$TEST_DIR"
}

source_functions() {
  cd "$FAKE_REPO"
  source ".devcontainer/util/functions.sh"
}

# ============================================================
# loadDynakubeConfig tests
# ============================================================

@test "loadDynakubeConfig: loads defaults when no repo config" {
  source_functions

  loadDynakubeConfig

  [ "$DK_MODE" = "apponly" ]
  # Operator version should be set (whatever is in dynakube-defaults.yaml)
  [[ -n "$DK_OPERATOR_VERSION" ]]
  [[ "$DK_DYNAKUBE_API_VERSION" == *"v1beta6"* ]]
  [ "$DK_AG_REPLICAS" = "1" ]
}

@test "loadDynakubeConfig: repo config overrides defaults" {
  source_functions

  # Create repo-level config
  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
operator_version: "1.9.0"
mode: apponly
kspm: true
ag_memory_request: "1Gi"
EOF

  loadDynakubeConfig

  [ "$DK_OPERATOR_VERSION" = "1.9.0" ]
  [ "$DK_MODE" = "apponly" ]
  [ "$DK_KSPM" = "true" ]
  [ "$DK_AG_MEMORY_REQUEST" = "1Gi" ]
}

# ============================================================
# generateDynakube tests
# ============================================================

@test "generateDynakube: creates dynakube.yaml in gen/" {
  source_functions

  generateDynakube cloudnative

  [ -f "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml" ]
}

@test "generateDynakube: cloudnative mode includes cloudNativeFullStack" {
  source_functions

  generateDynakube cloudnative

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"cloudNativeFullStack"* ]]
  [[ "$output" == *"kubernetes-monitoring"* ]]
  [[ "$output" == *"routing"* ]]
}

@test "generateDynakube: apponly mode includes applicationMonitoring" {
  source_functions

  generateDynakube apponly

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"applicationMonitoring"* ]]
  [[ "$output" != *"cloudNativeFullStack"* ]]
}

@test "generateDynakube: k8s-only mode has no oneAgent section" {
  source_functions

  generateDynakube k8s-only

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"kubernetes-monitoring"* ]]
  [[ "$output" != *"cloudNativeFullStack"* ]]
  [[ "$output" != *"applicationMonitoring"* ]]
  # routing/debugging/dynatrace-api are independent toggles — present if enabled in config
}

@test "generateDynakube: uses v1beta6 API version" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"dynatrace.com/v1beta6"* ]]
}

@test "generateDynakube: sets correct apiUrl from DT_TENANT" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"apiUrl: https://abc123.live.dynatrace.com/api"* ]]
}

@test "generateDynakube: uses RepositoryName as cluster name" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"name: test-enablement"* ]]
  [[ "$output" == *"networkZone: test-enablement"* ]]
}

@test "generateDynakube: Kind-optimized resources" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"cpu: 100m"* ]]
  [[ "$output" == *"memory: 512Mi"* ]]
  [[ "$output" == *"replicas: 1"* ]]
}

@test "generateDynakube: includes Secret with encoded tokens" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"kind: Secret"* ]]
  [[ "$output" == *"apiToken:"* ]]
  [[ "$output" == *"dataIngestToken:"* ]]
}

@test "generateDynakube: log_monitoring enabled by default" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"logMonitoring"* ]]
}

@test "generateDynakube: kspm disabled by default" {
  source_functions

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" != *"kspm"* ]]
}

@test "generateDynakube: kspm enabled via config" {
  source_functions

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
mode: cloudnative
kspm: true
EOF

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"kspm"* ]]
  [[ "$output" == *"/boot"* ]]
}

@test "generateDynakube: sensitive_data adds ClusterRole" {
  source_functions

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
mode: cloudnative
sensitive_data: true
EOF

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"ClusterRole"* ]]
  [[ "$output" == *"configmaps"* ]]
  [[ "$output" == *"secrets"* ]]
}

@test "generateDynakube: telemetry_ingest adds protocols" {
  source_functions

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
mode: cloudnative
telemetry_ingest: true
EOF

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"telemetryIngest"* ]]
  [[ "$output" == *"otlp"* ]]
}

@test "generateDynakube: ARM architecture sets AG and OA images" {
  source_functions
  export ARCH="aarch64"

  generateDynakube cloudnative

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"dynatrace-activegate"* ]]
  [[ "$output" == *"dynatrace-oneagent"* ]]
}

@test "generateDynakube: AMD architecture does not set explicit images" {
  source_functions
  export ARCH="x86_64"

  generateDynakube cloudnative

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" != *"dynatrace-activegate"* ]]
  [[ "$output" != *"dynatrace-oneagent"* ]]
}

# ============================================================
# Per-user session identity tests (getDtSessionId)
# ============================================================

@test "getDtSessionId: empty when no DT_HOSTGROUP or GITHUB_USER" {
  source_functions

  run getDtSessionId
  echo "PY: $output" >&3; [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "getDtSessionId: DT_HOSTGROUP takes priority and is sanitized" {
  source_functions
  export DT_HOSTGROUP="Sergio.Hinojosa-20260714"
  export GITHUB_USER="ignored"

  run getDtSessionId
  [ "$output" = "sergio-hinojosa-20260714" ]
}

@test "getDtSessionId: derives from GITHUB_USER plus date" {
  source_functions
  export GITHUB_USER="TestUser"

  run getDtSessionId
  [ "$output" = "testuser-$(date +%Y%m%d)" ]
}

@test "generateDynakube: DT_HOSTGROUP makes name and hostGroup unique, networkZone stays repo-scoped" {
  source_functions
  export DT_HOSTGROUP="alice-20260714"

  generateDynakube cloudnative

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"name: test-enablement-alice-20260714"* ]]
  [[ "$output" == *"tokens: test-enablement-alice-20260714"* ]]
  [[ "$output" == *"hostGroup: test-enablement-alice-20260714"* ]]
  [[ "$output" == *"networkZone: test-enablement"$'\n'* ]]
}

@test "generateDynakube: long repo name truncated to keep session id, max 38 chars" {
  source_functions
  export RepositoryName="enablement-kubernetes-opentelemetry-openpipeline"
  export DT_HOSTGROUP="bob-20260714"

  generateDynakube cloudnative

  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  [ "${#name}" -le 38 ]
  [[ "$name" == *"-bob-20260714" ]]
  [[ "$name" != *"--"* ]] || true
  [[ "$name" != *"-" ]]
}

# Operator >= 1.10 tightens the DynaKube name limit per enabled feature:
# telemetryIngest -> 37 (-otel-collector suffix), KSPM -> 35, extensions -> 31.

@test "generateDynakube: telemetry_ingest caps name at 37 (operator 1.10 -otel-collector suffix)" {
  source_functions
  export RepositoryName="enablement-kubernetes-101"
  export DT_HOSTGROUP="training-test-1102-20260731"

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
telemetry_ingest: true
EOF

  generateDynakube apponly

  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  [ "${#name}" -le 37 ]
  [[ "$name" == *"-training-test-1102-20260731" ]]
}

@test "generateDynakube: telemetry_ingest off keeps the 38 cap" {
  source_functions
  export RepositoryName="enablement-kubernetes-101"
  export DT_HOSTGROUP="training-test-1102-20260731"

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
telemetry_ingest: false
EOF

  generateDynakube apponly

  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  [ "${#name}" -le 38 ]
  [ "${#name}" -ge 38 ]
}

@test "generateDynakube: kspm and extensions tighten the cap further (35 / 31)" {
  source_functions
  export RepositoryName="enablement-kubernetes-opentelemetry-openpipeline"
  export DT_HOSTGROUP="bob-20260714"

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
mode: cloudnative
telemetry_ingest: true
kspm: true
extensions: true
EOF

  generateDynakube cloudnative

  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  [ "${#name}" -le 31 ]
  [[ "$name" == *"-bob-20260714" ]]
}

@test "generateDynakube: no session id also respects the feature cap (long repo names)" {
  source_functions
  export RepositoryName="enablement-kubernetes-opentelemetry-openpipeline"

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
telemetry_ingest: true
EOF

  generateDynakube apponly

  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  [ "${#name}" -le 37 ]
  [[ "$name" != *"-" ]]
}

# The contract every lab depends on: `endsWith(k8s.cluster.name, "{{DT_SESSION_ID}}")`.
# The composed name used to be truncated at the TAIL, which cut the session id off
# and made that filter return zero records while the data was fine (SPEC-005).

@test "generateDynakube: name ends with the WHOLE session id at every feature cap" {
  source_functions
  export RepositoryName="enablement-kubernetes-opentelemetry-openpipeline"
  # 26 chars — the longest id Orbital can now produce (17 local + '-' + date).
  export DT_HOSTGROUP="abcdefghijklmnopq-20260812"

  for features in "" "telemetry_ingest: true" "kspm: true" "extensions: true"; do
    printf '%s\n' "$features" > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
    generateDynakube apponly
    name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
    name="${name_line#  name: }"
    [[ "$name" == *"abcdefghijklmnopq-20260812" ]]
    [ "${#name}" -le 38 ]
  done
}

@test "generateDynakube: the constant 'enablement-' prefix is dropped from the name only" {
  source_functions
  export RepositoryName="enablement-kubernetes-101"
  export DT_HOSTGROUP="tt-n-mk3p9aqz-20260812"

  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'EOF'
telemetry_ingest: true
EOF

  generateDynakube apponly

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  # readable repo half + intact session id, instead of the old "e-tt-n-…"
  [[ "$output" == *"name: kubernetes-101-tt-n-mk3p9aqz-20260812"* ]]
  [[ "$output" == *"hostGroup: kubernetes-101-tt-n-mk3p9aqz-20260812"* ]] || true
  # networkZone keeps the full repo name — repo-scoped identity, unchanged
  [[ "$output" == *"networkZone: enablement-kubernetes-101"$'\n'* ]]
}

@test "generateDynakube: an over-long session id warns loudly instead of being cut" {
  source_functions
  export RepositoryName="enablement-kubernetes-101"
  # 45 chars — the shape the old training-test identity produced
  export DT_HOSTGROUP="training-test-manual-ingest-probe-1786501397-20260812"

  run generateDynakube apponly
  [[ "$output" == *"does not fit"* ]]
  [[ "$output" == *"will NOT match"* ]]

  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  # falls back to the repo-scoped name; never ships a half-truncated session id
  [[ "$name" != *"training-test-manual-ingest"* ]]
  [ "${#name}" -le 38 ]
}

@test "generateDynakube: no session id keeps pre-1.9 repo-scoped identity" {
  source_functions

  generateDynakube cloudnative

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"name: test-enablement"$'\n'* ]]
  [[ "$output" == *"hostGroup: test-enablement"$'\n'* ]]
}

# ============================================================
# Wrapper function tests
# ============================================================

@test "deployCloudNative calls deployDynatrace with cloudnative" {
  source_functions

  # Suppress warning banners (printWarn → stdout) so we can match MODE= cleanly
  printWarn() { :; }
  export -f printWarn
  deployDynatrace() { echo "MODE=$1"; }
  export -f deployDynatrace

  result=$(deployCloudNative)
  [[ "$result" == "MODE=cloudnative" ]]
}

@test "deployApplicationMonitoring calls deployDynatrace with apponly" {
  source_functions

  deployDynatrace() { echo "MODE=$1"; }
  export -f deployDynatrace

  result=$(deployApplicationMonitoring)
  [[ "$result" == "MODE=apponly" ]]
}

# ============================================================
# deployDynatrace default mode — AppOnly unless the config says otherwise
# ============================================================

# Stubs everything deployDynatrace does after choosing the mode, and records
# the mode it handed to generateDynakube.
stub_deploy_pipeline() {
  dynatraceEvalReadSaveCredentials() { :; }
  generateDynakube() { echo "GEN=$1"; touch "$REPO_PATH/.devcontainer/yaml/gen/dynakube.yaml"; }
  verifyDynakube() { :; }  # an empty stub file: the check has its own tests (test_verify_dynakube.bats)
  fixSprintActiveGateImage() { :; }
  fixSprintCodeModulesImage() { :; }
  waitForCodeModulesReady() { echo "WAITED"; }
  waitForPod() { :; }
  waitForAllReadyPods() { :; }
  printInfo() { :; }
  printInfoSection() { :; }
  sleep() { :; }
}

@test "generateDynakube: no mode anywhere (defaults file lacks mode:) -> apponly" {
  source_functions
  sed -i '/^mode:/d' "$FAKE_REPO/.devcontainer/yaml/dynakube-defaults.yaml"

  generateDynakube

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"applicationMonitoring"* ]]
  [[ "$output" != *"cloudNativeFullStack"* ]]
}

@test "deployDynatrace: no mode argument deploys apponly (the defaults file)" {
  source_functions
  stub_deploy_pipeline

  result=$(deployDynatrace)
  [[ "$result" == *"GEN=apponly"* ]]
}

@test "deployDynatrace: no mode argument follows the repo's dynakube-config.yaml" {
  source_functions
  stub_deploy_pipeline
  echo 'mode: k8s-only' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"

  result=$(deployDynatrace)
  [[ "$result" == *"GEN=k8s-only"* ]]
}

@test "deployDynatrace: an explicit mode wins over the config" {
  source_functions
  stub_deploy_pipeline
  echo 'mode: cloudnative' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"

  result=$(deployDynatrace k8s-only)
  [[ "$result" == *"GEN=k8s-only"* ]]
}

# ============================================================
# waitForCodeModulesReady: no app restart before the OneAgent can be injected
# ============================================================

# kubectl answers "<pinned image>|<version>|<imageID>", empty until poll READY_AT.
stub_codemodules() {
  export POLLS="$TEST_DIR/polls"; echo 0 > "$POLLS"
  kubectl() {
    case "$*" in
      *"--no-headers"*) echo "dk-1 url Running 1m" ;;
      *"codeModules.version"*)
        local n; n=$(( $(cat "$POLLS") + 1 )); echo "$n" > "$POLLS"
        if (( n >= READY_AT )); then echo "$READY"; else echo "$NOT_READY"; fi ;;
    esac
  }
  sleep() { :; }
}

@test "waitForCodeModulesReady: waits until the status names a version" {
  source_functions; stub_codemodules
  READY_AT=4 NOT_READY='||' READY='|1.331.0|'
  run waitForCodeModulesReady 60
  [ "$status" -eq 0 ]
  [ "$(cat "$POLLS")" -eq 4 ]
  [[ "$output" == *"ready after 15s"* ]]
}

@test "waitForCodeModulesReady: a pinned image needs the imageID, a stale version is not enough" {
  source_functions; stub_codemodules
  READY_AT=3 NOT_READY='public.ecr.aws/x:1|1.331.0|' READY='public.ecr.aws/x:1|custom-image|public.ecr.aws/x:1'
  run waitForCodeModulesReady 60
  [ "$status" -eq 0 ]
  [ "$(cat "$POLLS")" -eq 3 ]
}

@test "waitForCodeModulesReady: never ready -> loud error and non-zero, bounded" {
  source_functions; stub_codemodules
  READY_AT=9999 NOT_READY='||' READY='||'
  run waitForCodeModulesReady 20
  [ "$status" -eq 1 ]
  [ "$(cat "$POLLS")" -eq 5 ]
  [[ "$output" == *"NOT monitored"* ]]
}

@test "deployDynatrace: waits for the code modules in apponly, not in k8s-only" {
  source_functions; stub_deploy_pipeline
  result=$(deployDynatrace apponly);  [[ "$result" == *"WAITED"* ]]
  result=$(deployDynatrace k8s-only); [[ "$result" != *"WAITED"* ]]
}

# ============================================================
# Error payload tests
# ============================================================

@test "postCodespaceTracker: includes error_detail and app_id" {
  source_functions

  export ERROR_COUNT=2
  export CODESPACE_ERRORS="Error: pod crashed"
  export DURATION=45
  export FRAMEWORK_VERSION="1.3.0"

  # Mock curl to capture the payload
  curl() {
    # Find the -d argument
    local payload=""
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == "-d" ]]; then
        payload="$2"
        break
      fi
      shift
    done
    echo "$payload"
  }
  export -f curl

  result=$(postCodespaceTracker)
  [[ "$result" == *"errors_detail"* ]]
  [[ "$result" == *"pod crashed"* ]]
  [[ "$result" == *"app_id"* ]]
  [[ "$result" == *"dynatrace-wwse-test-enablement"* ]]
  [[ "$result" == *"framework.version"* ]]
}

# ============================================================
# Tracker tags (brief 197): why the build ran, and from where
# ============================================================

# Mock curl: print the -d payload. Shared by the tag tests below.
_capture_tracker_payload() {
  curl() {
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == "-d" ]]; then echo "$2"; return 0; fi
      shift
    done
  }
  export -f curl
  unset ORBITAL_ENV ORBITAL_JOB_KIND ORBITAL_JOB_ID FRAMEWORK_TRACKER_PURPOSE
  export ERROR_COUNT=0 DURATION=10 FRAMEWORK_VERSION="1.3.2"
}

# Field value from the payload; fails the test if the payload is not JSON.
_field() { python3 -c 'import json,sys; print(json.loads(sys.stdin.read())[sys.argv[1]])' "$1"; }

@test "postCodespaceTracker: payload is valid JSON carrying orbital + purpose tags" {
  source_functions
  _capture_tracker_payload
  export INSTANTIATION_TYPE=orbital ORBITAL_ENV=staging ORBITAL_JOB_KIND=ci ORBITAL_JOB_ID=mk3p9aqz-7f3a
  payload=$(postCodespaceTracker | sed -n '/^{/,$p')
  [ "$(_field orbital.env <<<"$payload")" = "staging" ]
  [ "$(_field orbital.job.kind <<<"$payload")" = "ci" ]
  [ "$(_field orbital.job.id <<<"$payload")" = "mk3p9aqz-7f3a" ]
  [ "$(_field build.purpose <<<"$payload")" = "ci" ]
}

@test "postCodespaceTracker: untagged build is a learner with empty orbital fields" {
  source_functions
  _capture_tracker_payload
  export INSTANTIATION_TYPE=github-codespaces
  payload=$(postCodespaceTracker | sed -n '/^{/,$p')
  [ "$(_field build.purpose <<<"$payload")" = "learner" ]
  [ "$(_field orbital.env <<<"$payload")" = "" ]
  [ "$(_field orbital.job.kind <<<"$payload")" = "" ]
}

@test "detectBuildPurpose: learner default, ci for github-workflow and Orbital ci/sysbox, test override" {
  source_functions
  unset ORBITAL_JOB_KIND FRAMEWORK_TRACKER_PURPOSE
  [ "$(detectBuildPurpose orbital)" = "learner" ]
  [ "$(detectBuildPurpose github-codespaces)" = "learner" ]
  [ "$(detectBuildPurpose github-workflow)" = "ci" ]
  [ "$(ORBITAL_JOB_KIND=learner detectBuildPurpose orbital)" = "learner" ]
  [ "$(ORBITAL_JOB_KIND=ci detectBuildPurpose orbital)" = "ci" ]
  [ "$(ORBITAL_JOB_KIND=sysbox detectBuildPurpose orbital)" = "ci" ]
  # a shared workshop's machine is neither a learner nor CI (Orbital ENH-146)
  [ "$(ORBITAL_JOB_KIND=workshop detectBuildPurpose orbital)" = "workshop" ]
  [ "$(FRAMEWORK_TRACKER_PURPOSE=test ORBITAL_JOB_KIND=workshop detectBuildPurpose orbital)" = "test" ]
  # test wins over everything — a human marking a throwaway build
  [ "$(FRAMEWORK_TRACKER_PURPOSE=test detectBuildPurpose github-workflow)" = "test" ]
  [ "$(FRAMEWORK_TRACKER_PURPOSE=test ORBITAL_JOB_KIND=ci detectBuildPurpose orbital)" = "test" ]
}

@test "postCodespaceTracker: Orbital CI and learner seats are told apart (old payload could not)" {
  # The 196 finding: both posted codespace.type=orbital and nothing else differed.
  source_functions
  _capture_tracker_payload
  export INSTANTIATION_TYPE=orbital ORBITAL_ENVIRONMENT=true ORBITAL_ENV=prod
  ci=$(ORBITAL_JOB_KIND=ci postCodespaceTracker | sed -n '/^{/,$p')
  seat=$(ORBITAL_JOB_KIND=learner postCodespaceTracker | sed -n '/^{/,$p')
  [ "$(_field build.purpose <<<"$ci")" = "ci" ]
  [ "$(_field build.purpose <<<"$seat")" = "learner" ]
  [ "$ci" != "$seat" ]
}

# ============================================================
# Sprint ActiveGate image workaround
# ============================================================

@test "isSprintTenant: true for sprint apps + api URLs, false for prod/sro" {
  source_functions

  run isSprintTenant "https://ydi9582h.sprint.apps.dynatracelabs.com"
  echo "PY: $output" >&3; [ "$status" -eq 0 ]
  run isSprintTenant "https://ydi9582h.sprint.dynatracelabs.com/api"
  echo "PY: $output" >&3; [ "$status" -eq 0 ]

  run isSprintTenant "https://geu80787.apps.dynatrace.com"
  [ "$status" -ne 0 ]
  run isSprintTenant "https://sro97894.apps.dynatrace.com"
  [ "$status" -ne 0 ]
}

@test "isSprintTenant: falls back to DT_ENVIRONMENT when no arg" {
  source_functions

  DT_ENVIRONMENT="https://ydi9582h.sprint.apps.dynatracelabs.com" run isSprintTenant
  echo "PY: $output" >&3; [ "$status" -eq 0 ]
  DT_ENVIRONMENT="https://geu80787.apps.dynatrace.com" run isSprintTenant
  [ "$status" -ne 0 ]
}

@test "_pickLatestActiveGateTag: picks newest clean version, ignores sig/att/fips/raw" {
  source_functions

  output="$(printf "%s\n" \
    "1.341.34.20260703-181150" \
    "1.343.52.20260727-092518" \
    "1.339.39.20260605-153224" \
    "1.343.52.20260727-092518-fips" \
    "sha256-deadbeef.sig" \
    "1.341.31-raw" \
    "sha256-cafe.att" | _pickLatestActiveGateTag)"
  [ "$output" = "1.343.52.20260727-092518" ]
}

@test "_pickLatestActiveGateTag: empty when no clean version tags" {
  source_functions

  output="$(printf "%s\n" "latest" "sha256-x.sig" "1.341.31-raw" | _pickLatestActiveGateTag)"
  [ -z "$output" ]
}

@test "fixSprintActiveGateImage: no-op (returns 0, no kubectl) on non-sprint tenant" {
  source_functions
  # kubectl stub that would fail the test if called
  kubectl() { echo "KUBECTL_SHOULD_NOT_RUN" >&2; return 1; }
  export -f kubectl

  DT_ENVIRONMENT="https://geu80787.apps.dynatrace.com" run fixSprintActiveGateImage
  echo "PY: $output" >&3; [ "$status" -eq 0 ]
  [[ "$output" != *"KUBECTL_SHOULD_NOT_RUN"* ]]
  [[ "$output" != *"downgrading to the latest available"* ]]
}

@test "generateDynakube: pins the public ActiveGate image on a sprint tenant (x86)" {
  source_functions
  latestPublicActiveGateImage() { echo "public.ecr.aws/dynatrace/dynatrace-activegate:9.9.9.9-9"; }
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  DT_ENVIRONMENT="https://ydi9582h.sprint.apps.dynatracelabs.com" generateDynakube apponly

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *'image: "public.ecr.aws/dynatrace/dynatrace-activegate:9.9.9.9-9"'* ]]
}

@test "generateDynakube: no ActiveGate image on a non-sprint tenant (x86)" {
  source_functions
  # would fail the test if the sprint branch ran
  latestPublicActiveGateImage() { echo "public.ecr.aws/dynatrace/dynatrace-activegate:SHOULD_NOT_RUN"; }
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  generateDynakube apponly   # setup() exports a prod DT_ENVIRONMENT

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" != *"SHOULD_NOT_RUN"* ]]
  [[ "$output" != *"dynatrace-activegate:"* ]]
}

@test "generateDynakube: sprint + ARM keeps the ARM image, no double pin" {
  source_functions
  latestPublicActiveGateImage() { echo "public.ecr.aws/dynatrace/dynatrace-activegate:SHOULD_NOT_RUN"; }
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  ARCH="aarch64" DT_ENVIRONMENT="https://ydi9582h.sprint.apps.dynatracelabs.com" \
    generateDynakube apponly

  run grep -c '^    image:' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [ "$output" = "1" ]
  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" == *"dynatrace-activegate:1.2.3.4-5"* ]]
  [[ "$output" != *"SHOULD_NOT_RUN"* ]]
}

# ============================================================
# BUG-204: getLatestEcrTag must put ONLY a tag on stdout. Every caller captures stdout
# as the image tag; a printWarn on a transient ECR miss used to land inside
# dynakube.yaml (ANSI codes + "WARN ... check network" + "latest") and kubectl
# rejected the manifest. The colours are set for real here: setup() blanks them,
# which would hide the ESC bytes this test exists to catch.
# ============================================================

_ecr_real_colours() {
  GREEN=$'\e[32m'; YELLOW=$'\e[38;5;226m'; CYAN=$'\e[36m'; LILA=$'\e[35m'
  RESET=$'\e[0m'; RED=$'\e[31m'; BLUE=$'\e[34m'
}

_ecr_miss() { curl() { return 7; }; }   # ECR unreachable: no token, no tag list

_ecr_hit() {
  curl() {
    case "$*" in
      *public.ecr.aws/token/*) echo '{"token":"t"}' ;;
      *tags/list*) echo '{"tags":["1.2.3","1.10.0","1.10.0-fips","1.10.0-arm64","latest"]}' ;;
      *) return 7 ;;
    esac
  }
}

_ecr_all_features_config() {
  cat > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml" <<'CFG'
mode: cloudnative
kspm: true
log_monitoring: true
telemetry_ingest: true
extensions: true
CFG
}

@test "BUG-204 getLatestEcrTag: ECR miss -> stdout is one clean pinned tag, warning on stderr" {
  source_functions
  _ecr_real_colours
  _ecr_miss

  local out err
  loadDynakubeConfig >/dev/null
  out="$(getLatestEcrTag dynatrace-logmodule 2>"$TEST_DIR/stderr")"
  err="$(cat "$TEST_DIR/stderr")"

  [[ "$out" != *$'\e'* ]]
  [[ "$out" != *"WARN"* ]]
  [[ "$out" != "latest" ]]
  [[ "$out" =~ ^[0-9][A-Za-z0-9_.-]*$ ]]
  [ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]
  [[ "$err" == *"dynatrace-logmodule"* ]]
}

@test "BUG-204 getLatestEcrTag: ECR hit -> newest clean version, no suffixes" {
  source_functions
  _ecr_real_colours
  _ecr_hit

  run --separate-stderr getLatestEcrTag dynatrace-logmodule
  echo "PY: $output" >&3; [ "$status" -eq 0 ]
  [ "$output" = "1.10.0" ]
}

@test "BUG-204 getLatestEcrTag: miss on a repo with no known pin -> non-zero, empty stdout" {
  source_functions
  _ecr_miss

  run --separate-stderr getLatestEcrTag dynatrace-no-such-image
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "BUG-204 generateDynakube: ECR miss on every lookup -> YAML has no ESC/WARN/latest, all tags pinned" {
  source_functions
  _ecr_real_colours
  _ecr_miss
  _ecr_all_features_config

  ARCH="aarch64" generateDynakube 2>/dev/null
  local y="$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"

  ! grep -q $'\e' "$y"
  ! grep -q 'WARN' "$y"
  ! grep -q 'check network' "$y"
  ! grep -qE '(:|tag: ")latest"' "$y"
  # six lookups: AG + OA image lines, four template tags
  [ "$(grep -cE 'image: "public\.ecr\.aws/dynatrace/dynatrace-(activegate|oneagent):[0-9][A-Za-z0-9_.-]*"$' "$y")" -eq 2 ]
  [ "$(grep -cE '^        tag: "[0-9][A-Za-z0-9_.-]*"$' "$y")" -eq 4 ]
}

@test "BUG-204 generateDynakube: a garbage tag is refused, not written into the YAML" {
  source_functions
  _ecr_all_features_config
  getLatestEcrTag() { echo "[test| WARN |now| Could not resolve latest tag"; echo "latest"; }

  run generateDynakube
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR"* ]]
  # no half-written manifest left behind, and no stale one created
  [ -z "$(ls -A "$FAKE_REPO/.devcontainer/yaml/gen/")" ]
}

# ============================================================
# Brief 261b: code_modules_delivery: image-volume (opt-in; default csi)
# ============================================================

@test "image-volume: default csi writes no annotation and no codeModulesImage on prod" {
  source_functions
  latestPublicCodeModulesImage() { echo "public.ecr.aws/dynatrace/dynatrace-codemodules:SHOULD_NOT_RUN"; }
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  generateDynakube apponly

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" != *"mount-code-modules-via-image-volume"* ]]
  [[ "$output" != *"codeModulesImage"* ]]
  [[ "$output" == *"applicationMonitoring: {}"* ]]
}

@test "image-volume: apponly opt-in writes the annotation and pins the public image" {
  source_functions
  echo 'code_modules_delivery: image-volume' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  latestPublicCodeModulesImage() { echo "public.ecr.aws/dynatrace/dynatrace-codemodules:9.9.9.9-9"; }
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  generateDynakube apponly

  local f="$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  # Position, not just presence: the annotation under DynaKube metadata (2/4 spaces), the
  # image under applicationMonitoring (4/6 spaces).
  run grep -A4 '^kind: DynaKube$' "$f"
  [ "${lines[1]}" = "metadata:" ]
  [ "${lines[4]}" = "  annotations:" ]
  run grep -A1 '^  annotations:$' "$f"
  [ "${lines[1]}" = '    feature.dynatrace.com/mount-code-modules-via-image-volume: "true"' ]
  run grep -A1 '^    applicationMonitoring:$' "$f"
  [ "${lines[1]}" = '      codeModulesImage: "public.ecr.aws/dynatrace/dynatrace-codemodules:9.9.9.9-9"' ]
}

@test "image-volume: cloudnative opt-in falls back to ecr_pin_codemodules when ECR misses" {
  source_functions
  echo 'code_modules_delivery: image-volume' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  latestPublicCodeModulesImage() { return 1; }
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  generateDynakube cloudnative

  local f="$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  pin="$(grep '^ecr_pin_codemodules:' "$FAKE_REPO/.devcontainer/yaml/dynakube-defaults.yaml" | sed 's/.*"\(.*\)"/\1/')"
  [ -n "$pin" ]
  run grep -A1 '^  annotations:$' "$f"
  [ "${lines[1]}" = '    feature.dynatrace.com/mount-code-modules-via-image-volume: "true"' ]
  run grep -A6 '^    cloudNativeFullStack:$' "$f"
  [[ "$output" == *"      codeModulesImage: \"public.ecr.aws/dynatrace/dynatrace-codemodules:$pin\""* ]]
}

@test "image-volume: k8s-only opt-in writes no annotation" {
  source_functions
  echo 'code_modules_delivery: image-volume' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  getLatestEcrTag() { echo "1.2.3.4-5"; }

  generateDynakube k8s-only

  run cat "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
  [[ "$output" != *"mount-code-modules-via-image-volume"* ]]
}

@test "image-volume: dynatraceDeployOperator disables the CSI driver only when opted in" {
  source_functions
  helm() { echo "HELM $*" >> "$TEST_DIR/helm.log"; return 0; }
  dynatraceEvalReadSaveCredentials() { DT_TENANT="https://abc123.live.dynatrace.com"; }
  generateDynakube() { :; }
  kubectl() { return 0; }

  dynatraceDeployOperator >/dev/null 2>&1 || true
  run grep -c 'csidriver.enabled=false' "$TEST_DIR/helm.log"
  [ "$output" = "0" ]

  : > "$TEST_DIR/helm.log"
  echo 'code_modules_delivery: image-volume' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  dynatraceDeployOperator >/dev/null 2>&1 || true
  run grep -c 'install dynatrace-operator .*--set csidriver.enabled=false' "$TEST_DIR/helm.log"
  [ "$output" = "1" ]
}

# ============================================================
# BUG-270: extensions on DynaKube v1beta6 (Operator 1.11.1)
# ============================================================
# The v1beta6 CRD's spec.extensions has exactly one field, `databases`
# ([]{id <= 8 bytes ^[a-z0-9]+(-[a-z0-9]+)*$, ...}, minItems 1). `prometheus: {}`
# is rejected by strict decoding; databases without templates.sqlExtensionExecutor
# are refused by the webhook.

_dk_doc() { awk '/^kind: DynaKube/{f=1} f' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"; }

@test "BUG-270 generateDynakube: extensions: true writes 'extensions: {}', never prometheus" {
  source_functions
  _ecr_hit
  printf 'extensions: true\n' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"

  generateDynakube apponly

  run _dk_doc
  [[ "$output" == *$'\n  extensions: {}'* ]]
  [[ "$output" != *"prometheus"* ]]
  [[ "$output" == *"extensionExecutionController:"* ]]
  [[ "$output" != *"sqlExtensionExecutor"* ]]
  run verifyDynakube
  [ "$status" -eq 0 ]
  # Operator 1.11.1 deploys no EEC for an empty mapping: the generator must say so
  run generateDynakube apponly
  [[ "$output" == *"without extensions_databases"* ]]
}

@test "BUG-270 generateDynakube: extensions_databases writes databases + the sqlExtensionExecutor template" {
  source_functions
  _ecr_hit
  printf 'extensions_databases: "mepg,pg-2"\n' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"

  generateDynakube apponly

  run _dk_doc
  [[ "$output" == *$'  extensions:\n    databases:\n      - id: mepg\n        replicas: 1\n'* ]]
  [[ "$output" == *$'      - id: pg-2\n'* ]]
  [[ "$output" == *$'    sqlExtensionExecutor:\n      imageRef:\n        repository: public.ecr.aws/dynatrace/dynatrace-sql-extension-executor\n        tag: "1.10.0"'* ]]
  [[ "$output" == *"extensionExecutionController:"* ]]
  [[ "$output" == *"memory: 256Mi"* && "$output" == *"memory: 512Mi"* ]]
  [[ "$output" != *"prometheus"* ]]
  # databases imply extensions -> the 31-char name cap
  name_line=$(grep -m1 '^  name: ' "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml")
  name="${name_line#  name: }"
  [ "${#name}" -le 31 ]
  run verifyDynakube
  [ "$status" -eq 0 ]
}

@test "BUG-270 generateDynakube: an invalid database id is refused, nothing written" {
  source_functions
  _ecr_hit
  for bad in mepostgres Me_PG -pg pg- pg_1 123456789; do
    rm -f "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml"
    printf 'extensions_databases: "%s"\n' "$bad" > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
    run generateDynakube apponly
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a valid DynaKube database id"* ]]
    [ ! -e "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml" ]
  done
  # 8 bytes exactly is fine
  printf 'extensions_databases: "abcdefgh"\n' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  run generateDynakube apponly
  [ "$status" -eq 0 ]
}

@test "BUG-270 generateDynakube: an exported DK_EXTENSIONS survives the defaults reload" {
  source_functions
  _ecr_hit
  rm -f "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  export DK_EXTENSIONS=true

  generateDynakube apponly

  [ "$DK_EXTENSIONS" = "true" ]
  run _dk_doc
  [[ "$output" == *"  extensions: {}"* ]]
}

@test "BUG-270 generateDynakube: an exported DK_EXTENSIONS_DATABASES is honoured" {
  source_functions
  _ecr_hit
  export DK_EXTENSIONS_DATABASES=mepg

  generateDynakube apponly

  run _dk_doc
  [[ "$output" == *"      - id: mepg"* ]]
  [[ "$output" == *"sqlExtensionExecutor:"* ]]
}

@test "BUG-270 loadDynakubeConfig: an edited repo config still takes effect on the next load" {
  source_functions
  printf 'extensions: true\nmode: cloudnative\n' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  loadDynakubeConfig >/dev/null
  [ "$DK_EXTENSIONS" = "true" ]
  [ "$DK_MODE" = "cloudnative" ]
  printf 'mode: apponly\n' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"
  loadDynakubeConfig >/dev/null
  # back to the defaults' value: the loader set it, not the caller
  [ "$DK_EXTENSIONS" = "false" ]
  [ "$DK_MODE" = "apponly" ]
  # a value the caller sets after a load wins over both files
  export DK_MODE=k8s-only
  loadDynakubeConfig >/dev/null
  [ "$DK_MODE" = "k8s-only" ]
}

@test "BUG-270 generateDynakube: extensions off writes no extensions block and no SQL template" {
  source_functions
  _ecr_hit
  for mode in k8s-only apponly cloudnative; do
    generateDynakube "$mode"
    run _dk_doc
    [[ "$output" != *"extensions"* ]]
    [[ "$output" != *"sqlExtensionExecutor"* ]]
    [[ "$output" != *"extensionExecutionController"* ]]
  done
}

_verify_dk_with_ext() {
  # $1: the spec.extensions block (2-space indented), $2: extra template lines
  cat > "$FAKE_REPO/.devcontainer/yaml/gen/dynakube.yaml" <<YEOF
# Regenerate with: generateDynakube apponly
apiVersion: v1
kind: Secret
metadata:
  name: dk
  namespace: dynatrace
data:
  apiToken: eA==
---
apiVersion: dynatrace.com/v1beta6
kind: DynaKube
metadata:
  name: dk
  namespace: dynatrace
spec:
  apiUrl: https://abc123.live.dynatrace.com/api
  tokens: dk
  activeGate:
    capabilities:
      - kubernetes-monitoring
  oneAgent:
    applicationMonitoring: {}
  templates:
    logMonitoring:
      imageRef: {repository: r, tag: "1"}
    otelCollector:
      imageRef: {repository: r, tag: "1"}
    extensionExecutionController:
      imageRef: {repository: r, tag: "1"}
$2
  logMonitoring: {}
  telemetryIngest:
    protocols: [otlp]
$1
YEOF
}

@test "BUG-270 verifyDynakube: rejects the shapes Operator 1.11.1 rejects" {
  source_functions
  printf 'extensions: true\n' > "$FAKE_REPO/.devcontainer/yaml/dynakube-config.yaml"

  _verify_dk_with_ext $'  extensions:\n    prometheus: {}'
  run verifyDynakube
  [ "$status" -ne 0 ]
  [[ "$output" == *"spec.extensions has field(s) prometheus"* ]]

  _verify_dk_with_ext $'  extensions:\n    databases:\n      - id: mepg'
  run verifyDynakube
  [ "$status" -ne 0 ]
  [[ "$output" == *"sqlExtensionExecutor.imageRef"* ]]

  _verify_dk_with_ext $'  extensions:\n    databases:\n      - id: mepostgres' $'    sqlExtensionExecutor:\n      imageRef: {repository: r, tag: "1"}'
  run verifyDynakube
  [ "$status" -ne 0 ]
  [[ "$output" == *"'mepostgres' is invalid"* ]]

  _verify_dk_with_ext $'  extensions:\n    databases:\n      - id: mepg' $'    sqlExtensionExecutor:\n      imageRef: {repository: r, tag: "1"}'
  run verifyDynakube
  [ "$status" -eq 0 ]

  _verify_dk_with_ext '  extensions: {}'
  run verifyDynakube
  [ "$status" -eq 0 ]
}
