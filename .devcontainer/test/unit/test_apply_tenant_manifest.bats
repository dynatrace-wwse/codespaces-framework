#!/usr/bin/env bats
# applyTenantManifest (brief 466): extension items of .devcontainer/tenant.yaml, with the seat's
# own token. curl is stubbed: every call is appended to $CALLS, answers come from $STATE.

setup() {
  export CALLS="$BATS_TEST_TMPDIR/calls" STATE="$BATS_TEST_TMPDIR/state"; : >"$CALLS"; rm -f "$STATE"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/curl" <<'STUB'
#!/usr/bin/env bash
method=GET; url=""
while [ $# -gt 0 ]; do case "$1" in -X) method="$2"; shift;; -H) shift;; http*) url="$1";; esac; shift; done
echo "$method ${url#https://t.example}" >>"$CALLS"
path="${url#https://t.example}"
if [ "$method" = POST ]; then
  if [ -n "${POST_CODE:-}" ]; then printf '{}\n%s' "$POST_CODE"; exit 0; fi
  echo installed >"$STATE"; printf '{}\n200'; exit 0
fi
if [ -f "$STATE" ] || [ -n "${PRESENT:-}" ]; then printf '{"items":[{"version":"1.2.6"}]}\n200'
else printf '{}\n%s' "${GET_CODE:-404}"; fi
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"; export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export DT_ENVIRONMENT=https://t.example DT_DTCTL_TOKEN=seat-secret-token
  printInfo() { echo "INFO $*"; }; printWarn() { echo "WARN $*"; }
  export REPO_PATH="$BATS_TEST_DIRNAME/../../.."
  cd "$REPO_PATH" && source .devcontainer/util/functions.sh >/dev/null 2>&1 || true
  printInfo() { echo "INFO $*"; }; printWarn() { echo "WARN $*"; }
  F="$BATS_TEST_TMPDIR/tenant.yaml"
  cat >"$F" <<'Y'
version: 1
items:
  - {id: aws-ext, type: extension, name: com.dynatrace.extension.da-aws, version: latest}
  - {id: assist, type: settings, schemaId: "service:x.y", value: {a: true}}
  - {id: pg, type: extension, name: com.dynatrace.extension.postgres, version: 3.3.2, mode: check}
Y
}

@test "no file: nothing happens" {
  run applyTenantManifest "$BATS_TEST_TMPDIR/none.yaml"
  [ "$status" -eq 0 ]; [ -z "$output" ]; [ ! -s "$CALLS" ]
}

@test "installs a missing extension, reads back, logs the undo; settings and check items are not its job" {
  run applyTenantManifest "$F"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tenant-setup aws-ext: OK: installed com.dynatrace.extension.da-aws 1.2.6; undo = DELETE"* ]]
  grep -qx 'POST /platform/extensions/v2/extensions/com.dynatrace.extension.da-aws' "$CALLS"
  ! grep -q postgres "$CALLS"; ! grep -q settings "$CALLS"
  [[ "$output" != *seat-secret-token* ]]
}

@test "present: nothing installed (idempotent)" {
  PRESENT=1 run applyTenantManifest "$F"
  [[ "$output" == *"OK: com.dynatrace.extension.da-aws present at 1.2.6"* ]]
  ! grep -q '^POST' "$CALLS"
}

@test "403 on install says so and points at the Hub, never fails the post-create" {
  POST_CODE=403 run applyTenantManifest "$F"
  [ "$status" -eq 0 ]; [[ "$output" == *"not applied: HTTP 403, needs extensions:definitions:write"* ]]
}

@test "a refused read of a different kind is a FAIL line, not a silent pass" {
  GET_CODE=500 run applyTenantManifest "$F"
  [[ "$output" == *"FAIL: could not read com.dynatrace.extension.da-aws (HTTP 500)"* ]]
}

@test "no seat token: says why, calls nothing" {
  DT_DTCTL_TOKEN="" run applyTenantManifest "$F"
  [[ "$output" == *"not applied: no DT_ENVIRONMENT / DT_DTCTL_TOKEN"* ]]; [ ! -s "$CALLS" ]
}
