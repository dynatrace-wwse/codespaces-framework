#!/usr/bin/env bats
# Tests for enableDtctl / disableDtctl / installDtui / installDtwiz / installMonaco / deployMonaco /
# undeployMonaco / verifySha256 (ENH-089, ENH-091).
#
# Nothing touches the network or a tenant: curl is a stub that serves release
# assets from a fixtures dir, and the "released" dtctl / monaco binaries are
# stub scripts that log their arguments. The release checksums are computed
# from those fixtures, so a one-byte change to an asset MUST be refused.
#
# Token values are sentinels; the tests grep every output and every file the
# functions write for them.

DTCTL_SENTINEL="dt0s16.SENTINELDTCTL.secretpart"
MONACO_SENTINEL="dt0s16.SENTINELMONACO.secretpart"

setup() {
  export TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  export XDG_DATA_HOME="$HOME/.local/share"
  mkdir -p "$HOME"
  unset DTCTL_SAFETY DTCTL_CONFIG DTCTL_VERSION DTUI_VERSION DTWIZ_VERSION MONACO_VERSION DTCTL_TOKEN_VAR MONACO_TOKEN_VAR DT_SESSION_ID GITHUB_USER

  export FAKE_REPO="$TEST_DIR/workspaces/test-enablement"
  mkdir -p "$FAKE_REPO/.devcontainer/util" "$FAKE_REPO/.devcontainer/test"
  export REPO_PATH="$FAKE_REPO"
  export RepositoryName="test-enablement"
  export FRAMEWORK_CACHE=""
  # The machine is whatever the uname stub says (_releaseArch reads uname -m only).
  export FAKE_UNAME_M="x86_64"

  cat > "$FAKE_REPO/.devcontainer/util/variables.sh" <<'VARSEOF'
LOGNAME="test"
GREEN="" BLUE="" CYAN="" YELLOW="" ORANGE="" RED="" LILA="" NORMAL="" RESET=""
thickline="" halfline="" thinline=""
ENV_FILE="$REPO_PATH/.devcontainer/.env"
export ENV_FILE
VARSEOF
  echo '# stub' > "$FAKE_REPO/.devcontainer/test/test_functions.sh"
  echo '# stub' > "$FAKE_REPO/.devcontainer/util/my_functions.sh"
  cp "$BATS_TEST_DIRNAME/../../util/functions.sh" "$FAKE_REPO/.devcontainer/util/functions.sh"

  export BIN="$TEST_DIR/bin" FIXTURES="$TEST_DIR/fixtures"
  export CURL_LOG="$TEST_DIR/curl.log" DTCTL_LOG="$TEST_DIR/dtctl.log" MONACO_LOG="$TEST_DIR/monaco.log"
  export INSTALL_DIR="$TEST_DIR/install"
  export DTCTL_INSTALL_DIR="$INSTALL_DIR" MONACO_INSTALL_DIR="$INSTALL_DIR" DTUI_INSTALL_DIR="$INSTALL_DIR" DTWIZ_INSTALL_DIR="$INSTALL_DIR"
  mkdir -p "$BIN" "$FIXTURES" "$INSTALL_DIR"
  # Only the stubs and the system tools: no real dtctl/monaco can leak in.
  export PATH="$INSTALL_DIR:$BIN:/usr/bin:/bin"

  make_curl_stub
  make_rum_fake
  make_uname_stub
  make_fixtures

  export DT_ENVIRONMENT="https://abc12345.apps.dynatrace.com"
  export DT_HOSTGROUP="Learner_Ab12"
  export DT_DTCTL_TOKEN="$DTCTL_SENTINEL"
  export DT_MONACO_TOKEN="$MONACO_SENTINEL"
}

teardown() {
  rm -rf "$TEST_DIR"
}

make_curl_stub() {
  cat > "$BIN/curl" <<'EOF'
#!/bin/bash
ARGS="$*"
ORIG=("$@")
out="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift; out="$1" ;;
    -w|--max-time|--connect-timeout) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
echo "$url" >> "$CURL_LOG"
[ -n "${CURL_ARGS_LOG:-}" ] && echo "$ARGS" >> "$CURL_ARGS_LOG"
# Tenant API calls (ENH-130 M5 RUM frontends) go to the fake platform.
case "$url" in "${DT_ENVIRONMENT%/}"/*) exec "$BIN/rumfake" "${ORIG[@]}" ;; esac
case "$url" in
  https://api.github.com/repos/*/releases/latest) echo '{"url": "x", "tag_name": "v9.9.9", "name": "v9.9.9"}'; exit 0 ;;
esac
f="$FIXTURES/$(basename "$url")"
[ -f "$f" ] || exit 22
if [ -n "$out" ]; then cp "$f" "$out"; else cat "$f"; fi
EOF
  chmod +x "$BIN/curl"
}

make_uname_stub() {
  cat > "$BIN/uname" <<'EOF'
#!/bin/bash
[ "$1" = "-m" ] && { echo "$FAKE_UNAME_M"; exit 0; }
exec /usr/bin/uname "$@"
EOF
  chmod +x "$BIN/uname"
}

# stub_set NAME=value — a control for the dtctl stub (see make_fixtures).
stub_set() {
  echo "$1" >> "$TEST_DIR/stub.env"
  export "$1"
}

make_fixtures() {
  local stage="$TEST_DIR/stage"
  mkdir -p "$stage"
  # The "released" dtctl: logs arguments, writes a config shaped like dtctl's.
  cat > "$stage/dtctl" <<'EOF'
#!/bin/bash
echo "dtctl $*" >> "$DTCTL_LOG"
cfg="${DTCTL_CONFIG:-$XDG_CONFIG_HOME/dtctl/config}"
mkdir -p "$(dirname "$cfg")"
[ -n "${DTCTL_STUB_FAIL:-}" ] && [ "$1 $2" = "config set-context" ] && exit 1
# A dtctl that writes the token from its ENVIRONMENT into the config on every
# config write (what env -u in enableDtctl must make impossible).
if [ -n "${DTCTL_STUB_WRITE_ENV:-}" ] && [ "$1" = "config" ] && [ -n "${DT_DTCTL_TOKEN:-}" ]; then
  [ ! -f "$cfg" ] || [ -w "$cfg" ] && echo "# from env: $DT_DTCTL_TOKEN" >> "$cfg"
fi
# Real dtctl 0.43 opens the config for writing on every `config` write and
# fails on a read-only file ("failed to write config file: permission denied").
if [ "$1" = "config" ] && [ "$2" != "current-context" ] && [ -f "$cfg" ] && [ ! -w "$cfg" ]; then
  echo "Error: failed to write config file: open $cfg: permission denied" >&2; exit 1
fi
if [ "$1 $2" = "config set-context" ]; then
  # Like real dtctl, setting an existing context updates it, not a second copy.
  grep -qxF "    - name: $3" "$cfg" 2>/dev/null && : > "$cfg"
  echo "    - name: $3" >> "$cfg"; shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      --environment) echo "        environment: $2" >> "$cfg" ;;
      --safety-level) echo "        safety-level: $2" >> "$cfg" ;;
    esac
    shift
  done
elif [ "$1 $2" = "config set-credentials" ]; then
  [ "$4" = "--token" ] && echo "      token: $5" >> "$cfg"
elif [ "$1 $2" = "config use-context" ]; then
  # Real dtctl 0.42 rewrites the config with every ${VAR} expanded here.
  [ -f "$cfg" ] && perl -pi -e 's/\$\{(\w+)\}/$ENV{$1}/g' "$cfg"
fi
exit 0
EOF
  # enableDtctl runs dtctl config writes with `env -i` (an allowlist), so the
  # stub cannot read its controls from the environment: it sources a file at a
  # fixed path instead. stub_set writes it; it never holds a token value.
  sed -i "2i . \"$TEST_DIR/stub.env\" 2>/dev/null" "$stage/dtctl"
  printf 'DTCTL_LOG=%q\nTEST_DIR=%q\n' "$DTCTL_LOG" "$TEST_DIR" > "$TEST_DIR/stub.env"
  chmod +x "$stage/dtctl"
  local a
  for a in amd64 arm64; do
    # A different mtime per arch: the two archives must not share a sha256,
    # or a test could not tell which arch's pin was checked.
    tar --mtime="@$([ "$a" = amd64 ] && echo 1000000000 || echo 1100000000)" \
      -czf "$FIXTURES/dtctl_9.9.9_linux_${a}.tar.gz" -C "$stage" dtctl
  done
  (cd "$FIXTURES" && sha256sum dtctl_9.9.9_linux_amd64.tar.gz dtctl_9.9.9_linux_arm64.tar.gz > checksums.txt)
  # The "released" dtui: like the real one, `--version` prints the version and
  # anything else would start the TUI (here: fails loudly), so a version probe
  # that used `dtui version` cannot pass. Its archive holds docs next to it.
  cat > "$stage/dtui" <<'EOF'
#!/bin/bash
[ "$1" = "--version" ] && { echo "dtui version 9.9.9"; exit 0; }
echo "Error: dtui is interactive-only (stub called with: $*)" >&2
exit 1
EOF
  chmod +x "$stage/dtui"
  echo "readme" > "$stage/README.md"
  for a in amd64 arm64; do
    tar --mtime="@$([ "$a" = amd64 ] && echo 1200000000 || echo 1300000000)" \
      -czf "$FIXTURES/dtui_9.9.9_linux_${a}.tar.gz" -C "$stage" dtui README.md
  done
  # dtctl and dtui both publish "checksums.txt"; the curl stub serves by
  # basename, so one file holds both tools' lines (each looks up its asset).
  (cd "$FIXTURES" && sha256sum dtui_9.9.9_linux_amd64.tar.gz dtui_9.9.9_linux_arm64.tar.gz >> checksums.txt)
  # The "released" dtwiz: like the real one, `version` prints
  # "dtwiz version: <v>" and --version is an unknown flag.
  cat > "$stage/dtwiz" <<'EOF'
#!/bin/bash
[ "$1" = "version" ] && { printf 'dtwiz version: 9.9.9\ncommit: abc1234\n'; exit 0; }
echo "Error: unknown flag: $1" >&2
exit 1
EOF
  chmod +x "$stage/dtwiz"
  for a in amd64 arm64; do
    tar --mtime="@$([ "$a" = amd64 ] && echo 1400000000 || echo 1500000000)" \
      -czf "$FIXTURES/dtwiz_9.9.9_linux_${a}.tar.gz" -C "$stage" dtwiz README.md
  done
  (cd "$FIXTURES" && sha256sum dtwiz_9.9.9_linux_amd64.tar.gz dtwiz_9.9.9_linux_arm64.tar.gz >> checksums.txt)

  # The "released" monaco: logs arguments + whether the token is present.
  cat > "$FIXTURES/monaco-linux-amd64" <<'EOF'
#!/bin/bash
echo "monaco $* | LEARNER_PREFIX=${LEARNER_PREFIX:-} | token-set=$([ -n "$DT_MONACO_TOKEN" ] && echo yes || echo no) | cwd=$PWD | key=${LEARNER_KEY:-} | rumf=${TODO_RUM_APP_ID_FRONTEND:-} | rum=${TODO_RUM_APP_ID:-}" >> "$MONACO_LOG"
if [ "$1 $2" = "generate deletefile" ]; then
  dir="" file="delete.yaml"
  while [ $# -gt 0 ]; do
    case "$1" in -o) shift; dir="$1" ;; --file) shift; file="$1" ;; esac
    shift
  done
  [ -n "${MONACO_STUB_NO_DELETEFILE:-}" ] || echo "delete: []" > "$dir/$file"
fi
# Replays monaco output: delete-trash-403-real.txt is 2.30.1+wwse.1 against pqa0332h with a
# 14-scope seat token (host genericised); the others are edited from that shape.
[ "$1" = delete ] && [ -n "${MONACO_STUB_DELETE_OUTPUT:-}" ] && cat "$MONACO_STUB_DELETE_OUTPUT"
# deploy-document-409-two.txt (394) is that real file with a second 409 line for another id:
# the owner's 391 case, two documents trashed by an earlier seat with the same session id.
# deploy-document-409-real.txt is 2.30.1+wwse.1 against pvf2584h (157): the redeploy after an
# undeploy that left the dashboard in the trash.
# 404: MONACO_STUB_TRASHED_PROJECTS lists project names whose document ids sit in the
# tenant's trash (earlier seats' teardowns): a deploy of one of them replays the 409.
if [ "$1" = deploy ] && [ -n "${MONACO_STUB_TRASHED_PROJECTS:-}" ]; then
  proj=$(sed -n 's/^  - name: //p' manifest.yaml | head -1)
  echo "$proj" >> "$TEST_DIR/monaco-projects"
  for p in ${MONACO_STUB_BROKEN_PROJECTS:-}; do  # fails for another reason (not a 409)
    if [ "$p" = "$proj" ]; then cat "$MONACO_STUB_BROKEN_OUTPUT"; exit 1; fi
  done
  for p in $MONACO_STUB_TRASHED_PROJECTS; do
    if [ "$p" = "$proj" ]; then cat "$MONACO_STUB_TRASH_OUTPUT"; exit 1; fi
  done
  exit 0
fi
if [ "$1" = deploy ] && [ -n "${MONACO_STUB_DEPLOY_FAIL_TIMES:-}" ]; then
  # 394: only the first N deploys fail (output + rc below); later ones succeed.
  n=$(( $(cat "$TEST_DIR/monaco-deploys" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$TEST_DIR/monaco-deploys"
  [ "$n" -gt "$MONACO_STUB_DEPLOY_FAIL_TIMES" ] && exit 0
fi
[ "$1" = deploy ] && [ -n "${MONACO_STUB_DEPLOY_OUTPUT:-}" ] && cat "$MONACO_STUB_DEPLOY_OUTPUT"
# Fails only the deploy step (the delete file was generated): a partial deploy.
[ "$1" = deploy ] && [ -n "${MONACO_STUB_DEPLOY_RC:-}" ] && exit "$MONACO_STUB_DEPLOY_RC"
exit "${MONACO_STUB_RC:-0}"
EOF
  { cat "$FIXTURES/monaco-linux-amd64"; echo "# arm64 build"; } > "$FIXTURES/monaco-linux-arm64"
  chmod +x "$FIXTURES/monaco-linux-arm64"
  for a in amd64 arm64; do
    (cd "$FIXTURES" && sha256sum "monaco-linux-$a" > "monaco-linux-$a.sha256")
  done
}

make_rum_fake() {
  # A fake Dynatrace platform for the RUM frontend hooks (ENH-130 M5): RUM
  # frontends, settings builtin:rum.frontend.name, Smartscape DQL. It mimics
  # what PVF does (spike 130, worker 131): a second POST of the same name
  # answers the same FRONTEND id but adds ANOTHER classic application; a
  # DELETE of an id that is gone answers 404. State in $RUM_STATE; every call
  # is logged "<METHOD> <path>" to $RUM_LOG and its argv to $RUM_ARGS_LOG.
  # A call without the Monaco token in its -H header FILE answers 401.
  export RUM_STATE="$TEST_DIR/rum.state" RUM_LOG="$HOME/rum.log" RUM_ARGS_LOG="$HOME/rum.args"
  : > "$RUM_STATE"
  cat > "$BIN/rumfake" <<'EOF'
#!/usr/bin/env python3
import json, os, re, sys, urllib.parse
a = sys.argv[1:]
method, out, url, hdr, data = "GET", None, None, "", None
i = 0
while i < len(a):
    x = a[i]
    if x == "-X": method = a[i + 1]; i += 1
    elif x == "-o": out = a[i + 1]; i += 1
    elif x == "-H":
        h = a[i + 1]; i += 1
        hdr += open(h[1:]).read() if h.startswith("@") else h + "\n"
    elif x == "--data-binary":
        d = a[i + 1]; i += 1
        data = open(d[1:]).read() if d.startswith("@") else d
    elif x in ("-w", "--max-time"): i += 1
    elif not x.startswith("-"): url = x
    i += 1
with open(os.environ["RUM_ARGS_LOG"], "a") as f: f.write(" ".join(a) + "\n")
u = urllib.parse.urlparse(url); q = urllib.parse.parse_qs(u.query)
with open(os.environ["RUM_LOG"], "a") as f: f.write(f"{method} {u.path}{'?' + u.query if u.query else ''}\n")
rows = [l.rstrip("\n").split("|") for l in open(os.environ["RUM_STATE"]) if l.strip()]  # fid|name|aid
def save():
    with open(os.environ["RUM_STATE"], "w") as f: f.writelines("|".join(r) + "\n" for r in rows)
def bump(k):
    p = os.path.join(os.path.dirname(os.environ["RUM_STATE"]), k)
    n = int(open(p).read()) if os.path.exists(p) else 0
    open(p, "w").write(str(n + 1)); return n + 1
def reply(code, body=""):
    if out: open(out, "w").write(body if isinstance(body, str) else json.dumps(body))
    sys.stdout.write(str(code)); sys.exit(0)
if f"Authorization: Bearer {os.environ.get('DT_MONACO_TOKEN', '')}" not in hdr or not os.environ.get("DT_MONACO_TOKEN"):
    reply(401, {"error": {"code": 401, "message": "no token"}})
env = os.environ
if u.path == "/platform/rum/v1/frontends" and method == "POST":
    if env.get("RUM_FAKE_CREATE_CODE"): reply(int(env["RUM_FAKE_CREATE_CODE"]), {"error": {"message": "refused"}})
    b = json.loads(data)
    assert b["type"] == "WEB_AUTO_INJECTED", b
    n = bump("seq")
    fid = next((r[0] for r in rows if r[1] == b["frontendName"] and r[0]), f"FRONTEND-{n:016X}")
    rows.append([fid, b["frontendName"], f"APPLICATION-{0xA0000 + n:016X}"]); save()
    with open(os.path.join(os.path.dirname(env["RUM_STATE"]), "display"), "a") as f: f.write(b["displayName"] + "\n")
    if env.get("RUM_FAKE_CREATE_THEN"): reply(int(env["RUM_FAKE_CREATE_THEN"]), "")  # created, answer lost
    reply(201, {"id": fid, "type": b["type"], "displayName": b["displayName"], "frontendName": b["frontendName"]})
m = re.fullmatch(r"/platform/rum/v1/frontends/(.+)", u.path)
if m and method == "DELETE":
    fid = m.group(1)
    if not any(r[0] == fid for r in rows): reply(404, {"error": {"code": 404, "message": "not found"}})
    if env.get("RUM_FAKE_DELETE_LIES"): reply(204)
    if bump("deletes") <= int(env.get("RUM_FAKE_DELETE_NOOPS", "0")): reply(200)
    rows[:] = [r for r in rows if r[0] != fid]; save()
    with open(os.path.join(os.path.dirname(env["RUM_STATE"]), "deleted-after-monaco"), "a") as f:
        ml = env.get("MONACO_LOG", "")
        f.write(("yes" if ml and os.path.exists(ml) and "monaco delete" in open(ml).read() else "no") + "\n")
    reply(204)
if u.path == "/platform/classic/environment-api/v2/settings/objects" and method == "GET":
    if env.get("RUM_FAKE_SETTINGS_CODE"): reply(int(env["RUM_FAKE_SETTINGS_CODE"]), "{}")
    assert q.get("schemaIds") == ["builtin:rum.frontend.name"] or "nextPageKey" in q, q
    scopes = q.get("scopes", [None])[0]
    if env.get("RUM_FAKE_PAGE_LOOP") and scopes is None:
        reply(200, {"items": [], "totalCount": 1000, "nextPageKey": "same-key"})
    if env.get("RUM_FAKE_SETTINGS_LAG") and scopes is None:
        reply(200, {"items": [], "totalCount": 0})  # the by-name listing has not caught up
    items = [{"scope": r[2], "value": {"frontendName": r[1]}} for r in rows if scopes in (None, r[2])]
    items.append({"scope": "APPLICATION-EA7C4B59F27D43EB", "value": {"frontendName": "My_web_application"}}) if scopes is None else None
    reply(200, {"items": items, "totalCount": len(items)})
if u.path == "/platform/storage/query/v1/query:execute" and method == "POST":
    dq = json.loads(data)["query"]
    recs = []
    lag = bump("smartscape") <= int(env.get("RUM_FAKE_SMARTSCAPE_LAG", "0"))  # a new frontend is not there yet
    if not env.get("RUM_FAKE_SMARTSCAPE_EMPTY") and not lag:
        n = re.search(r'frontend\.name == "([^"]+)"', dq); i_ = re.search(r'toSmartscapeId\("([^"]+)"\)', dq)
        seen = set()
        for r in rows:
            if (n and r[1] == n.group(1) or i_ and r[0] == i_.group(1)) and r[0] not in seen:
                seen.add(r[0]); recs.append({"id": r[0], "id_classic": r[2]})  # the FIRST classic app is the frontend's
    reply(200, {"state": "SUCCEEDED", "result": {"records": recs}})
m = re.fullmatch(r"/platform/document/v1/trash/documents/(monaco-[0-9a-f-]{36})/restore", u.path)
if m and method == "POST":  # 394: restore is owner-only; DOC_FAKE_RESTORE_CODE=403 replays PVF's refusal
    code = int(env.get("DOC_FAKE_RESTORE_CODE", "204"))
    if code == 403:  # the body PVF answered on 2026-12-10 (probe 394)
        reply(403, {"error": {"code": 403, "message": "Forbidden"}})
    reply(code, "")
m = re.fullmatch(r"/platform/document/v1/documents/(monaco-[0-9a-f-]{36})/metadata", u.path)
if m and method == "GET":
    reply(200, {"id": m.group(1), "name": "Dashboard " + m.group(1)[7:15], "version": 3})
reply(500, {"error": {"message": f"fake: no route {method} {u.path}"}})
EOF
  chmod +x "$BIN/rumfake"
}

rum_project() {
  # rum_project <phase> — a monaco project with a TODOApp frontend + its rule.
  make_monaco_project "$1"
  printf '# <ENV_VAR> <name> <display name>\nTODO_RUM_APP_ID todoapp TODOApp\n' > "$FAKE_REPO/monaco/$1/rum-frontends.txt"
  export ORBITAL_JOB_ID="Job123abc" RUM_RETRY_SLEEP=0 RUM_VERIFY_SLEEP=0
}

rum_count() { grep -c "^$1 $2" "$RUM_LOG" 2>/dev/null || true; }

corrupt_one_byte() {
  printf 'X' | dd of="$1" bs=1 seek=40 count=1 conv=notrunc 2>/dev/null
}

source_functions() {
  cd "$FAKE_REPO"
  source .devcontainer/util/variables.sh
  source .devcontainer/util/functions.sh
}

make_monaco_project() {
  # make_monaco_project <phase> — one dashboard document + one settings object.
  local d="$FAKE_REPO/monaco/$1"
  mkdir -p "$d/dashboards"
  cat > "$d/dashboards/config.yaml" <<'EOF'
configs:
- id: learner-dashboard
  config:
    name:
      type: environment
      name: LEARNER_PREFIX
    template: dashboard.json
    parameters:
      prefix:
        type: environment
        name: LEARNER_PREFIX
  type:
    document:
      kind: dashboard
EOF
  echo '{}' > "$d/dashboards/dashboard.json"
  cat > "$d/settings.yaml" <<'EOF'
configs:
  - id: learner-tag
    type: {settings: {schema: builtin:tags.auto-tagging, scope: environment}}
    config:
      template: tag.json
EOF
}

refute() {
  # `! cmd` does not fail a bats test (set -e ignores a negated command).
  if "$@"; then echo "unexpectedly succeeded: $*"; return 1; fi
}

no_sentinel_anywhere() {
  # Fails if either token value appears in the captured output or in any file
  # the functions wrote (config, run dir, stub logs).
  # Only paths that exist are scanned, and grep's status is read exactly:
  # grep exits 2 on a missing path EVEN WHEN it also found a match, and the
  # old `if grep -rls ... missing.log` read that 2 as "clean" — the check was
  # blind in every test that never ran Monaco.
  if echo "$output" | grep -q "SENTINEL"; then echo "token value in output"; return 1; fi
  local p paths=() rc
  for p in "$HOME" "$FAKE_REPO" "$CURL_LOG" "$DTCTL_LOG" "$MONACO_LOG"; do
    [ -e "$p" ] && paths+=("$p")
  done
  rc=0
  grep -rl "SENTINEL" "${paths[@]}" || rc=$?
  case "$rc" in
    0) echo "token value written to the files above"; return 1 ;;
    1) return 0 ;;
    *) echo "could not scan for the token value (grep exit $rc)"; return 1 ;;
  esac
}

@test "no_sentinel_anywhere: catches a value on disk even when a log file is missing" {
  # Negative control for the helper every token test relies on.
  rm -f "$MONACO_LOG" "$CURL_LOG"
  mkdir -p "$HOME/x"; echo "leaked $DTCTL_SENTINEL" > "$HOME/x/file"
  output=""
  run no_sentinel_anywhere
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "token value written"
}

# ── verifySha256 ──────────────────────────────────────────────────────────────

@test "verifySha256: matching checksum passes" {
  source_functions
  run verifySha256 "$FIXTURES/monaco-linux-amd64" "$(cut -d' ' -f1 "$FIXTURES/monaco-linux-amd64.sha256")"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "Checksum OK"
}

@test "verifySha256: one-byte-corrupt file is refused (negative control)" {
  source_functions
  local good
  good=$(cut -d' ' -f1 "$FIXTURES/monaco-linux-amd64.sha256")
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run verifySha256 "$FIXTURES/monaco-linux-amd64" "$good"
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "MISMATCH"
}

@test "verifySha256: empty or malformed expected checksum is refused, not passed" {
  source_functions
  run verifySha256 "$FIXTURES/monaco-linux-amd64" ""
  [ "$status" -eq 1 ]
  run verifySha256 "$FIXTURES/monaco-linux-amd64" "deadbeef"
  [ "$status" -eq 1 ]
  run verifySha256 "$TEST_DIR/absent" "$(printf '%064d' 0)"
  [ "$status" -eq 1 ]
}

# ── enableDtctl ───────────────────────────────────────────────────────────────

@test "enableDtctl: latest release verified, installed, readonly context with a token REFERENCE" {
  source_functions
  run enableDtctl
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  grep -q "api.github.com/repos/dynatrace-oss/dtctl/releases/latest" "$CURL_LOG"
  grep -q "/v9.9.9/dtctl_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  grep -q "/v9.9.9/checksums.txt" "$CURL_LOG"
  grep -q -- "config set-context enablement --environment https://abc12345.apps.dynatrace.com --token-ref enablement --safety-level readonly" "$DTCTL_LOG"
  grep -q -- "config use-context enablement" "$DTCTL_LOG"
  grep -qF 'safety-level: readonly' "$XDG_CONFIG_HOME/dtctl/config"
  grep -qF 'token: ${DT_DTCTL_TOKEN}' "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "enableDtctl: one-byte-corrupt archive is refused — nothing installed, dtctl never run" {
  source_functions
  corrupt_one_byte "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz"
  run enableDtctl
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MISMATCH"
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$DTCTL_LOG" ]
}

@test "enableDtctl: asset missing from checksums.txt is refused" {
  source_functions
  grep -v amd64 "$FIXTURES/checksums.txt" > "$FIXTURES/c" && mv "$FIXTURES/c" "$FIXTURES/checksums.txt"
  run enableDtctl
  [ "$status" -ne 0 ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
}

@test "enableDtctl: credentials are written AFTER use-context (dtctl expands \${VAR} on use-context)" {
  source_functions
  run enableDtctl
  [ "$status" -eq 0 ]
  [ "$(grep -n 'config use-context' "$DTCTL_LOG" | cut -d: -f1)" -lt "$(grep -n 'config set-credentials' "$DTCTL_LOG" | cut -d: -f1)" ]
}

@test "enableDtctl: a config holding the token VALUE is refused and removed" {
  source_functions
  # A dtctl that bakes the value in, whatever the order. enableDtctl strips the
  # token from dtctl's environment, so this one gets it some other way (a
  # keyring, another variable): the on-disk check is the backstop for that.
  printenv DT_DTCTL_TOKEN > "$TEST_DIR/side-channel"
  sed -i 's|echo "      token: \$5"|{ echo "      token: \$5"; echo "      leaked: $(cat "$TEST_DIR/side-channel")"; }|' "$TEST_DIR/stage/dtctl"
  tar -czf "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz" -C "$TEST_DIR/stage" dtctl
  (cd "$FIXTURES" && sha256sum dtctl_9.9.9_linux_amd64.tar.gz > checksums.txt)
  run enableDtctl
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "held the token VALUE" || { echo "$output" | sed "s/SENTINEL[A-Za-z.]*/<redacted>/g"; false; }
  [ ! -e "$XDG_CONFIG_HOME/dtctl/config" ]
  if echo "$output" | grep -q SENTINEL; then echo "value printed"; return 1; fi
}

@test "enableDtctl: a value WITHOUT the reference line is still found and removed" {
  source_functions
  # A dtctl that writes the value (from a side channel, see above) instead of the reference.
  printenv DT_DTCTL_TOKEN > "$TEST_DIR/side-channel"
  sed -i 's|echo "      token: \$5"|echo "      token: $(cat "$TEST_DIR/side-channel")"|' "$TEST_DIR/stage/dtctl"
  tar -czf "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz" -C "$TEST_DIR/stage" dtctl
  (cd "$FIXTURES" && sha256sum dtctl_9.9.9_linux_amd64.tar.gz > checksums.txt)
  run enableDtctl
  [ "$status" -ne 0 ]
  [ ! -e "$XDG_CONFIG_HOME/dtctl/config" ]
  if echo "$output" | grep -q SENTINEL; then echo "value printed"; return 1; fi
}

@test "enableDtctl: a failing dtctl command after use-context leaves no token value on disk" {
  source_functions
  # use-context expands (as dtctl 0.42 does), then set-credentials fails.
  sed -i 's|^exit 0$|[ "$1 $2" = "config set-credentials" ] \&\& exit 1; exit 0|' "$TEST_DIR/stage/dtctl"
  sed -i 's|echo "    - name: \$3" >> "\$cfg"; shift 3|echo "    - name: $3" >> "$cfg"; echo "      token: \${DT_DTCTL_TOKEN}" >> "$cfg"; shift 3|' "$TEST_DIR/stage/dtctl"
  tar -czf "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz" -C "$TEST_DIR/stage" dtctl
  (cd "$FIXTURES" && sha256sum dtctl_9.9.9_linux_amd64.tar.gz > checksums.txt)
  run enableDtctl
  [ "$status" -ne 0 ]
  if grep -rqs SENTINEL "$HOME"; then echo "token value left on disk"; return 1; fi
}

@test "enableDtctl --readwrite opts into readwrite-mine; never readwrite-all" {
  source_functions
  run enableDtctl --readwrite
  [ "$status" -eq 0 ]
  grep -qF 'safety-level: readwrite-mine' "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -q "readwrite-all" "$XDG_CONFIG_HOME/dtctl/config"
}

@test "enableDtctl: DTCTL_VERSION pin skips the API and downloads that version" {
  source_functions
  cp "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz" "$FIXTURES/dtctl_1.2.3_linux_amd64.tar.gz"
  (cd "$FIXTURES" && sha256sum dtctl_1.2.3_linux_amd64.tar.gz > checksums.txt)
  DTCTL_VERSION=v1.2.3 run enableDtctl
  [ "$status" -eq 0 ]
  refute grep -q "api.github.com" "$CURL_LOG"
  grep -q "/v1.2.3/dtctl_1.2.3_linux_amd64.tar.gz" "$CURL_LOG"
}

@test "version pins that are not x.y.z are refused before any download" {
  source_functions
  DTCTL_VERSION="1.2.3/../../evil" run enableDtctl
  [ "$status" -ne 0 ]
  MONACO_VERSION="latest" run installMonaco
  [ "$status" -ne 0 ]
  [ ! -e "$CURL_LOG" ]
}

@test "enableDtctl: arm64 machine downloads the arm64 asset; unknown arch refused" {
  source_functions
  FAKE_UNAME_M=aarch64 run enableDtctl
  [ "$status" -eq 0 ]
  grep -q "dtctl_9.9.9_linux_arm64.tar.gz" "$CURL_LOG"
  FAKE_UNAME_M=s390x run enableDtctl
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "unsupported architecture"
}

@test "enableDtctl: --token-var changes the reference, and the value is never written" {
  source_functions
  export MY_TOKEN="$DTCTL_SENTINEL"
  run enableDtctl --token-var MY_TOKEN
  [ "$status" -eq 0 ]
  grep -qF 'token: ${MY_TOKEN}' "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "enableDtctl: refuses without DT_ENVIRONMENT, an unknown flag, or a bad variable name" {
  source_functions
  DT_ENVIRONMENT="" run enableDtctl
  [ "$status" -ne 0 ]
  run enableDtctl --bogus
  [ "$status" -eq 2 ]
  run enableDtctl --token-var 'X;rm -rf /'
  [ "$status" -ne 0 ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
}

@test "enableDtctl: unset token variable warns but still configures" {
  source_functions
  unset DT_DTCTL_TOKEN
  run enableDtctl
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "DT_DTCTL_TOKEN is not set"
}

# ── disableDtctl ──────────────────────────────────────────────────────────────

@test "disableDtctl removes the binary and dtctl's config and token files" {
  source_functions
  enableDtctl >/dev/null
  mkdir -p "$XDG_DATA_HOME/dtctl/oauth-tokens" && touch "$XDG_DATA_HOME/dtctl/oauth-tokens/t"
  [ -x "$INSTALL_DIR/dtctl" ]
  run disableDtctl
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$XDG_CONFIG_HOME/dtctl" ]
  [ ! -e "$XDG_DATA_HOME/dtctl" ]
}

# ── installMonaco ─────────────────────────────────────────────────────────────

@test "installMonaco: latest release verified against .sha256 and installed" {
  source_functions
  run installMonaco
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/monaco" ]
  grep -q "api.github.com/repos/Dynatrace/dynatrace-configuration-as-code/releases/latest" "$CURL_LOG"
  grep -q "/v9.9.9/monaco-linux-amd64.sha256" "$CURL_LOG"
}

@test "installMonaco: one-byte-corrupt binary is refused and not installed" {
  source_functions
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run installMonaco
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MISMATCH"
  [ ! -e "$INSTALL_DIR/monaco" ]
}

@test "installMonaco: MONACO_VERSION pin skips the API" {
  source_functions
  MONACO_VERSION=2.30.1 run installMonaco
  [ "$status" -eq 0 ]
  refute grep -q "api.github.com" "$CURL_LOG"
  grep -q "/v2.30.1/monaco-linux-amd64" "$CURL_LOG"
}

# ── installMonaco: the framework's patched build (ENH-114) ────────────────────

PATCHED_URL="https://github.com/dynatrace-wwse/codespaces-framework/releases/download/monaco-2.30.1-wwse.1"
UPSTREAM_DL="github.com/Dynatrace/dynatrace-configuration-as-code/releases/download"

pin_patched() {
  # The framework pin is 2.30.1 + build wwse.1 from PATCHED_URL; the reviewed
  # hashes are the fixtures' (one per arch, and the two differ).
  export MONACO_VERSION=2.30.1 MONACO_PIN_VERSION=2.30.1 MONACO_PIN_BUILD=wwse.1
  export MONACO_PIN_URL="$PATCHED_URL"
  local a A
  for a in amd64 arm64; do
    A=$(echo "$a" | tr '[:lower:]' '[:upper:]')
    export "MONACO_PIN_SHA256_$A=$(sha256sum "$FIXTURES/monaco-linux-$a" | cut -d' ' -f1)"
    export "MONACO_PIN_BIN_SHA256_$A=$(sha256sum "$FIXTURES/monaco-linux-$a" | cut -d' ' -f1)"
  done
}

@test "installMonaco patched: pinned version installs the framework's build from MONACO_PIN_URL, never upstream's" {
  source_functions
  pin_patched
  run installMonaco
  [ "$status" -eq 0 ]
  grep -qxF "$PATCHED_URL/monaco-linux-amd64" "$CURL_LOG"
  refute grep -q "$UPSTREAM_DL" "$CURL_LOG"
  refute grep -q "api.github.com" "$CURL_LOG"
  [ "$(sha256sum "$INSTALL_DIR/monaco" | cut -d' ' -f1)" = "$MONACO_PIN_SHA256_AMD64" ]
  echo "$output" | grep -q "Monaco v2.30.1+wwse.1 installed"
}

@test "installMonaco patched: arm64 machine fetches and verifies the arm64 build" {
  source_functions
  pin_patched
  export FAKE_UNAME_M=aarch64
  run installMonaco
  [ "$status" -eq 0 ]
  grep -qxF "$PATCHED_URL/monaco-linux-arm64" "$CURL_LOG"
  refute grep -q "monaco-linux-amd64" "$CURL_LOG"
  [ "$(sha256sum "$INSTALL_DIR/monaco" | cut -d' ' -f1)" = "$MONACO_PIN_SHA256_ARM64" ]
  [ "$MONACO_PIN_SHA256_ARM64" != "$MONACO_PIN_SHA256_AMD64" ]
}

@test "installMonaco patched: the other arch's build under this arch's name is refused" {
  source_functions
  pin_patched
  cp "$FIXTURES/monaco-linux-amd64" "$FIXTURES/monaco-linux-arm64"
  export FAKE_UNAME_M=aarch64
  run installMonaco
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MISMATCH"
  [ ! -e "$INSTALL_DIR/monaco" ]
}

@test "installMonaco patched: one-byte-corrupt build is refused, stock Monaco NOT installed instead" {
  source_functions
  pin_patched
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run installMonaco
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MISMATCH"
  echo "$output" | grep -q "the stock release is not installed instead"
  [ ! -e "$INSTALL_DIR/monaco" ]
  refute grep -q "$UPSTREAM_DL" "$CURL_LOG"
}

@test "installMonaco patched: a failed download refuses, no fallback to upstream" {
  source_functions
  pin_patched
  rm -f "$FIXTURES/monaco-linux-amd64"
  run installMonaco
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "the stock release is not installed instead"
  [ ! -e "$INSTALL_DIR/monaco" ]
  refute grep -q "$UPSTREAM_DL" "$CURL_LOG"
}

@test "installMonaco patched: no reviewed sha256 for this arch refuses before any download" {
  source_functions
  pin_patched
  unset MONACO_PIN_SHA256_ARM64
  export FAKE_UNAME_M=aarch64
  run installMonaco
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "no reviewed sha256 is pinned for the patched v2.30.1+wwse.1 on arm64"
  [ ! -s "$CURL_LOG" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
}

@test "installMonaco patched: a MONACO_PIN_URL that is not https:// is refused, no download" {
  source_functions
  pin_patched
  local u
  for u in "http://example.com/monaco" "file:///tmp/monaco" "example.com/monaco"; do
    MONACO_PIN_URL="$u" run installMonaco
    [ "$status" -ne 0 ]
    echo "$output" | grep -q "is not https://"
  done
  [ ! -s "$CURL_LOG" ]
}

@test "installMonaco patched: a present binary is kept only with the pinned sha256 AND version 2.30.1+wwse.1" {
  source_functions
  pin_patched
  export MONACO_PIN_BIN_SHA256_AMD64="$(fake_present monaco 2.30.1+wwse.1)"
  run installMonaco
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "already present"
  [ ! -s "$CURL_LOG" ]
  # Same bytes check, but the binary reports the STOCK version: replaced.
  export MONACO_PIN_BIN_SHA256_AMD64="$(fake_present monaco 2.30.1)"
  run installMonaco
  [ "$status" -eq 0 ]
  grep -qxF "$PATCHED_URL/monaco-linux-amd64" "$CURL_LOG"
  [ "$(sha256sum "$INSTALL_DIR/monaco" | cut -d' ' -f1)" = "$MONACO_PIN_SHA256_AMD64" ]
}

@test "installMonaco patched: a repo overriding MONACO_VERSION gets the upstream release" {
  source_functions
  pin_patched
  MONACO_VERSION=9.9.9 run installMonaco
  [ "$status" -eq 0 ]
  grep -q "$UPSTREAM_DL/v9.9.9/monaco-linux-amd64.sha256" "$CURL_LOG"
  refute grep -q "dynatrace-wwse" "$CURL_LOG"
}

@test "installDTTools: the framework pin installs the patched Monaco (wiring)" {
  source_functions
  pin_devtools
  pin_patched
  unset DT_DTCTL_TOKEN
  run installDTTools
  [ "$status" -eq 0 ]
  grep -qxF "$PATCHED_URL/monaco-linux-amd64" "$CURL_LOG"
  refute grep -q "$UPSTREAM_DL/v2.30.1" "$CURL_LOG"
  [ -x "$INSTALL_DIR/monaco" ]
}

# ── DTCTL_SAFETY (byoa#32): a repo opts its dtctl context out of readonly ──

@test "installDTTools: DTCTL_SAFETY unset → the dtctl context is readonly (default unchanged)" {
  source_functions
  pin_devtools
  unset DTCTL_SAFETY
  DT_TOOLS=dtctl run installDTTools
  [ "$status" -eq 0 ]
  grep -qF 'safety-level: readonly' "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -q "readwrite" "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "installDTTools: DTCTL_SAFETY=readwrite-all → readwrite-all, with a warning that names the reach" {
  source_functions
  pin_devtools
  DTCTL_SAFETY=readwrite-all DT_TOOLS=dtctl run installDTTools
  [ "$status" -eq 0 ]
  grep -qF 'safety-level: readwrite-all' "$XDG_CONFIG_HOME/dtctl/config"
  grep -q -- "--safety-level readwrite-all" "$DTCTL_LOG"
  grep -q "readwrite-all: it can change or delete ANY document" <<<"$output"
  refute grep -q "dangerously" "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "installDTTools: DTCTL_SAFETY=readwrite-mine → readwrite-mine, no readwrite-all warning" {
  source_functions
  pin_devtools
  DTCTL_SAFETY=readwrite-mine DT_TOOLS=dtctl run installDTTools
  [ "$status" -eq 0 ]
  grep -qF 'safety-level: readwrite-mine' "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -q "readwrite-all" "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -q "ANY document" <<<"$output"
}

@test "installDTTools: DTCTL_SAFETY=readonly is the default, said explicitly — no warning" {
  source_functions
  pin_devtools
  DTCTL_SAFETY=readonly DT_TOOLS=dtctl run installDTTools
  [ "$status" -eq 0 ]
  grep -qF 'safety-level: readonly' "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -q "DTCTL_SAFETY" <<<"$output"
}

@test "installDTTools: any other DTCTL_SAFETY warns and stays readonly (a typo never widens it)" {
  source_functions
  pin_devtools
  local v
  for v in readwrite dangerously-unrestricted READWRITE-ALL readwrite_all yes 1 " readwrite-all"; do
    rm -rf "$XDG_CONFIG_HOME/dtctl" "$INSTALL_DIR/dtctl"
    DTCTL_SAFETY="$v" DT_TOOLS=dtctl run installDTTools
    [ "$status" -eq 0 ]
    grep -q "DTCTL_SAFETY .* dtctl stays read-only" <<<"$output" || { echo "no warning for '$v'"; false; }
    grep -qF 'safety-level: readonly' "$XDG_CONFIG_HOME/dtctl/config" || { echo "not readonly for '$v'"; false; }
    refute grep -q "readwrite" "$XDG_CONFIG_HOME/dtctl/config"
  done
}

@test "enableDtctl --readwrite-all sets readwrite-all (no dangerously-unrestricted)" {
  source_functions
  run enableDtctl --readwrite-all
  [ "$status" -eq 0 ]
  grep -qF 'safety-level: readwrite-all' "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -q "dangerously" "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

# A stock Monaco baked into an image: present, runnable, but not the patched
# build. `version` answers without logging (the check may ask it); any other
# command logs "STOCK" — which no test may ever see.
bake_stock_monaco() {
  printf '#!/bin/bash\n[ "$1" = version ] && { echo "monaco version 2.30.1"; exit 0; }\necho "STOCK monaco $*" >> "$MONACO_LOG"\n' > "$INSTALL_DIR/monaco"
  chmod +x "$INSTALL_DIR/monaco"
}

@test "installMonaco patched: every refusal removes a baked stock binary" {
  source_functions
  pin_patched
  local why
  for why in corrupt download nopin http; do
    pin_patched
    make_fixtures
    bake_stock_monaco
    case "$why" in
      corrupt)  corrupt_one_byte "$FIXTURES/monaco-linux-amd64" ;;
      download) rm -f "$FIXTURES/monaco-linux-amd64" ;;
      nopin)    unset MONACO_PIN_SHA256_AMD64 ;;
      http)     export MONACO_PIN_URL="http://example.com/monaco" ;;
    esac
    run installMonaco
    [ "$status" -ne 0 ] || { echo "$why: installMonaco succeeded"; return 1; }
    [ ! -e "$INSTALL_DIR/monaco" ] || { echo "$why: baked stock binary left behind"; return 1; }
    echo "$output" | grep -q "removed $INSTALL_DIR/monaco" || { echo "$why: removal not reported"; return 1; }
  done
}

@test "installMonaco patched: refusal with nothing installed is still a refusal (no removal noise)" {
  source_functions
  pin_patched
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run installMonaco
  [ "$status" -ne 0 ]
  refute grep -q "removed" <<<"$output"
}

@test "deployMonaco: a stock monaco on PATH is replaced by the verified build before use" {
  source_functions
  pin_patched
  make_monaco_project env
  bake_stock_monaco
  run deployMonaco env
  [ "$status" -eq 0 ]
  grep -qxF "$PATCHED_URL/monaco-linux-amd64" "$CURL_LOG"
  [ "$(sha256sum "$INSTALL_DIR/monaco" | cut -d' ' -f1)" = "$MONACO_PIN_SHA256_AMD64" ]
  refute grep -q "^STOCK" "$MONACO_LOG"
  grep -q "^monaco deploy manifest.yaml -e learner" "$MONACO_LOG"
}

@test "deployMonaco: verified build unobtainable → fails LOUDLY, stock monaco never run, nothing deployed" {
  source_functions
  pin_patched
  make_monaco_project env
  bake_stock_monaco
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run deployMonaco env
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MONACO NOT VERIFIED"
  echo "$output" | grep -q "app-engine:apps:run"
  echo "$output" | grep -q "Nothing was deployed."
  [ ! -s "$MONACO_LOG" ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/env/manifest.yaml" ]
}

@test "deployMonaco: a stock monaco the install cannot remove is refused, never run" {
  source_functions
  pin_patched
  make_monaco_project env
  # Not in INSTALL_DIR: an image's monaco elsewhere on PATH, ahead of it.
  mkdir -p "$TEST_DIR/baked"
  printf '#!/bin/bash\n[ "$1" = version ] && { echo "monaco version 2.30.1"; exit 0; }\necho "STOCK monaco $*" >> "$MONACO_LOG"\n' > "$TEST_DIR/baked/monaco"
  chmod +x "$TEST_DIR/baked/monaco"
  export PATH="$TEST_DIR/baked:$PATH"
  run deployMonaco env
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MONACO NOT VERIFIED: $TEST_DIR/baked/monaco"
  refute grep -q "^STOCK" "$MONACO_LOG"
}

@test "deployMonaco: a binary whose version names +wwse.1 is accepted (sha differs: e.g. a rebuild)" {
  source_functions
  pin_patched
  make_monaco_project env
  printf '#!/bin/bash\n[ "$1" = version ] && { echo "monaco version 2.30.1+wwse.1"; exit 0; }\necho "PATCHED monaco $*" >> "$MONACO_LOG"\n[ "$1 $2" = "generate deletefile" ] && echo "delete: []" > "%s/.devcontainer/.monaco/env/delete.yaml"\nexit 0\n' "$FAKE_REPO" > "$INSTALL_DIR/monaco"
  chmod +x "$INSTALL_DIR/monaco"
  run deployMonaco env
  [ "$status" -eq 0 ]
  [ ! -s "$CURL_LOG" ]
  grep -q "^PATCHED monaco deploy" "$MONACO_LOG"
}

@test "undeployMonaco: refuses to delete with an unverified monaco, keeps the delete file" {
  source_functions
  make_monaco_project env
  run deployMonaco env
  [ "$status" -eq 0 ]
  pin_patched
  bake_stock_monaco
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  : > "$MONACO_LOG"
  run undeployMonaco env
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "MONACO NOT VERIFIED"
  [ -f "$FAKE_REPO/.devcontainer/.monaco/env/delete.yaml" ]
  [ ! -s "$MONACO_LOG" ]
}

@test "installDTTools: an integrity refusal is tagged so verifyContainerCreation KEEPS it" {
  source_functions
  pin_patched
  pin_devtools
  pin_patched
  unset DT_DTCTL_TOKEN
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run installDTTools
  [ "$status" -eq 0 ]
  local left
  left=$(printf '%s\n' "$output" | grep -i -E 'error|failed' | _creationNoiseFilter || true)
  echo "$left" | grep -q "devtools INTEGRITY FAILED: .*MISMATCH for monaco-linux-amd64"
  echo "$left" | grep -q "devtools INTEGRITY FAILED: .*patched v2.30.1+wwse.1 does not match"
  # A plain download failure stays non-fatal noise (the existing contract).
  refute grep -q "download of" <<<"$left"
}

@test "installDTTools: a failed download (not integrity) is still dropped as noise" {
  source_functions
  pin_patched
  pin_devtools
  pin_patched
  unset DT_DTCTL_TOKEN
  rm -f "$FIXTURES/monaco-linux-amd64"
  run installDTTools
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "devtools (non-fatal): .*download of the patched"
  local left
  left=$(printf '%s\n' "$output" | grep -i -E 'error|failed' | _creationNoiseFilter || true)
  [ -z "$left" ]
}

@test "installDTTools: a corrupt dtctl archive is an INTEGRITY failure the filter keeps" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  corrupt_one_byte "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz"
  run installDTTools
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -i -E 'error|failed' | _creationNoiseFilter | grep -q "devtools INTEGRITY FAILED: .*MISMATCH for dtctl_9.9.9_linux_amd64.tar.gz"
}

@test "_creationNoiseFilter: keeps a devtools INTEGRITY FAILED line" {
  source_functions
  local line="devtools INTEGRITY FAILED: [x| ERROR |t| INTEGRITY: Checksum MISMATCH for monaco-linux-amd64 — expected a, got b. Refusing to install.  |"
  [ -n "$(printf '%s\n' "$line" | _creationNoiseFilter || true)" ]
}

@test "_releaseArch: aarch64 and arm64 map to arm64; armv8l / armv7l are refused" {
  source_functions
  local m
  for m in aarch64 arm64; do
    [ "$(FAKE_UNAME_M=$m _releaseArch)" = arm64 ] || { echo "$m not arm64"; return 1; }
  done
  for m in armv8l armv8 armv7l i686; do
    if FAKE_UNAME_M=$m _releaseArch >/dev/null; then echo "$m accepted"; return 1; fi
  done
}

@test "installMonaco: an armv8l (32-bit) machine is refused before any download" {
  source_functions
  pin_patched
  export FAKE_UNAME_M=armv8l
  run installMonaco
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "unsupported architecture 'armv8l'"
  [ ! -s "$CURL_LOG" ]
}

@test "variables.sh pins the patched Monaco consistently with monaco-patched/build.sh" {
  local root="$BATS_TEST_DIRNAME/../../.."
  local real="$root/.devcontainer/util/variables.sh" build="$root/monaco-patched/build.sh"
  local v b url a64 r64
  v=$(sed -n 's/^MONACO_PIN_VERSION=//p' "$real")
  b=$(sed -n 's/^MONACO_PIN_BUILD=//p' "$real")
  url=$(sed -n 's/^MONACO_PIN_URL=//p' "$real")
  a64=$(sed -n 's/^MONACO_PIN_SHA256_AMD64=//p' "$real")
  r64=$(sed -n 's/^MONACO_PIN_SHA256_ARM64=//p' "$real")
  [ -n "$b" ]
  [ "$url" = "https://github.com/dynatrace-wwse/codespaces-framework/releases/download/monaco-$v-$b" ]
  echo "$a64" | grep -qxE '[0-9a-f]{64}'
  echo "$r64" | grep -qxE '[0-9a-f]{64}'
  [ "$a64" != "$r64" ]
  # Not upstream's stock hashes: those binaries still make the discovery call.
  [ "$a64" != "1ded55f7f78a64a338bcb41795cd2710076750944ae369d58ca97b61a52aeaf6" ]
  [ "$r64" != "0c4f4b359ca17851a813e8331af7fe02f02f7900cb5b9c0a79e6e75e4e6e64c5" ]
  grep -qxF "UPSTREAM_TAG=v$v" "$build"
  grep -qxF "VERSION=$v+$b" "$build"
  grep -q "discussions/2208" "$real"
  [ -f "$root/monaco-patched/enh114-skip-discovery.patch" ]
}

# ── deployMonaco ──────────────────────────────────────────────────────────────

@test "deployMonaco tenant: per-learner project <repo>-<DT_SESSION_ID>, LEARNER_PREFIX, delete file first" {
  source_functions
  make_monaco_project tenant
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  local run_dir="$FAKE_REPO/.devcontainer/.monaco/tenant"
  grep -qx "  - name: test-enablement-learner-ab12" "$run_dir/manifest.yaml"
  grep -qx "            name: DT_MONACO_TOKEN" "$run_dir/manifest.yaml"
  [ -f "$run_dir/delete.yaml" ]
  [ -f "$run_dir/project/dashboards/config.yaml" ]
  [ "$(cat "$FAKE_REPO/.devcontainer/.monaco/.gitignore")" = "*" ]
  # deletefile generated BEFORE deploy, both with the learner prefix and the token present
  sed -n 1p "$MONACO_LOG" | grep -q "^monaco generate deletefile manifest.yaml"
  sed -n 2p "$MONACO_LOG" | grep -q "^monaco deploy manifest.yaml -e learner | LEARNER_PREFIX=learner-ab12 | token-set=yes"
  no_sentinel_anywhere
}

@test "deployMonaco: two learners get two different projects" {
  source_functions
  make_monaco_project tenant
  DT_HOSTGROUP="alice" MONACO_RUN_DIR="$TEST_DIR/a" run deployMonaco tenant
  [ "$status" -eq 0 ]
  DT_HOSTGROUP="bob" MONACO_RUN_DIR="$TEST_DIR/b" run deployMonaco tenant
  [ "$status" -eq 0 ]
  grep -q "name: test-enablement-alice$" "$TEST_DIR/a/tenant/manifest.yaml"
  grep -q "name: test-enablement-bob$" "$TEST_DIR/b/tenant/manifest.yaml"
}

@test "deployMonaco env: a classic type is refused as not supported — non-zero, nothing deployed" {
  source_functions
  make_monaco_project env
  cat > "$FAKE_REPO/monaco/env/synthetic.yaml" <<'EOF'
configs:
- id: http-check
  config:
    name: check
    template: monitor.json
  type: synthetic-monitor
EOF
  run deployMonaco env
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "not supported yet"
  echo "$output" | grep -q "synthetic.yaml: synthetic-monitor"
  [ ! -e "$MONACO_LOG" ]
}

@test "deployMonaco: block-form classic api and non-workflow automation types are refused too" {
  source_functions
  mkdir -p "$FAKE_REPO/monaco/tenant"
  cat > "$FAKE_REPO/monaco/tenant/a.yaml" <<'EOF'
configs:
  - id: web
    type:
      api: application-web
    config: {name: app, template: a.json}
  - id: cal
    config: {name: cal, template: c.json}
    type:
      automation:
        resource: business-calendar
EOF
  run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "a.yaml: api"
  echo "$output" | grep -q "a.yaml: automation/business-calendar"
  echo "$output" | grep -q "v1: settings, document and workflow"
  [ ! -e "$MONACO_LOG" ]
}

# ── BYOA-256: Automation workflows ───────────────────────────────────────────

make_workflow_project() {
  # make_workflow_project <phase> — one Automation workflow, block form (SRO-measured shape).
  local d="$FAKE_REPO/monaco/$1/workflows"
  mkdir -p "$d"
  cat > "$d/config.yaml" <<'EOF'
configs:
  - id: byoa-triage
    type:
      automation:
        resource: workflow
    config:
      name:
        type: environment
        name: LEARNER_KEY
      template: workflow.json
EOF
  echo '{}' > "$d/workflow.json"
}

@test "BYOA-256: an Automation workflow (block form) is accepted and deployed" {
  source_functions
  make_workflow_project tenant
  run _monacoUnsupportedTypes "$FAKE_REPO/monaco/tenant"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  grep -q "^monaco deploy manifest.yaml -e learner" "$MONACO_LOG"
  [ -f "$FAKE_REPO/.devcontainer/.monaco/tenant/project/workflows/config.yaml" ]
  no_sentinel_anywhere
}

@test "BYOA-256: flow-form workflow types are accepted (quoted, nested flow, inline comment)" {
  source_functions
  mkdir -p "$FAKE_REPO/monaco/env"
  cat > "$FAKE_REPO/monaco/env/w.yaml" <<'EOF'
configs:
  - id: a
    type: {automation: {resource: workflow}}
    config: {name: a, template: w.json}
  - id: b
    type: { automation: { resource: "workflow" } }   # quoted
    config: {name: b, template: w.json}
  - id: c
    type:
      automation: {resource: workflow}
    config: {name: c, template: w.json}
- id: d
  type:
    automation:
      resource: workflow   # comment
EOF
  run _monacoUnsupportedTypes "$FAKE_REPO/monaco/env"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "BYOA-256: business-calendar and scheduling-rule are refused, block and flow form — nothing deployed" {
  source_functions
  make_workflow_project tenant
  cat > "$FAKE_REPO/monaco/tenant/other.yaml" <<'EOF'
configs:
  - id: cal
    type:
      automation:
        resource: business-calendar
    config: {name: cal, template: c.json}
  - id: rule
    type: {automation: {resource: scheduling-rule}}
    config: {name: rule, template: r.json}
  - id: rule2
    type:
      automation: {resource: scheduling-rule}
    config: {name: rule2, template: r.json}
EOF
  run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "other.yaml: automation/business-calendar"
  [ "$(echo "$output" | grep -c "other.yaml: automation/scheduling-rule")" -eq 2 ]
  # the workflow file is not reported
  ! echo "$output" | grep -q "workflows/config.yaml:" || false
  echo "$output" | grep -q "Nothing was deployed"
  [ ! -e "$MONACO_LOG" ]
}

@test "BYOA-256: an automation type whose resource cannot be read fails closed" {
  source_functions
  mkdir -p "$FAKE_REPO/monaco/tenant"
  cat > "$FAKE_REPO/monaco/tenant/x.yaml" <<'EOF'
configs:
  - id: a
    type:
      automation:
    config: {name: a, template: w.json}
  - id: b
    type: {automation: workflow}
    config: {name: b, template: w.json}
  - id: c
    type:
      automation:
        resource:
    config: {name: c, template: w.json}
  - id: d
    type: {automation: {resource: workflow, extra: 1}}
EOF
  run _monacoUnsupportedTypes "$FAKE_REPO/monaco/tenant"
  [ "$(echo "$output" | grep -c "x.yaml: automation")" -eq 4 ]
}

@test "deployMonaco: a configs file the parser cannot read fails closed" {
  source_functions
  mkdir -p "$FAKE_REPO/monaco/tenant"
  echo 'configs: [{id: x, type: synthetic-monitor, config: {name: a, template: a.json}}]' > "$FAKE_REPO/monaco/tenant/flow.yaml"
  echo 'something: else' > "$FAKE_REPO/monaco/tenant/other.yaml"
  run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "flow.yaml: (configs: not a block list"
  echo "$output" | grep -q "other.yaml: (no top-level configs: list"
  [ ! -e "$MONACO_LOG" ]
}

@test "deployMonaco: parameter 'type: environment' is NOT mistaken for a config type" {
  source_functions
  make_monaco_project tenant
  run _monacoUnsupportedTypes "$FAKE_REPO/monaco/tenant"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "deployMonaco: no monaco/<phase> folder is a no-op (opt-in)" {
  source_functions
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "nothing to deploy"
  [ ! -e "$MONACO_LOG" ]
  [ ! -e "$CURL_LOG" ]
}

@test "deployMonaco: refuses without the token, without a session id, or with a bad phase" {
  source_functions
  make_monaco_project tenant
  DT_MONACO_TOKEN="" run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "DT_MONACO_TOKEN is not set"
  DT_HOSTGROUP="" run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "No usable DT_SESSION_ID"
  run deployMonaco everything
  [ "$status" -eq 2 ]
  [ ! -e "$MONACO_LOG" ]
}

@test "deployMonaco: a session id that is not RFC-1123 is refused" {
  source_functions
  make_monaco_project tenant
  DT_SESSION_ID="a: b" run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "No usable DT_SESSION_ID"
}

@test "deployMonaco: redeploy keeps the previous delete entries (removed configs stay deletable)" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  local d="$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml"
  printf 'delete:\n- project: p\n  type: document\n  id: gone-dashboard\n- project: p\n  type: document\n  id: kept\n' > "$d"
  # The stub generates a fresh file holding only "kept".
  sed -i 's|echo "delete: \[\]" > "\$dir/\$file"|printf "delete:\\n- project: p\\n  type: document\\n  id: kept\\n" > "$dir/$file"|' "$INSTALL_DIR/monaco"
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  grep -q "id: gone-dashboard" "$d"
  [ "$(grep -c 'id: kept' "$d")" -eq 1 ]
  [ "$(head -1 "$d")" = "delete:" ]
}

@test "deployMonaco: no delete file → refuses to deploy" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_NO_DELETEFILE=1 run deployMonaco tenant
  [ "$status" -ne 0 ]
  refute grep -q "^monaco deploy" "$MONACO_LOG"
}

@test "deployMonaco: a failed monaco deploy returns non-zero" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_RC=1 run deployMonaco tenant
  [ "$status" -ne 0 ]
}

@test "deployMonaco -h / --help: real help, rc 0, touches nothing" {
  source_functions
  make_monaco_project tenant
  local f
  for f in -h --help; do
    run deployMonaco "$f"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q "^Usage: deployMonaco <tenant|env>"
    echo "$output" | grep -q "monaco generate deletefile"
    echo "$output" | grep -q "monaco deploy manifest.yaml"
    echo "$output" | grep -q "^  DT_MONACO_TOKEN "
    echo "$output" | grep -q "^  DT_ENVIRONMENT "
    echo "$output" | grep -q "^Undo: undeployMonaco <tenant|env>"
    echo "$output" | grep -qF "Docs: https://dynatrace-wwse.github.io/codespaces-framework/functions/#the-monaco-folder"
  done
  # no monaco call, no run dir, no variable VALUE in the help
  [ ! -e "$MONACO_LOG" ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco" ]
  no_sentinel_anywhere
  # a bad argument still fails with rc 2 and points at -h
  run deployMonaco everything
  [ "$status" -eq 2 ]
  echo "$output" | grep -q "deployMonaco -h"
}

@test "undeployMonaco -h / --help: real help, rc 0, deletes nothing" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  : > "$MONACO_LOG"
  run undeployMonaco -h
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "^Usage: undeployMonaco \[tenant|env\]"
  echo "$output" | grep -q "monaco delete --manifest manifest.yaml --file delete.yaml"
  echo "$output" | grep -q "^  DT_MONACO_TOKEN "
  echo "$output" | grep -qF "Docs: https://dynatrace-wwse.github.io/codespaces-framework/functions/#the-monaco-folder"
  [ ! -s "$MONACO_LOG" ]
  [ -f "$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml" ]
  run undeployMonaco bogus
  [ "$status" -eq 2 ]
  echo "$output" | grep -q "undeployMonaco -h"
}

@test "deployMonaco: success ends with the undo block (undeployMonaco <phase>, delete file, docs)" {
  source_functions
  make_monaco_project tenant
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "monaco/tenant deployed — to undo: undeployMonaco tenant"
  echo "$output" | grep -q "Delete file: .*/.devcontainer/.monaco/tenant/delete.yaml"
  # the closing block is the LAST thing printed
  echo "$output" | tail -1 | grep -qF "deployMonaco -h · undeployMonaco -h · https://dynatrace-wwse.github.io/codespaces-framework/functions/#the-monaco-folder"
}

@test "deployMonaco: failure ends with the undo block too" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_DEPLOY_RC=1 run deployMonaco tenant
  [ "$status" -ne 0 ]
  grep -q "^monaco deploy" "$MONACO_LOG"
  echo "$output" | grep -q "monaco/tenant FAILED part-way — undo what landed: undeployMonaco tenant"
  echo "$output" | tail -1 | grep -qF "undeployMonaco -h"
  # nothing reached the tenant (no deletefile) -> no undo block: there is nothing to undo
  MONACO_STUB_NO_DELETEFILE=1 run deployMonaco tenant
  [ "$status" -ne 0 ]
  ! echo "$output" | grep -q "to undo:\|undo what landed: undeployMonaco" || false
}

# ── undeployMonaco ────────────────────────────────────────────────────────────

@test "undeployMonaco deletes with the persisted delete file and clears the run dir" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  run undeployMonaco
  [ "$status" -eq 0 ]
  grep -q "^monaco delete --manifest manifest.yaml --file delete.yaml -e learner" "$MONACO_LOG"
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
  echo "$output" | grep -q "monaco/env: nothing deployed"
  no_sentinel_anywhere
}

@test "undeployMonaco: failed delete keeps the delete file and returns non-zero" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  MONACO_STUB_RC=1 run undeployMonaco tenant
  [ "$status" -ne 0 ]
  [ -f "$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml" ]
}

# A learner token holds no document:trash.documents:delete (ENH-114): monaco
# deletes the document, then its trash purge 403s and monaco exits 1. That is
# a completed undeploy (the document is gone from the tenant's documents), so
# it succeeds with a warning. Any other failure still fails.
MONACO_OUT="$BATS_TEST_DIRNAME/monaco-output"

@test "undeployMonaco: only a trash purge refused (403) succeeds with a warning and clears the run dir" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403.txt" run undeployMonaco env
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/env" ]
  echo "$output" | grep -q "1 document(s) deleted but left in the tenant's trash"
  echo "$output" | grep -q "document:trash.documents:delete"
  ! echo "$output" | grep -q "monaco delete failed"
}

@test "undeployMonaco: real monaco output (pqa0332h, 14-scope seat token) succeeds with the trash warning" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403-real.txt" run undeployMonaco env
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/env" ]
  echo "$output" | grep -q "1 document(s) deleted but left in the tenant's trash"
}

@test "undeployMonaco: two documents, both only refused the trash purge, count both" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403-two.txt" run undeployMonaco env
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "2 document(s) deleted but left in the tenant's trash"
}

@test "undeployMonaco: a document delete refused (403, not the trash) still fails and keeps the delete file" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-document-403.txt" run undeployMonaco env
  [ "$status" -ne 0 ]
  [ -f "$FAKE_REPO/.devcontainer/.monaco/env/delete.yaml" ]
  echo "$output" | grep -q "monaco delete failed"
}

@test "undeployMonaco: a trash 403 mixed with any other failure still fails" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403-and-document-403.txt" run undeployMonaco env
  [ "$status" -ne 0 ]
  [ -f "$FAKE_REPO/.devcontainer/.monaco/env/delete.yaml" ]
  ! echo "$output" | grep -q "left in the tenant's trash"
}

@test "undeployMonaco: a failure with no output at all still fails (no 403 seen is not a pass)" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 run undeployMonaco env
  [ "$status" -ne 0 ]
  [ -f "$FAKE_REPO/.devcontainer/.monaco/env/delete.yaml" ]
}

@test "undeployMonaco: trash-403 output on a SUCCESSFUL delete is not re-read as a warning" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403.txt" run undeployMonaco env
  [ "$status" -eq 0 ]
  ! echo "$output" | grep -q "left in the tenant's trash"
}

@test "undeployMonaco: monaco's own output still reaches the learner" {
  source_functions
  make_monaco_project env
  deployMonaco env >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-document-403.txt" run undeployMonaco env
  echo "$output" | grep -q 'msg="Failed to delete document"'
}

@test "undeployMonaco: nothing deployed is a clean no-op" {
  source_functions
  run undeployMonaco
  [ "$status" -eq 0 ]
  [ ! -e "$MONACO_LOG" ]
}

# ── zsh: the learner's shell ──────────────────────────────────────────────────

@test "zsh: deploy + undeploy both phases work when sourced into zsh (no word splitting)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  make_monaco_project tenant
  make_monaco_project env
  run zsh -c 'cd "$FAKE_REPO" && source .devcontainer/util/variables.sh && source .devcontainer/util/functions.sh \
    && deployMonaco tenant && deployMonaco env && undeployMonaco'
  [ "$status" -eq 0 ]
  [ "$(grep -c '^monaco delete' "$MONACO_LOG")" -eq 2 ]
}

# ── installDTTools (opt-in: DT_TOOLS → setUpTerminal; or typed by hand) ──────

pin_devtools() {
  # The framework pin is 9.9.9, with reviewed hashes taken from the fixtures.
  export DTCTL_VERSION=9.9.9 MONACO_VERSION=9.9.9 DTUI_VERSION=9.9.9 DTWIZ_VERSION=9.9.9
  export DTCTL_PIN_VERSION=9.9.9 MONACO_PIN_VERSION=9.9.9 DTUI_PIN_VERSION=9.9.9 DTWIZ_PIN_VERSION=9.9.9
  local a A
  for a in amd64 arm64; do
    A=$(echo "$a" | tr '[:lower:]' '[:upper:]')
    export "DTCTL_PIN_SHA256_$A=$(sha256sum "$FIXTURES/dtctl_9.9.9_linux_$a.tar.gz" | cut -d' ' -f1)"
    export "DTCTL_PIN_BIN_SHA256_$A=$(sha256sum "$TEST_DIR/stage/dtctl" | cut -d' ' -f1)"
    export "MONACO_PIN_SHA256_$A=$(sha256sum "$FIXTURES/monaco-linux-$a" | cut -d' ' -f1)"
    export "MONACO_PIN_BIN_SHA256_$A=$(sha256sum "$FIXTURES/monaco-linux-$a" | cut -d' ' -f1)"
    export "DTUI_PIN_SHA256_$A=$(sha256sum "$FIXTURES/dtui_9.9.9_linux_$a.tar.gz" | cut -d' ' -f1)"
    export "DTUI_PIN_BIN_SHA256_$A=$(sha256sum "$TEST_DIR/stage/dtui" | cut -d' ' -f1)"
    export "DTWIZ_PIN_SHA256_$A=$(sha256sum "$FIXTURES/dtwiz_9.9.9_linux_$a.tar.gz" | cut -d' ' -f1)"
    export "DTWIZ_PIN_BIN_SHA256_$A=$(sha256sum "$TEST_DIR/stage/dtwiz" | cut -d' ' -f1)"
  done
}

# fake_present_dtui <version> — a present dtui that, like the real one, reports
# <version> only for --version; prints its sha256.
fake_present_dtui() {
  printf '#!/bin/bash\n[ "$1" = "--version" ] && echo "dtui version %s" && exit 0\nexit 1\n' "$1" > "$INSTALL_DIR/dtui"
  chmod +x "$INSTALL_DIR/dtui"
  sha256sum "$INSTALL_DIR/dtui" | cut -d' ' -f1
}

# fake_present_dtwiz <version> — a present dtwiz printing "dtwiz version: <v>"
# for `version` (the real format); prints its sha256.
fake_present_dtwiz() {
  printf '#!/bin/bash\n[ "$1" = "version" ] && echo "dtwiz version: %s" && exit 0\nexit 1\n' "$1" > "$INSTALL_DIR/dtwiz"
  chmod +x "$INSTALL_DIR/dtwiz"
  sha256sum "$INSTALL_DIR/dtwiz" | cut -d' ' -f1
}

# fake_present <tool> <version> — a present binary that reports <version>;
# prints its sha256.
fake_present() {
  printf '#!/bin/bash\necho "%s version %s"\n' "$1" "$2" > "$INSTALL_DIR/$1"
  chmod +x "$INSTALL_DIR/$1"
  sha256sum "$INSTALL_DIR/$1" | cut -d' ' -f1
}

@test "installDTTools: default installs dtctl, dtui, dtwiz and Monaco at the pinned versions, verified" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ -x "$INSTALL_DIR/dtui" ]
  [ -x "$INSTALL_DIR/dtwiz" ]
  "$INSTALL_DIR/dtwiz" version | grep -qx "dtwiz version: 9.9.9"
  grep -q "dtwiz/releases/download/v9.9.9/dtwiz_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  [ -x "$INSTALL_DIR/monaco" ]
  "$INSTALL_DIR/dtui" --version | grep -qx "dtui version 9.9.9"
  grep -q "dtctl/releases/download/v9.9.9/checksums.txt" "$CURL_LOG"
  grep -q "dtui/releases/download/v9.9.9/dtui_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  grep -q "dtui/releases/download/v9.9.9/checksums.txt" "$CURL_LOG"
  echo "$output" | grep -q "dtui v9.9.9 installed at $INSTALL_DIR/dtui"
  grep -q "configuration-as-code/releases/download/v9.9.9/monaco-linux-amd64.sha256" "$CURL_LOG"
  refute grep -q "releases/latest" "$CURL_LOG"
  echo "$output" | grep -q "Checksum OK"
}

@test "installDTTools: no DT_DTCTL_TOKEN → binary only, no dtctl context" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  run installDTTools
  [ "$status" -eq 0 ]
  refute grep -q "config set-context" "$DTCTL_LOG"
  [ ! -f "$XDG_CONFIG_HOME/dtctl/config" ]
}

@test "installDTTools: DT_DTCTL_TOKEN set → readonly context with a REFERENCE, value never written" {
  source_functions
  pin_devtools
  run installDTTools
  [ "$status" -eq 0 ]
  grep -q "safety-level: readonly" "$XDG_CONFIG_HOME/dtctl/config"
  grep -qF 'token: ${DT_DTCTL_TOKEN}' "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "installDTTools: token set but no DT_ENVIRONMENT → installed, warned, no context" {
  source_functions
  pin_devtools
  unset DT_ENVIRONMENT
  run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  echo "$output" | grep -q "DT_ENVIRONMENT is not"
  refute grep -q "config set-context" "$DTCTL_LOG"
}

@test "installDTTools: DT_TOOLS=dtctl installs dtctl only — no Monaco download" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  DT_TOOLS=dtctl run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  [ ! -e "$INSTALL_DIR/dtwiz" ]
  refute grep -q "monaco" "$CURL_LOG"
  refute grep -q "dtui" "$CURL_LOG"
  refute grep -q "dtwiz" "$CURL_LOG"
}

@test "installDTTools: DT_TOOLS=monaco installs Monaco only — no dtctl download" {
  source_functions
  pin_devtools
  DT_TOOLS=MONACO run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/monaco" ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  refute grep -q "dtctl" "$CURL_LOG"
  refute grep -q "dtui" "$CURL_LOG"
}

@test "installDTTools: DT_TOOLS=dtui installs dtui only — no dtctl or Monaco download" {
  source_functions
  pin_devtools
  DT_TOOLS=DTUI run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtui" ]
  [ ! -e "$INSTALL_DIR/dtwiz" ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
  refute grep -q "dtctl_\|monaco" "$CURL_LOG"
  echo "$output" | grep -q "Installing Dynatrace tools: dtui 9.9.9"
}

@test "installDTTools: DT_TOOLS 'dtctl,dtui,monaco' and 'all' (any case) install all three" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  local v
  for v in "dtctl,dtui,monaco" "ALL" "monaco dtui dtctl"; do
    rm -f "$INSTALL_DIR/dtctl" "$INSTALL_DIR/dtui" "$INSTALL_DIR/dtwiz" "$INSTALL_DIR/monaco"
    DT_TOOLS="$v" run installDTTools
    [ "$status" -eq 0 ]
    [ -x "$INSTALL_DIR/dtctl" ]
    [ -x "$INSTALL_DIR/dtui" ]
    [ -x "$INSTALL_DIR/monaco" ]
    # dtwiz comes with 'all' only; an explicit list without it (BYOA) never gets it.
    if [ "$v" = "ALL" ]; then [ -x "$INSTALL_DIR/dtwiz" ]; else [ ! -e "$INSTALL_DIR/dtwiz" ]; fi
  done
  # 'dtctl,monaco' (a repo that opted in before dtui existed) does not get dtui.
  rm -f "$INSTALL_DIR/dtctl" "$INSTALL_DIR/dtui" "$INSTALL_DIR/monaco"
  DT_TOOLS="dtctl,monaco" run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/dtui" ]
}

@test "installDTTools: arguments win over DT_TOOLS" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  DT_TOOLS=all run installDTTools dtctl
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
}

@test "installDTTools: an unknown DT_TOOLS entry warns, is ignored, never fatal" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  DT_TOOLS="dtctl,kubectl" run installDTTools
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF "DT_TOOLS: unknown tool 'kubectl' ignored"
  [ -x "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
}

@test "installDTTools: DT_TOOLS with only unknown entries installs nothing, with a hint" {
  source_functions
  pin_devtools
  DT_TOOLS="bogus" run installDTTools
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF "unknown tool 'bogus'"
  echo "$output" | grep -qF "nothing selected"
  [ ! -s "$CURL_LOG" ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
}

@test "installDTTools: the retired FRAMEWORK_DEVTOOLS is named, and does not switch anything" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  FRAMEWORK_DEVTOOLS=off run installDTTools dtctl
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF "FRAMEWORK_DEVTOOLS is retired"
  [ -x "$INSTALL_DIR/dtctl" ]
}

@test "installDevTools: deprecated alias warns and still installs" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  run installDevTools dtctl
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF "installDevTools is deprecated"
  [ -x "$INSTALL_DIR/dtctl" ]
}

@test "installDTTools: corrupt dtctl archive is refused, NOT fatal, Monaco still installs" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  corrupt_one_byte "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz"
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ -x "$INSTALL_DIR/monaco" ]
  echo "$output" | grep -q "MISMATCH"
  echo "$output" | grep -q "devtools (non-fatal): dtctl not installed"
}

@test "installDTTools: corrupt Monaco binary is refused, NOT fatal" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  corrupt_one_byte "$FIXTURES/monaco-linux-amd64"
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/monaco" ]
  [ -x "$INSTALL_DIR/dtctl" ]
  echo "$output" | grep -q "devtools (non-fatal): Monaco not installed"
}

@test "installDTTools: a failure is not counted as a container-creation error" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  rm -f "$FIXTURES"/dtctl_* "$FIXTURES"/dtui_* "$FIXTURES"/dtwiz_* "$FIXTURES"/monaco-*
  run installDTTools
  [ "$status" -eq 0 ]
  # Its real output holds tagged "failed" lines...
  echo "$output" | grep -i -E 'error|failed' | grep -qF 'devtools (non-fatal)'
  # ...and verifyContainerCreation's own filter drops every one of them.
  local left
  left=$(printf '%s\n' "$output" | grep -i -E 'error|failed' | _creationNoiseFilter || true)
  [ -z "$left" ]
}

@test "_creationNoiseFilter: drops a tagged devtools line, keeps an untagged real failure" {
  source_functions
  local tagged="devtools (non-fatal): [x| ERROR |t| dtctl: download of v9.9.9 failed  |"
  [ -z "$(printf '%s\n' "$tagged" | _creationNoiseFilter || true)" ]
  # Negative control: the same line without the tag is a real error and stays.
  [ -n "$(printf '%s\n' "[x| ERROR |t| dtctl: download of v9.9.9 failed  |" | _creationNoiseFilter || true)" ]
}

@test "verifyContainerCreation uses _creationNoiseFilter (the filter the tests exercise)" {
  grep -qF '"$raw_errors" | _creationNoiseFilter' "$BATS_TEST_DIRNAME/../../util/functions.sh"
}

@test "installDTTools: binaries matching the pinned sha256 + version are kept, not downloaded" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export DTCTL_PIN_BIN_SHA256_AMD64="$(fake_present dtctl 9.9.9)"
  export MONACO_PIN_BIN_SHA256_AMD64="$(fake_present monaco 9.9.9)"
  export DTUI_PIN_BIN_SHA256_AMD64="$(fake_present_dtui 9.9.9)"
  export DTWIZ_PIN_BIN_SHA256_AMD64="$(fake_present_dtwiz 9.9.9)"
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -s "$CURL_LOG" ]
  echo "$output" | grep -q "dtwiz v9.9.9 already present"
  echo "$output" | grep -q "dtctl v9.9.9 already present"
  echo "$output" | grep -q "dtui v9.9.9 already present"
  echo "$output" | grep -q "Monaco v9.9.9 already present"
}

@test "installDTTools: a present binary reporting the RIGHT version but other bytes is replaced" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  fake_present dtctl 9.9.9 >/dev/null     # says 9.9.9, but its sha256 is NOT the pin
  fake_present monaco 9.9.9 >/dev/null
  run installDTTools
  [ "$status" -eq 0 ]
  grep -q "dtctl_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  grep -q "monaco-linux-amd64" "$CURL_LOG"
  refute grep -q 'echo "dtctl version 9.9.9"' "$INSTALL_DIR/dtctl"
}

@test "installDTTools: a binary at a DIFFERENT version is replaced by the verified pin" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export DTCTL_PIN_BIN_SHA256_AMD64="$(fake_present dtctl 9.9.10)"   # bytes match, version does not
  run installDTTools
  [ "$status" -eq 0 ]
  grep -q "dtctl_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  refute grep -q 'echo "dtctl version 9.9.10"' "$INSTALL_DIR/dtctl"
}

@test "installDTTools: asset whose sha256 differs from the REVIEWED pin is refused (release file agrees)" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  # The release checksum files still match the assets: only the committed pin catches this.
  export DTCTL_PIN_SHA256_AMD64="$(printf '%064d' 1)" MONACO_PIN_SHA256_AMD64="$(printf '%064d' 2)"
  export DTUI_PIN_SHA256_AMD64="$(printf '%064d' 3)" DTWIZ_PIN_SHA256_AMD64="$(printf '%064d' 4)"
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  [ ! -e "$INSTALL_DIR/dtwiz" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
  [ "$(echo "$output" | grep -c "MISMATCH")" -eq 4 ]
}

@test "installDtctl: a version the repo overrode (not the pin) falls back to the release file, with a warning" {
  source_functions
  pin_devtools
  export DTCTL_VERSION=9.9.8
  cp "$FIXTURES/dtctl_9.9.9_linux_amd64.tar.gz" "$FIXTURES/dtctl_9.9.8_linux_amd64.tar.gz"
  (cd "$FIXTURES" && sha256sum dtctl_9.9.8_linux_amd64.tar.gz >> checksums.txt)
  run installDtctl
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  echo "$output" | grep -q "not the framework's pinned version"
}

@test "installDTTools: the framework's pinned version with NO pin for this arch is refused, no fallback" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  # The release checksum files are fine; only the committed per-arch pin is missing.
  export DTCTL_PIN_SHA256_AMD64="" MONACO_PIN_SHA256_AMD64="" DTUI_PIN_SHA256_AMD64="" DTWIZ_PIN_SHA256_AMD64=""
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  [ ! -e "$INSTALL_DIR/dtwiz" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
  [ "$(echo "$output" | grep -c "no reviewed sha256 is pinned for amd64 — refusing")" -eq 4 ]
  refute grep -q "Checksum OK" <<< "$output"
}

@test "variables.sh: committed pins are 64-hex for both tools and both arches" {
  local real="$BATS_TEST_DIRNAME/../../util/variables.sh" v
  for v in DTCTL_PIN_SHA256_AMD64 DTCTL_PIN_SHA256_ARM64 DTCTL_PIN_BIN_SHA256_AMD64 DTCTL_PIN_BIN_SHA256_ARM64 \
           MONACO_PIN_SHA256_AMD64 MONACO_PIN_SHA256_ARM64 \
           DTUI_PIN_SHA256_AMD64 DTUI_PIN_SHA256_ARM64 DTUI_PIN_BIN_SHA256_AMD64 DTUI_PIN_BIN_SHA256_ARM64 \
           DTWIZ_PIN_SHA256_AMD64 DTWIZ_PIN_SHA256_ARM64 DTWIZ_PIN_BIN_SHA256_AMD64 DTWIZ_PIN_BIN_SHA256_ARM64; do
    grep -qE "^$v=[0-9a-f]{64}$" "$real"
  done
}

@test "installDTTools: arm64 machine installs the arm64 assets against the arm64 pins" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export FAKE_UNAME_M=aarch64
  run installDTTools
  [ "$status" -eq 0 ]
  grep -q "dtctl_9.9.9_linux_arm64.tar.gz" "$CURL_LOG"
  grep -q "dtui_9.9.9_linux_arm64.tar.gz" "$CURL_LOG"
  grep -q "dtwiz_9.9.9_linux_arm64.tar.gz" "$CURL_LOG"
  grep -q "monaco-linux-arm64" "$CURL_LOG"
  refute grep -q "amd64" "$CURL_LOG"
  [ -x "$INSTALL_DIR/dtctl" ]
  [ -x "$INSTALL_DIR/dtui" ]
  [ -x "$INSTALL_DIR/monaco" ]
}

@test "_releaseArch: \$ARCH cannot override the machine (uname -m only)" {
  source_functions
  export FAKE_UNAME_M=aarch64
  ARCH=x86_64 run _releaseArch
  [ "$output" = "arm64" ]
  export FAKE_UNAME_M=x86_64
  ARCH=aarch64 run _releaseArch
  [ "$output" = "amd64" ]
}

@test "installDTTools: no passwordless sudo → sudo -n fails fast, non-fatal" {
  [ "$(id -u)" -ne 0 ] || skip "root can write anywhere: the sudo path is never taken"
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export SUDO_LOG="$TEST_DIR/sudo.log" SUBDIR="$INSTALL_DIR/locked"
  # A sudo that needs a password: -n fails at once, anything else would hang.
  printf '#!/bin/bash\necho "sudo $*" >> "$SUDO_LOG"\nif [ "$1" = "-n" ]; then echo "sudo: a password is required" >&2; exit 1; fi\nsleep 30; exit 1\n' > "$BIN/sudo"
  chmod +x "$BIN/sudo"
  mkdir -p "$SUBDIR"; chmod 0555 "$SUBDIR"
  DTCTL_INSTALL_DIR="$SUBDIR" MONACO_INSTALL_DIR="$SUBDIR" DTUI_INSTALL_DIR="$SUBDIR" DTWIZ_INSTALL_DIR="$SUBDIR" run timeout 20 bash -c \
    'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh; installDTTools'
  chmod 0755 "$SUBDIR"
  [ "$status" -eq 0 ]
  [ -s "$SUDO_LOG" ]
  refute grep -qv '^sudo -n ' "$SUDO_LOG"
  echo "$output" | grep -q "devtools (non-fatal): dtctl not installed"
  echo "$output" | grep -q "devtools (non-fatal): dtui not installed"
  echo "$output" | grep -q "devtools (non-fatal): dtwiz not installed"
  echo "$output" | grep -q "devtools (non-fatal): Monaco not installed"
}

@test "_removeBinary uses sudo -n for a non-writable directory" {
  [ "$(id -u)" -ne 0 ] || skip "root can write anywhere: the sudo path is never taken"
  source_functions
  export SUDO_LOG="$TEST_DIR/sudo.log" SUBDIR="$INSTALL_DIR/locked"
  printf '#!/bin/bash\necho "sudo $*" >> "$SUDO_LOG"; [ "$1" = "-n" ] || sleep 30; exit 1\n' > "$BIN/sudo"
  chmod +x "$BIN/sudo"
  mkdir -p "$SUBDIR"; touch "$SUBDIR/dtctl"; chmod 0555 "$SUBDIR"
  run timeout 10 bash -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh; _removeBinary "$SUBDIR/dtctl"'
  chmod 0755 "$SUBDIR"
  [ "$status" -ne 124 ]
  grep -q '^sudo -n rm -f ' "$SUDO_LOG"
}

@test "installDTTools: every download has --connect-timeout 10 and fits one time budget" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export CURL_ARGS_LOG="$TEST_DIR/curl-args.log" DEVTOOLS_TIME_BUDGET=60
  run installDTTools
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$CURL_ARGS_LOG")" -eq 8 ]
  refute grep -v -- "--connect-timeout 10 " "$CURL_ARGS_LOG"
  local mt
  for mt in $(grep -o -- "--max-time [0-9]*" "$CURL_ARGS_LOG" | awk '{print $2}'); do
    [ "$mt" -le 60 ]
  done
}

@test "installDTTools: a non-numeric DEVTOOLS_TIME_BUDGET falls back to 180 s" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export CURL_ARGS_LOG="$TEST_DIR/curl-args.log"
  local b
  for b in abc "1+1" "-5" "60s"; do
    : > "$CURL_ARGS_LOG"; rm -f "$INSTALL_DIR/dtctl" "$INSTALL_DIR/monaco"
    DEVTOOLS_TIME_BUDGET="$b" run installDTTools
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "DEVTOOLS_TIME_BUDGET '$b' is not a number of seconds — using 180"
    [ -x "$INSTALL_DIR/dtctl" ]
    [ -x "$INSTALL_DIR/monaco" ]
    # max-time is the per-file cap (120/30), never more than the 180 s default.
    refute grep -E -- "--max-time (1[89][0-9]|[2-9][0-9][0-9])" "$CURL_ARGS_LOG"
  done
}

@test "installDTTools: DEVTOOLS_TIME_BUDGET is base 10 and capped at 900 s" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  export CURL_ARGS_LOG="$TEST_DIR/curl-args.log"
  # 08 / 09 are invalid octal: base-10 parsing must take them as 8 / 9 s.
  : > "$CURL_ARGS_LOG"
  DEVTOOLS_TIME_BUDGET=08 run installDTTools
  [ "$status" -eq 0 ]
  refute grep -q "value too great for base\|not a number" <<< "$output"
  grep -q -- "--max-time [0-8] " "$CURL_ARGS_LOG"
  refute grep -E -- "--max-time (9|[1-9][0-9]+) " "$CURL_ARGS_LOG"
  # 20 digits overflow 64-bit arithmetic: 2^64 wraps to 0, which would leave
  # a budget of 0 and download nothing. Capped to 900 BEFORE any math.
  local b
  for b in 18446744073709551616 99999999999999999999 1000; do
    rm -f "$INSTALL_DIR/dtctl" "$INSTALL_DIR/monaco"
    DEVTOOLS_TIME_BUDGET="$b" run installDTTools
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "DEVTOOLS_TIME_BUDGET '$b' is above the 900 s cap — using 900"
    [ -x "$INSTALL_DIR/dtctl" ]
    [ -x "$INSTALL_DIR/monaco" ]
  done
}

@test "installDTTools: exhausted time budget downloads nothing, non-fatal" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  DEVTOOLS_TIME_BUDGET=0 run installDTTools
  [ "$status" -eq 0 ]
  [ ! -s "$CURL_LOG" ]
  echo "$output" | grep -q "time budget exhausted"
  echo "$output" | grep -q "devtools (non-fatal): dtctl not installed"
  echo "$output" | grep -q "devtools (non-fatal): dtui not installed"
  echo "$output" | grep -q "devtools (non-fatal): dtwiz not installed"
  echo "$output" | grep -q "devtools (non-fatal): Monaco not installed"
}

@test "installDtctl / installDtui / installMonaco: a failing mktemp refuses, no download" {
  source_functions
  pin_devtools
  printf '#!/bin/bash\nexit 1\n' > "$BIN/mktemp"; chmod +x "$BIN/mktemp"
  run installDtctl
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "could not create a temporary directory"
  run installDtui
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "dtui: could not create a temporary directory"
  run installDtwiz
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "dtwiz: could not create a temporary directory"
  run installMonaco
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "could not create a temporary directory"
  refute grep -q "releases/download" "$CURL_LOG"
}

# A fake dtctl that echoes both token values from its environment.
fake_echoing_dtctl() {
  printf '#!/bin/bash\necho "debug: token=$DT_DTCTL_TOKEN monaco=$DT_MONACO_TOKEN"\nexit "${1:-0}"\n' > "$INSTALL_DIR/dtctl"
  chmod +x "$INSTALL_DIR/dtctl"
}

@test "_devToolStep: a child echoing the token has the value masked in the replay" {
  source_functions
  fake_echoing_dtctl
  run _devToolStep dtctl "$INSTALL_DIR/dtctl" 0
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF "debug: token=<redacted> monaco=<redacted>"
  no_sentinel_anywhere
}

@test "_devToolStep: the token is masked on the FAILURE replay too" {
  source_functions
  fake_echoing_dtctl
  run _devToolStep dtctl "$INSTALL_DIR/dtctl" 1
  [ "$status" -eq 1 ]
  echo "$output" | grep -qF "devtools (non-fatal): debug: token=<redacted> monaco=<redacted>"
  no_sentinel_anywhere
}

@test "enableDtctl: config left read-only, a later dtctl config write fails without leaking; re-run works" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores file modes"
  source_functions
  run enableDtctl
  [ "$status" -eq 0 ]
  local cfg="$XDG_CONFIG_HOME/dtctl/config"
  [ ! -w "$cfg" ]
  run "$INSTALL_DIR/dtctl" config use-context enablement
  [ "$status" -ne 0 ]
  refute grep -q "SENTINEL" "$cfg"
  run enableDtctl
  [ "$status" -eq 0 ]
  [ ! -w "$cfg" ]
  grep -qF 'token: ${DT_DTCTL_TOKEN}' "$cfg"
}

@test "enableDtctl: every dtctl config write runs WITHOUT the token in its environment" {
  source_functions
  stub_set DTCTL_STUB_WRITE_ENV=1
  run enableDtctl
  [ "$status" -eq 0 ]
  grep -qF 'token: ${DT_DTCTL_TOKEN}' "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "enableDtctl: another context's \${OTHER} reference is blanked, its VALUE never reaches disk" {
  source_functions
  export OTHER_TOKEN="dt0s16.SENTINELOTHER.secretpart"
  mkdir -p "$XDG_CONFIG_HOME/dtctl"
  printf '    - name: mine\n      token: ${OTHER_TOKEN}\n' > "$XDG_CONFIG_HOME/dtctl/config"
  run enableDtctl
  [ "$status" -eq 0 ]
  grep -qF 'token: ${DT_DTCTL_TOKEN}' "$XDG_CONFIG_HOME/dtctl/config"
  refute grep -qF 'token: ${OTHER_TOKEN}' "$XDG_CONFIG_HOME/dtctl/config"
  no_sentinel_anywhere
}

@test "enableDtctl never points the learner at 'dtctl config view' (prints the resolved token)" {
  source_functions
  run enableDtctl
  [ "$status" -eq 0 ]
  refute grep -q "config view" <<< "$output"
  echo "$output" | grep -q "re-run enableDtctl"
}

@test "_maskTokens works under zsh (the learner's shell)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  run zsh -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null; _maskTokens "a $DT_DTCTL_TOKEN b $DT_MONACO_TOKEN c"'
  [ "$status" -eq 0 ]
  [ "$output" = "a <redacted> b <redacted> c" ]
}

@test "finalizePostCreation does NOT install the Dynatrace tools (opt-in, not every repo)" {
  source_functions
  installDTTools() { echo "INSTALL_DTTOOLS_RAN"; }
  installDevTools() { echo "INSTALL_DTTOOLS_RAN"; }
  verifyContainerCreation() { :; }
  postCodespaceTracker() { :; }
  DT_TOOLS=all CODESPACE_NAME="learner" run finalizePostCreation
  refute grep -q "INSTALL_DTTOOLS_RAN" <<< "$output"
}

# setUpTerminal with everything but the DT tools decision stubbed out.
run_setUpTerminal() {
  source_functions
  ensureDockerGroupAccess() { :; }
  bindFunctionsInShell() { :; }
  setupAliases() { :; }
  installCodespaceSSH() { :; }
  git() { :; }
  cp() { :; }
  installDTTools() { echo "INSTALL_DTTOOLS_RAN args=[$*]"; }
  run setUpTerminal
}

@test "setUpTerminal installs the Dynatrace tools when the repo opts in (DT_TOOLS)" {
  export DT_TOOLS="dtctl,monaco"
  run_setUpTerminal
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "INSTALL_DTTOOLS_RAN"
  refute grep -qF "Type 'installDTTools'" <<< "$output"
}

@test "setUpTerminal does NOT install them without DT_TOOLS — prints the hint instead" {
  unset DT_TOOLS
  run_setUpTerminal
  [ "$status" -eq 0 ]
  refute grep -q "INSTALL_DTTOOLS_RAN" <<< "$output"
  echo "$output" | grep -qF "Type 'installDTTools' to install dtctl, dtui, dtwiz + Monaco"
}

@test "setUpTerminal installs them BEFORE the long setup (right after the MCP hint)" {
  local f="$BATS_TEST_DIRNAME/../../util/functions.sh" body
  body=$(sed -n '/^setUpTerminal(){/,/^}/p' "$f")
  # installDTTools comes after bindFunctionsInShell and before installCodespaceSSH.
  local b i c
  b=$(grep -n "bindFunctionsInShell" <<< "$body" | head -1 | cut -d: -f1)
  i=$(grep -n "installDTTools$" <<< "$body" | head -1 | cut -d: -f1)
  c=$(grep -n "installCodespaceSSH$" <<< "$body" | head -1 | cut -d: -f1)
  [ -n "$b" ] && [ -n "$i" ] && [ -n "$c" ]
  [ "$b" -lt "$i" ] && [ "$i" -lt "$c" ]
}

@test "post-create.sh: setUpTerminal runs before startCluster (tools exist for every later step)" {
  local pc="$BATS_TEST_DIRNAME/../../post-create.sh" s k
  s=$(grep -n "^setUpTerminal" "$pc" | cut -d: -f1)
  k=$(grep -n "^startCluster" "$pc" | cut -d: -f1)
  [ -n "$s" ] && [ -n "$k" ] && [ "$s" -lt "$k" ]
}

@test "variables.sh pins DTCTL_VERSION, DTUI_VERSION and MONACO_VERSION to x.y.z (never 'latest')" {
  source_functions
  local real="$BATS_TEST_DIRNAME/../../util/variables.sh" d m u
  d=$(sed -n 's/^DTCTL_PIN_VERSION=//p' "$real")
  m=$(sed -n 's/^MONACO_PIN_VERSION=//p' "$real")
  u=$(sed -n 's/^DTUI_PIN_VERSION=//p' "$real")
  local w; w=$(sed -n 's/^DTWIZ_PIN_VERSION=//p' "$real")
  grep -qxF 'DTWIZ_VERSION="${DTWIZ_VERSION:-$DTWIZ_PIN_VERSION}"' "$real"
  _isVersion "$w"
  grep -qxF 'DTCTL_VERSION="${DTCTL_VERSION:-$DTCTL_PIN_VERSION}"' "$real"
  grep -qxF 'MONACO_VERSION="${MONACO_VERSION:-$MONACO_PIN_VERSION}"' "$real"
  grep -qxF 'DTUI_VERSION="${DTUI_VERSION:-$DTUI_PIN_VERSION}"' "$real"
  _isVersion "$d"
  _isVersion "$m"
  _isVersion "$u"
}

# ── RUM frontends: rum-frontends.txt (ENH-130 M5) ────────────────────────────

@test "deployMonaco: rum-frontends.txt creates the seat's frontend, exports its classic id to Monaco, prints every call" {
  source_functions
  rum_project tenant
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 1 ]
  # name unique per seat (the job), display names the learner and the job
  grep -q "|todoapp-job123abc|" "$RUM_STATE"
  grep -qx "TODOApp learner-ab12 (job123abc)" "$TEST_DIR/display"
  local aid; aid=$(cut -d'|' -f3 "$RUM_STATE")
  # Monaco ran with the CLASSIC id (APPLICATION-…) under <ENV_VAR>, never the FRONTEND id
  grep "^monaco deploy" "$MONACO_LOG" | grep -q "rum=$aid$"
  grep -qx "TODO_RUM_APP_ID|todoapp-job123abc|FRONTEND-[0-9A-F]*|$aid" "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state"
  # ...and with the FRONTEND id under <ENV_VAR>_FRONTEND (what a frontend health alert takes)
  local fid; fid=$(cut -d'|' -f3 "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state")
  [[ "$fid" =~ ^FRONTEND-[0-9A-F]+$ ]]
  grep "^monaco deploy" "$MONACO_LOG" | grep -q "| rumf=$fid | rum=$aid$"
  echo "$output" | grep -q "TODO_RUM_APP_ID_FRONTEND=$fid"
  echo "$output" | grep -q "Dynatrace API: POST /platform/rum/v1/frontends"
  echo "$output" | grep -q "Dynatrace API: GET /platform/classic/environment-api/v2/settings/objects?schemaIds=builtin:rum.frontend.name"
  echo "$output" | grep -q "RUM frontend(s) undeployMonaco also deletes: todoapp-job123abc"
  # the token reached the API only through the header FILE, never curl's argv
  refute grep -q SENTINEL "$RUM_ARGS_LOG"
  no_sentinel_anywhere
}

@test "deployMonaco: create waits until Smartscape knows the new FRONTEND before Monaco runs" {
  source_functions
  rum_project tenant
  RUM_FAKE_SMARTSCAPE_LAG=2 run deployMonaco tenant
  [ "$status" -eq 0 ]
  local fid; fid=$(cut -d'|' -f3 "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state")
  echo "$output" | grep -q "DQL: smartscapeNodes FRONTEND | filter id == toSmartscapeId(\"$fid\")"
  # asked twice while lagging, found on the third ask, and only then Monaco ran
  [ "$(rum_count POST /platform/storage/query/v1/query:execute)" -eq 3 ]
  [ "$(echo "$output" | grep -c "not in Smartscape yet — asking again")" -eq 2 ]
  local last; last=$(grep -n "^POST /platform/storage/query/v1/query:execute" "$RUM_LOG" | tail -1 | cut -d: -f1)
  [ "$last" -gt "$(grep -n "^POST /platform/rum/v1/frontends" "$RUM_LOG" | cut -d: -f1)" ]
  grep "^monaco deploy" "$MONACO_LOG" | grep -q "| rumf=$fid | rum=APPLICATION-"
  refute grep -q "a config that names" <<< "$output"
}

@test "deployMonaco: create whose FRONTEND outlasts the Smartscape wait still deploys with the classic id, and warns" {
  source_functions
  rum_project tenant
  RUM_FAKE_SMARTSCAPE_EMPTY=1 RUM_SMARTSCAPE_WAIT=0 run deployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "is not in Smartscape yet — a config that names TODO_RUM_APP_ID_FRONTEND may be refused"
  grep "^monaco deploy" "$MONACO_LOG" | grep -q "rum=APPLICATION-"
}

@test "deployMonaco: a re-deploy reuses the seat's frontend — no second POST (a second POST adds another classic app)" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  local aid; aid=$(cut -d'|' -f3 "$RUM_STATE")
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 1 ]
  [ "$(wc -l < "$RUM_STATE")" -eq 1 ]
  echo "$output" | grep -q "reusing FRONTEND-"
  [ "$(grep -c "^monaco deploy.*rum=$aid$" "$MONACO_LOG")" -eq 2 ]
}

@test "deployMonaco: reuse without the run dir finds the frontend through Smartscape" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  rm -rf "$FAKE_REPO/.devcontainer/.monaco"
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 1 ]
  [ "$(rum_count POST /platform/storage/query/v1/query:execute)" -ge 1 ]
  echo "$output" | grep -q 'DQL: smartscapeNodes FRONTEND | filter frontend.name == "todoapp-job123abc"'
  echo "$output" | grep -q "reusing FRONTEND-"
}

@test "deployMonaco: two seats of one learner (same session, other job) get two frontends" {
  source_functions
  rum_project tenant
  MONACO_RUN_DIR="$TEST_DIR/a" ORBITAL_JOB_ID=jobA run deployMonaco tenant
  [ "$status" -eq 0 ]
  MONACO_RUN_DIR="$TEST_DIR/b" ORBITAL_JOB_ID=jobB run deployMonaco tenant
  [ "$status" -eq 0 ]
  grep -q "|todoapp-joba|" "$RUM_STATE"
  grep -q "|todoapp-jobb|" "$RUM_STATE"
}

@test "deployMonaco: frontend exists but Smartscape has no live node — refuses, creates none, Monaco never runs" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  rm -rf "$FAKE_REPO/.devcontainer/.monaco"; : > "$MONACO_LOG"
  RUM_FAKE_SMARTSCAPE_EMPTY=1 RUM_SMARTSCAPE_WAIT=0 run deployMonaco tenant
  [ "$status" -ne 0 ]
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 1 ]
  echo "$output" | grep -q "not creating another"
  refute grep -q "^monaco deploy" "$MONACO_LOG"
}

@test "deployMonaco: 403 on create names the missing scope, Monaco never runs" {
  source_functions
  rum_project tenant
  RUM_FAKE_CREATE_CODE=403 run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "rum:frontends:write"
  [ ! -e "$MONACO_LOG" ] || refute grep -q "^monaco deploy" "$MONACO_LOG"
}

@test "deployMonaco: unreadable settings is not 'no frontend' — no POST" {
  source_functions
  rum_project tenant
  RUM_FAKE_SETTINGS_CODE=403 run deployMonaco tenant
  [ "$status" -ne 0 ]
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 0 ]
  echo "$output" | grep -q "reading builtin:rum.frontend.name failed (HTTP 403)"
}

@test "deployMonaco: a malformed rum-frontends.txt line is refused before any API call" {
  source_functions
  rum_project tenant
  echo "todo-app Bad_Name" > "$FAKE_REPO/monaco/tenant/rum-frontends.txt"
  run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "is not '<ENV_VAR> <name> <display name>'"
  [ ! -s "$RUM_LOG" ]
}

@test "deployMonaco: no rum-frontends.txt makes no tenant API call (unchanged behaviour)" {
  source_functions
  make_monaco_project tenant
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ ! -s "$RUM_LOG" ]
}

@test "undeployMonaco: deletes the frontend AFTER monaco delete and proves it gone by re-reading it" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  local aid fid; fid=$(cut -d'|' -f1 "$RUM_STATE"); aid=$(cut -d'|' -f3 "$RUM_STATE")
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  [ ! -s "$RUM_STATE" ]
  [ "$(cat "$TEST_DIR/deleted-after-monaco")" = yes ]
  echo "$output" | grep -q "Dynatrace API: DELETE /platform/rum/v1/frontends/$fid"
  grep -q "^GET /platform/classic/environment-api/v2/settings/objects?schemaIds=builtin:rum.frontend.name&scopes=$aid" "$RUM_LOG"
  echo "$output" | grep -q "verified gone: $aid"
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
  no_sentinel_anywhere
}

@test "undeployMonaco: a DELETE that answers 204 but leaves the frontend is NOT gone — fails, keeps the state" {
  # The negative control for "204 is not proof": the re-read must catch it.
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  RUM_FAKE_DELETE_LIES=1 run undeployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "still exists after 9 DELETEs"
  [ -s "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state" ]
  [ -s "$RUM_STATE" ]
  # monaco's part is done; only the frontend is left for the next run
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml" ]
  RUM_FAKE_DELETE_LIES= run undeployMonaco tenant
  [ "$status" -eq 0 ]
  [ ! -s "$RUM_STATE" ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
}

@test "undeployMonaco: a just-created frontend whose first DELETEs are no-ops (PVF: 200) is retried until gone" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  RUM_FAKE_DELETE_NOOPS=2 run undeployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(rum_count DELETE /platform/rum/v1/frontends/)" -eq 3 ]
  echo "$output" | grep -q "still there after DELETE answered 200"
  [ ! -s "$RUM_STATE" ]
}

@test "undeployMonaco: a frontend already gone (404) is proven gone by the re-read, not by the 404" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  : > "$RUM_STATE"
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "verified gone: .*(DELETE answered 404)"
}

@test "deployMonaco failing after the create keeps the frontend recorded; undeployMonaco still deletes it" {
  source_functions
  rum_project tenant
  MONACO_STUB_NO_DELETEFILE=1 run deployMonaco tenant
  [ "$status" -ne 0 ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml" ]
  [ -s "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state" ]
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  [ ! -s "$RUM_STATE" ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
}

@test "deployMonaco -h / undeployMonaco -h document the RUM frontend step, call nothing" {
  source_functions
  rum_project tenant
  run deployMonaco -h
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "rum-frontends.txt"
  echo "$output" | grep -q "POST /platform/rum/v1/frontends"
  echo "$output" | grep -q "rum:frontends:write"
  run undeployMonaco -h
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "DELETE /platform/rum/v1/frontends/<FRONTEND id>"
  echo "$output" | grep -q "PROVES it gone"
  [ ! -s "$RUM_LOG" ]
}

@test "RUM frontend deploy + undeploy work under zsh (the learner's shell)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  rum_project tenant
  run zsh -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null; deployMonaco tenant && echo "APP=$TODO_RUM_APP_ID FE=$TODO_RUM_APP_ID_FRONTEND" && undeployMonaco tenant && echo "AFTER=${TODO_RUM_APP_ID:-unset} ${TODO_RUM_APP_ID_FRONTEND:-unset}"'
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE "^APP=APPLICATION-[0-9A-F]+ FE=FRONTEND-[0-9A-F]+$"
  echo "$output" | grep -q "^AFTER=unset unset$"
  [ ! -s "$RUM_STATE" ]
}

# ── R2 (orch review of #195): nothing is dropped from the state without evidence ──

@test "undeployMonaco: unknown classic id + by-name listing lags — not proven gone, keeps the state, rc!=0" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  local st="$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state"
  sed -i -E 's/\|APPLICATION-[0-9A-F]+$/|/' "$st"
  RUM_FAKE_SETTINGS_LAG=1 run undeployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "not proven gone"
  refute grep -q "verified" <<< "$output"
  [ "$(rum_count DELETE /platform/rum/v1/frontends/)" -eq 0 ]
  grep -q "^TODO_RUM_APP_ID|todoapp-job123abc|FRONTEND-" "$st"
  [ -s "$RUM_STATE" ]
  # once the listing catches up the same line resolves and is deleted
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "resolved: FRONTEND-"
  [ ! -s "$RUM_STATE" ]
}

@test "undeployMonaco: unknown classic id, two classic apps and no Smartscape node — kept, rc!=0" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  local st="$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state" fid
  fid=$(cut -d'|' -f1 "$RUM_STATE")
  echo "$fid|todoapp-job123abc|APPLICATION-00000000000BEEF1" >> "$RUM_STATE"
  sed -i -E 's/\|APPLICATION-[0-9A-F]+$/|/' "$st"
  RUM_FAKE_SMARTSCAPE_EMPTY=1 RUM_SMARTSCAPE_WAIT=0 run undeployMonaco tenant
  [ "$status" -ne 0 ]
  [ "$(rum_count DELETE /platform/rum/v1/frontends/)" -eq 0 ]
  grep -q "^TODO_RUM_APP_ID|todoapp-job123abc|$fid|" "$st"
}

@test "undeployMonaco: 403 on the settings re-read — not proven gone, keeps the state, rc!=0" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  RUM_FAKE_SETTINGS_CODE=403 run undeployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "could not re-read .* (HTTP 403)"
  [ -s "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state" ]
}

@test "undeployMonaco: 403 resolving a line with no classic id — kept, rc!=0" {
  source_functions
  rum_project tenant
  deployMonaco tenant >/dev/null
  local st="$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state"
  sed -i -E 's/\|APPLICATION-[0-9A-F]+$/|/' "$st"
  RUM_FAKE_SETTINGS_CODE=403 run undeployMonaco tenant
  [ "$status" -ne 0 ]
  [ "$(rum_count DELETE /platform/rum/v1/frontends/)" -eq 0 ]
  grep -q "^TODO_RUM_APP_ID|todoapp-job123abc|FRONTEND-" "$st"
}

@test "deployMonaco: a create whose answer is lost (504) stays pending; undeployMonaco finds it by name and deletes it" {
  source_functions
  rum_project tenant
  local st="$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state"
  RUM_FAKE_CREATE_THEN=504 run deployMonaco tenant
  [ "$status" -ne 0 ]
  [ -s "$RUM_STATE" ]                                       # it was created
  grep -qx "TODO_RUM_APP_ID|todoapp-job123abc||" "$st"      # and is pending
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "pending create"
  echo "$output" | grep -q "resolved: FRONTEND-"
  [ ! -s "$RUM_STATE" ]
  [ ! -e "$st" ]
}

@test "deployMonaco: a re-deploy after a lost answer reuses the frontend and leaves ONE state line" {
  source_functions
  rum_project tenant
  local st="$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state"
  RUM_FAKE_CREATE_THEN=504 deployMonaco tenant >/dev/null || true
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 1 ]
  [ "$(wc -l < "$st")" -eq 1 ]
  grep -qE "^TODO_RUM_APP_ID\|todoapp-job123abc\|FRONTEND-[0-9A-F]+\|APPLICATION-[0-9A-F]+$" "$st"
}

@test "deployMonaco: a refused create (403) leaves no pending line" {
  source_functions
  rum_project tenant
  RUM_FAKE_CREATE_CODE=403 run deployMonaco tenant
  [ "$status" -ne 0 ]
  [ ! -s "$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state" ]
}

@test "undeployMonaco: a pending line with nothing by that name in 3 complete listings is dropped" {
  source_functions
  rum_project tenant
  local st="$FAKE_REPO/.devcontainer/.monaco/tenant/rum-frontends.state"
  mkdir -p "$(dirname "$st")"
  echo "TODO_RUM_APP_ID|todoapp-job123abc||" > "$st"
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(rum_count GET /platform/classic/environment-api/v2/settings/objects)" -eq 3 ]
  echo "$output" | grep -q "the create never landed"
  [ ! -e "$st" ]
}

@test "deployMonaco: a settings listing whose nextPageKey repeats is incomplete — fails, no POST" {
  source_functions
  rum_project tenant
  RUM_FAKE_PAGE_LOOP=1 run deployMonaco tenant
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "nextPageKey repeated"
  [ "$(rum_count POST /platform/rum/v1/frontends)" -eq 0 ]
  [ "$(rum_count GET /platform/classic/environment-api/v2/settings/objects)" -eq 2 ]
}

@test "_rumAppIdsByName: page cap — more than RUM_MAX_PAGES pages fails" {
  source_functions
  rum_project tenant
  export DT_ENVIRONMENT DT_MONACO_TOKEN
  RUM_FAKE_PAGE_LOOP=1 RUM_MAX_PAGES=1 run _rumAppIdsByName todoapp-x
  [ "$status" -ne 0 ]
  echo "$output" | grep -q "more than 1 pages"
}

@test "deployMonaco: rum-frontends.txt may not name a reserved variable" {
  source_functions
  rum_project tenant
  local v
  for v in DT_MONACO_TOKEN PATH HOME KUBECONFIG LEARNER_PREFIX MY_API_KEY; do
    echo "$v todoapp TODOApp" > "$FAKE_REPO/monaco/tenant/rum-frontends.txt"
    run deployMonaco tenant
    [ "$status" -ne 0 ]
    echo "$output" | grep -q "'$v' is a reserved name"
  done
  [ ! -s "$RUM_LOG" ]
}

# ── 157: a trashed document keeps its id; every command is printed ───────────
# Monaco's document id is derived from <project>:document:<configId>. After an
# undeploy the document sits in the trash (no purge scope, ENH-114) and still
# holds that id, so the redeploy's create answered 409 on PVF. The fix: the
# next deploy moves to project <repo>-<session>-g<N>, and with it fresh ids.

project_in_manifest() {
  sed -n 's/^  - name: //p' "$FAKE_REPO/.devcontainer/.monaco/$1/manifest.yaml" | head -1
}

@test "157: deploy → undeploy (document left in trash) → deploy uses a new project, so new document ids" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12" ]
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403-real.txt" run undeployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "next deployMonaco tenant uses a new project name (-g1)"
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g1" ]
  # a redeploy WITHOUT an undeploy keeps the project: it updates in place
  deployMonaco tenant >/dev/null
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g1" ]
  # the second round moves on again
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403-real.txt" run undeployMonaco tenant
  [ "$status" -eq 0 ]
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g2" ]
  # the generation is per phase
  make_monaco_project env
  deployMonaco env >/dev/null
  [ "$(project_in_manifest env)" = "test-enablement-learner-ab12" ]
}

@test "157 control: an undeploy that left nothing in the trash keeps the project name" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  deployMonaco tenant >/dev/null
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12" ]
}

@test "157 control: a failed undeploy (not only trash) does not move the project" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  MONACO_STUB_RC=1 MONACO_STUB_DELETE_OUTPUT="$MONACO_OUT/delete-trash-403-and-document-403.txt" run undeployMonaco tenant
  [ "$status" -ne 0 ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation" ]
}

@test "157/394/404: with the bound at 1, a deploy that keeps meeting the 409 (real PVF output) retries ONCE, then explains and moves on" {
  source_functions
  make_monaco_project tenant
  MONACO_TRASH_MAX_STEPS=1 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "falling back to a new project name, test-enablement-learner-ab12-g1"
  echo "$output" | grep -q "even after 1 automatic retry (the last attempt was -g1)"
  echo "$output" | grep -q "new project name, test-enablement-learner-ab12-g2"
  echo "$output" | grep -q "Run again: deployMonaco tenant"
  # exactly one automatic retry: two monaco deploys, not a loop
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 2 ]
  # monaco's own output is still shown
  echo "$output" | grep -q 'id already exists: monaco-'
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g2" ]
  # the failed attempts' delete entries are kept (merged), so undeploy still reaches them
  [ -f "$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml" ]
}

@test "157 control: any other deploy failure is not called a trash collision and keeps the project" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/delete-document-403.txt" run deployMonaco tenant
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "monaco deploy of monaco/tenant failed"
  ! echo "$output" | grep -q "tenant's trash"
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation" ]
}

@test "157: deployMonaco prints each monaco command before running it, variables by NAME" {
  source_functions
  make_monaco_project tenant
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF '→ cd .devcontainer/.monaco/tenant'
  echo "$output" | grep -qF '→ LEARNER_PREFIX=$DT_SESSION_ID LEARNER_KEY=$DT_SESSION_ID monaco generate deletefile manifest.yaml -o . --file delete.yaml'
  echo "$output" | grep -qF '→ LEARNER_PREFIX=$DT_SESSION_ID LEARNER_KEY=$DT_SESSION_ID monaco deploy manifest.yaml -e learner'
  echo "$output" | grep -qF 'token from $DT_MONACO_TOKEN, by name'
  # printed BEFORE it ran: the deploy line precedes monaco's success
  [ "$(echo "$output" | grep -nF 'monaco deploy manifest.yaml' | head -1 | cut -d: -f1)" -lt "$(echo "$output" | grep -n 'deployed — to undo' | cut -d: -f1)" ]
  # and the printed commands are the ones that ran
  sed -n 1p "$MONACO_LOG" | grep -q "^monaco generate deletefile manifest.yaml -o . --file delete.yaml"
  sed -n 2p "$MONACO_LOG" | grep -q "^monaco deploy manifest.yaml -e learner"
  ! echo "$output" | grep -F '→' | grep -q "learner-ab12"
  no_sentinel_anywhere
}

@test "157: undeployMonaco prints the monaco delete command" {
  source_functions
  make_monaco_project tenant
  deployMonaco tenant >/dev/null
  run undeployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF '→ monaco delete --manifest manifest.yaml --file delete.yaml -e learner'
  grep -q "^monaco delete --manifest manifest.yaml --file delete.yaml -e learner" "$MONACO_LOG"
  no_sentinel_anywhere
}

@test "157: enableDtctl prints the dtctl config commands; the token as a \${NAME} reference" {
  source_functions
  run enableDtctl
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF '→ dtctl config set-context enablement --environment $DT_ENVIRONMENT --token-ref enablement --safety-level readonly'
  echo "$output" | grep -qF '→ dtctl config use-context enablement'
  echo "$output" | grep -qF "→ dtctl config set-credentials enablement --token '\${DT_DTCTL_TOKEN}'"
  ! echo "$output" | grep -F '→' | grep -q "abc12345"
  no_sentinel_anywhere
}

@test "157: the 409 path and the generation work under zsh (the learner's shell)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  make_monaco_project tenant
  run zsh -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null
    MONACO_TRASH_MAX_STEPS=1 DOC_FAKE_RESTORE_CODE=403 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="'"$MONACO_OUT"'/deploy-document-409-real.txt" deployMonaco tenant; echo "RC1=$?"
    deployMonaco tenant >/dev/null; echo "RC2=$?"'
  echo "$output" | grep -q "^RC1=1"
  echo "$output" | grep -q "^RC2=0"
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g2" ]
}

# ── 394: a 409 restores the trashed documents and updates them in place ──────
# The seat token carries document:trash.documents:restore (app B2). Restore is
# owner-only, so it revives only what the token's own principal created. SRO
# answered 204 (probe 394, 2026-12-10); PVF answered 403 "Forbidden" because
# the mint client's owner lacks the IAM permission — that is the fallback path.

restore_calls() { cat "$RUM_LOG" 2>/dev/null | grep -c '^POST /platform/document/v1/trash/documents/.*/restore$' || true; }

@test "394: 409 for two trashed documents → both restored → redeployed in place, one WARN per document" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_DEPLOY_FAIL_TIMES=1 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-two.txt" run deployMonaco tenant
  [ "$status" -eq 0 ]
  # exactly the two ids monaco named, nothing else
  [ "$(restore_calls)" -eq 2 ]
  grep -qx 'POST /platform/document/v1/trash/documents/monaco-03eaa7f6-b79a-3504-95ea-5dc2edb7ba90/restore' "$RUM_LOG"
  grep -qx 'POST /platform/document/v1/trash/documents/monaco-5b1e0c2d-7f3a-3c41-9e2b-0a8d4c6f1e77/restore' "$RUM_LOG"
  echo "$output" | grep -q "2 document id(s) still held by the tenant's trash"
  echo "$output" | grep -q "'Dashboard 03eaa7f6' (monaco-03eaa7f6-b79a-3504-95ea-5dc2edb7ba90) was in the trash from an earlier deploy: restored and updated in place"
  echo "$output" | grep -q "'Dashboard 5b1e0c2d' (monaco-5b1e0c2d-7f3a-3c41-9e2b-0a8d4c6f1e77) was in the trash from an earlier deploy: restored and updated in place"
  [ "$(echo "$output" | grep -c 'restored and updated in place')" -eq 2 ]
  # same project, same ids: no generation bump
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12" ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation" ]
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 2 ]
  echo "$output" | grep -qF '# again, after the restore'
  echo "$output" | grep -q "deployed — to undo"
  ! echo "$output" | grep -q "falling back"
  ! echo "$output" | grep -q "landed on generation"
  no_sentinel_anywhere
}

@test "394: restore refused with PVF's real 403 → new generation, ONE automatic retry, WARN names the refusal" {
  source_functions
  make_monaco_project tenant
  DOC_FAKE_RESTORE_CODE=403 MONACO_STUB_DEPLOY_FAIL_TIMES=1 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-two.txt" run deployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "restore refused: monaco-03eaa7f6-b79a-3504-95ea-5dc2edb7ba90 (HTTP 403), monaco-5b1e0c2d-7f3a-3c41-9e2b-0a8d4c6f1e77 (HTTP 403)"
  echo "$output" | grep -q "document:trash.documents:restore on the token, and the token's owner must hold that permission too"
  echo "$output" | grep -q "falling back to a new project name, test-enablement-learner-ab12-g1"
  ! echo "$output" | grep -q "restored and updated in place"
  ! echo "$output" | grep -q "Run again"
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g1" ]
  [ "$(cat "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation")" = 1 ]
  # first deploy + the one retry; a refused restore never redeploys in place
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 2 ]
  no_sentinel_anywhere
}

@test "394: restore ok but the redeploy still meets a 409 → falls back to the generation retry, still bounded" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_DEPLOY_FAIL_TIMES=2 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" run deployMonaco tenant
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "falling back to a new project name, test-enablement-learner-ab12-g1"
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12-g1" ]
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 3 ]
}

@test "394/404: a 409 forever, restore ok every time → stops at the bound (here 1; no loop)" {
  source_functions
  make_monaco_project tenant
  MONACO_TRASH_MAX_STEPS=1 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" run deployMonaco tenant
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "even after 1 automatic retry"
  # call: deploy, restore, deploy → retry: deploy, restore, deploy
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 4 ]
  [ "$(restore_calls)" -eq 2 ]
  [ -z "${_MONACO_TRASH_RETRY:-}" ]
}

@test "394 control: a non-409 deploy failure never calls restore and never retries" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/delete-document-403.txt" run deployMonaco tenant
  [ "$status" -eq 1 ]
  [ "$(restore_calls)" -eq 0 ]
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 1 ]
  ! echo "$output" | grep -q "falling back"
}

@test "394 control: only Monaco ids reach the restore call" {
  source_functions
  local f="$TEST_DIR/409-odd.txt"
  { cat "$MONACO_OUT/deploy-document-409-real.txt"
    echo 'level=ERROR msg="x" error.details="failed with status code 409: id already exists: other-doc; rm -rf /"'
    echo 'level=ERROR msg="x" error.details="failed with status code 409: id already exists: monaco-../../x"'
  } > "$f"
  run _monacoTrashCollisionIds "$f"
  [ "$output" = "monaco-03eaa7f6-b79a-3504-95ea-5dc2edb7ba90" ]
}

@test "394: --for keeps the learner key through the automatic retry" {
  source_functions
  make_monaco_project tenant
  DOC_FAKE_RESTORE_CODE=403 MONACO_STUB_DEPLOY_FAIL_TIMES=1 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" run deployMonaco tenant --for alice-01
  [ "$status" -eq 0 ]
  grep -qx "  - name: test-enablement-alice-01-g1" "$FAKE_REPO/.devcontainer/.monaco/tenant--alice-01/manifest.yaml"
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
}

@test "394: the restore path works under zsh (the learner's shell; no word splitting)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  make_monaco_project tenant
  run zsh -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null
    MONACO_STUB_DEPLOY_FAIL_TIMES=1 MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="'"$MONACO_OUT"'/deploy-document-409-two.txt" deployMonaco tenant; echo "RC1=$?"'
  echo "$output" | grep -q "^RC1=0"
  [ "$(restore_calls)" -eq 2 ]
  [ "$(echo "$output" | grep -c 'restored and updated in place')" -eq 2 ]
  [ "$(project_in_manifest tenant)" = "test-enablement-learner-ab12" ]
}

# ── 404: on a no-restore tenant, keep stepping -gN until a deploy lands ──────
# The generation file lives in the seat and dies with it, while each earlier
# seat's teardown (undeployMonaco) left ITS -gN ids in the trash. Seat N of the
# same learner therefore meets g0..g(N-2) held. Seen on PVF 2026-12-11 (393,
# seat enablement-2179f131c64c): g0 409 → restore 403 → g1 409 → rc 1.

P0=test-enablement-learner-ab12
trashed_upto() { # trashed_upto <last-gen> — "P0 P0-g1 … P0-g<last>"
  local i out="$P0"; for i in $(seq 1 "$1"); do out="$out $P0-g$i"; done; echo "$out"; }

@test "404: g0 and g1 trashed, restore 403 → lands on g2 (the learner's 3rd seat)" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_TRASHED_PROJECTS="$(trashed_upto 1)" MONACO_STUB_TRASH_OUTPUT="$MONACO_OUT/deploy-document-409-two.txt" \
    DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(project_in_manifest tenant)" = "$P0-g2" ]
  [ "$(cat "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation")" = 2 ]
  # g0, g1, g2 — in that order, each once
  [ "$(paste -sd' ' "$TEST_DIR/monaco-projects")" = "$P0 $P0-g1 $P0-g2" ]
  echo "$output" | grep -q "falling back to a new project name, $P0-g1, .* (step 1 of at most 20)"
  echo "$output" | grep -q "falling back to a new project name, $P0-g2, .* (step 2 of at most 20)"
  echo "$output" | grep -q "landed on generation -g2 (project '$P0-g2')"
  # restore asked once (both ids), then not again for g1
  [ "$(restore_calls)" -eq 2 ]
  echo "$output" | grep -q "restore was refused earlier in this deploy — not asked again"
  ! echo "$output" | grep -q "Run again"
  [ -z "${_MONACO_TRASH_RETRY:-}" ] && [ -z "${_MONACO_RESTORE_REFUSED:-}" ]
  no_sentinel_anywhere
}

@test "404: g0..g5 trashed (the 7th seat, beyond the old -g1 ceiling) → lands on g6" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_TRASHED_PROJECTS="$(trashed_upto 5)" MONACO_STUB_TRASH_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" \
    DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 0 ]
  [ "$(project_in_manifest tenant)" = "$P0-g6" ]
  [ "$(grep -c . "$TEST_DIR/monaco-projects")" -eq 7 ]
  echo "$output" | grep -q "landed on generation -g6"
  # the delete file keeps every attempted generation's entries (merged), so undeploy reaches them all
  [ -f "$FAKE_REPO/.devcontainer/.monaco/tenant/delete.yaml" ]
}

@test "404: the bound is reached → loud rc 1, names the held ids and the last generation, never purges" {
  source_functions
  make_monaco_project tenant
  MONACO_TRASH_MAX_STEPS=3 MONACO_STUB_TRASHED_PROJECTS="$(trashed_upto 9)" MONACO_STUB_TRASH_OUTPUT="$MONACO_OUT/deploy-document-409-two.txt" \
    DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 1 ]
  [ "$(paste -sd' ' "$TEST_DIR/monaco-projects")" = "$P0 $P0-g1 $P0-g2 $P0-g3" ]
  echo "$output" | grep -q "even after 3 automatic retries (the last attempt was -g3)"
  echo "$output" | grep -q "Held id(s) at the last attempt: monaco-03eaa7f6-b79a-3504-95ea-5dc2edb7ba90, monaco-5b1e0c2d-7f3a-3c41-9e2b-0a8d4c6f1e77"
  echo "$output" | grep -q "nothing was purged"
  echo "$output" | grep -q "Run again: deployMonaco tenant"
  [ "$(cat "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation")" = 4 ]
  # restore asked only at g0; no DELETE of anything, no trash purge
  [ "$(restore_calls)" -eq 2 ]
  ! grep -q '^DELETE ' "$RUM_LOG" 2>/dev/null
  ! grep -q 'trash/documents/[^ ]*$' <(grep -v '/restore$' "$RUM_LOG" 2>/dev/null)
  [ -z "${_MONACO_TRASH_RETRY:-}" ] && [ -z "${_MONACO_RESTORE_REFUSED:-}" ]
}

@test "404: the default bound is 20 steps — a 409 forever stops after 21 deploys" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 1 ]
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 21 ]
  echo "$output" | grep -q "even after 20 automatic retries (the last attempt was -g20)"
  [ "$(restore_calls)" -eq 1 ]
}

@test "404 control: a non-numeric MONACO_TRASH_MAX_STEPS falls back to 20, never loops forever" {
  source_functions
  make_monaco_project tenant
  MONACO_TRASH_MAX_STEPS='x;1' MONACO_STUB_DEPLOY_RC=1 MONACO_STUB_DEPLOY_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 1 ]
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 21 ]
}

@test "404 control: a non-409 failure at a later generation stops there, without stepping further" {
  source_functions
  make_monaco_project tenant
  # g0's ids are in the trash; g1 then fails for another reason (a 403 on a document)
  MONACO_STUB_TRASHED_PROJECTS="$P0" MONACO_STUB_TRASH_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" \
    MONACO_STUB_BROKEN_PROJECTS="$P0-g1" MONACO_STUB_BROKEN_OUTPUT="$MONACO_OUT/delete-document-403.txt" \
    DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant
  [ "$status" -eq 1 ]
  [ "$(paste -sd' ' "$TEST_DIR/monaco-projects")" = "$P0 $P0-g1" ]
  echo "$output" | grep -q "monaco deploy of monaco/tenant failed"
  ! echo "$output" | grep -q "landed on generation"
  ! echo "$output" | grep -q "falling back to a new project name, $P0-g2"
  [ "$(cat "$FAKE_REPO/.devcontainer/.monaco/.tenant-generation")" = 1 ]
}

@test "404: --for keeps the learner key through several steps" {
  source_functions
  make_monaco_project tenant
  MONACO_STUB_TRASHED_PROJECTS="test-enablement-alice-01 test-enablement-alice-01-g1 test-enablement-alice-01-g2" \
    MONACO_STUB_TRASH_OUTPUT="$MONACO_OUT/deploy-document-409-real.txt" DOC_FAKE_RESTORE_CODE=403 run deployMonaco tenant --for alice-01
  [ "$status" -eq 0 ]
  grep -qx "  - name: test-enablement-alice-01-g3" "$FAKE_REPO/.devcontainer/.monaco/tenant--alice-01/manifest.yaml"
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
}

@test "404: several steps work under zsh (the learner's shell)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  make_monaco_project tenant
  run zsh -c 'cd "$FAKE_REPO"; source .devcontainer/util/variables.sh; source .devcontainer/util/functions.sh >/dev/null
    MONACO_STUB_TRASHED_PROJECTS="'"$(trashed_upto 2)"'" MONACO_STUB_TRASH_OUTPUT="'"$MONACO_OUT"'/deploy-document-409-two.txt" DOC_FAKE_RESTORE_CODE=403 deployMonaco tenant; echo "RC1=$?"
    echo "LEFT=${_MONACO_TRASH_RETRY:-}${_MONACO_RESTORE_REFUSED:-}"'
  echo "$output" | grep -q "^RC1=0"
  echo "$output" | grep -q "^LEFT=$"
  [ "$(project_in_manifest tenant)" = "$P0-g3" ]
  [ "$(restore_calls)" -eq 2 ]
}


# ── BYOA-256: deployMonaco / undeployMonaco --for <learner key> ─────────────────

@test "BYOA-256 --for: project <repo>-<key>, run dir <phase>--<key>, LEARNER_KEY and LEARNER_PREFIX = key" {
  source_functions
  make_workflow_project tenant
  run deployMonaco tenant --for alice-01
  [ "$status" -eq 0 ]
  local run_dir="$FAKE_REPO/.devcontainer/.monaco/tenant--alice-01"
  grep -qx "  - name: test-enablement-alice-01" "$run_dir/manifest.yaml"
  [ -f "$run_dir/delete.yaml" ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant" ]
  sed -n 2p "$MONACO_LOG" | grep -q "^monaco deploy manifest.yaml -e learner | LEARNER_PREFIX=alice-01 | .* | key=alice-01 |"
  sed -n 2p "$MONACO_LOG" | grep -q "cwd=$run_dir "
  # says exactly what is deployed for whom, and how to undo it
  echo "$output" | grep -q "FOR learner 'alice-01' (--for): project 'test-enablement-alice-01'"
  echo "$output" | grep -q "to undo: undeployMonaco tenant --for alice-01"
  no_sentinel_anywhere
}

@test "BYOA-256: without --for LEARNER_KEY = LEARNER_PREFIX = DT_SESSION_ID (unchanged project, run dir)" {
  source_functions
  make_workflow_project tenant
  run deployMonaco tenant
  [ "$status" -eq 0 ]
  grep -qx "  - name: test-enablement-learner-ab12" "$FAKE_REPO/.devcontainer/.monaco/tenant/manifest.yaml"
  sed -n 2p "$MONACO_LOG" | grep -q "LEARNER_PREFIX=learner-ab12 | .* | key=learner-ab12 |"
}

@test "BYOA-256 --for: a bad key is refused before anything runs" {
  source_functions
  make_workflow_project tenant
  local k
  for k in "Alice" "-alice" "a_b" "a b" "a/../b" "" "abcdefghijklmnopqrstuvwxyz0123456" "$(printf 'ok\nbad')"; do
    run deployMonaco tenant --for "$k"
    [ "$status" -eq 2 ] || { echo "deploy accepted key '$k'"; return 1; }
    echo "$output" | grep -q "is not a learner key" || { echo "no reason for '$k'"; return 1; }
    run undeployMonaco tenant --for "$k"
    [ "$status" -eq 2 ] || { echo "undeploy accepted key '$k'"; return 1; }
  done
  run deployMonaco tenant --for
  [ "$status" -eq 2 ]
  run deployMonaco --for bob
  [ "$status" -eq 2 ]
  # the longest valid key (32) is fine
  run deployMonaco tenant --for abcdefghijklmnopqrstuvwxyz012345
  [ "$status" -eq 0 ]
  [ "$(grep -c '^monaco deploy' "$MONACO_LOG")" -eq 1 ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant--" ]
}

@test "BYOA-256 --for: two keys (and the seat's own deploy) do not collide" {
  source_functions
  make_workflow_project tenant
  deployMonaco tenant --for alice >/dev/null
  deployMonaco tenant --for bob >/dev/null
  deployMonaco tenant >/dev/null
  local m="$FAKE_REPO/.devcontainer/.monaco"
  grep -q "name: test-enablement-alice$" "$m/tenant--alice/manifest.yaml"
  grep -q "name: test-enablement-bob$" "$m/tenant--bob/manifest.yaml"
  grep -q "name: test-enablement-learner-ab12$" "$m/tenant/manifest.yaml"
  # a generation bump (trash) for one key is that key's only
  _monacoBumpGeneration tenant--alice
  [ "$(_monacoGeneration tenant--alice)" -eq 1 ]
  [ "$(_monacoGeneration tenant--bob)" -eq 0 ]
  [ "$(_monacoGeneration tenant)" -eq 0 ]
  run deployMonaco tenant --for alice
  grep -q "name: test-enablement-alice-g1$" "$m/tenant--alice/manifest.yaml"
  grep -q "name: test-enablement-bob$" "$m/tenant--bob/manifest.yaml"
}

@test "BYOA-256 undeploy --for: removes only its own run dir; no phase = both phases for that key" {
  source_functions
  make_workflow_project tenant
  make_workflow_project env
  deployMonaco tenant --for alice >/dev/null
  deployMonaco env --for alice >/dev/null
  deployMonaco tenant --for bob >/dev/null
  deployMonaco tenant >/dev/null
  local m="$FAKE_REPO/.devcontainer/.monaco"
  : > "$MONACO_LOG"
  run undeployMonaco --for alice
  [ "$status" -eq 0 ]
  [ ! -e "$m/tenant--alice" ]
  [ ! -e "$m/env--alice" ]
  [ -f "$m/tenant--bob/delete.yaml" ]
  [ -f "$m/tenant/delete.yaml" ]
  [ "$(grep -c '^monaco delete' "$MONACO_LOG")" -eq 2 ]
  ! grep -q "cwd=$m/tenant--bob\|cwd=$m/tenant " "$MONACO_LOG" || false
  echo "$output" | grep -q "monaco/tenant (for alice) removed"
  # one phase for bob, then nothing left for bob
  run undeployMonaco tenant --for bob
  [ "$status" -eq 0 ]
  [ ! -e "$m/tenant--bob" ]
  [ -f "$m/tenant/delete.yaml" ]
  run undeployMonaco --for bob
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "monaco/env (for bob): nothing deployed"
  # the seat's own undeploy never touches --for dirs either
  deployMonaco tenant --for carol >/dev/null
  run undeployMonaco
  [ "$status" -eq 0 ]
  [ ! -e "$m/tenant" ]
  [ -f "$m/tenant--carol/delete.yaml" ]
}

@test "BYOA-256 -h documents workflows, scopes, actor = token owner, and --for" {
  source_functions
  run deployMonaco -h
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "deployMonaco <tenant|env> \[--for <learner-key>\]"
  echo "$output" | grep -q "automation:workflows:read"
  echo "$output" | grep -q "owner AND actor are the token's"
  run undeployMonaco -h
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "undeployMonaco \[tenant|env\] \[--for <learner-key>\]"
  [ ! -e "$MONACO_LOG" ]
}

@test "BYOA-256 --for under zsh (the learner's shell)" {
  command -v zsh >/dev/null || skip "zsh not installed"
  make_workflow_project tenant
  run zsh -c 'cd "$FAKE_REPO" && source .devcontainer/util/variables.sh && source .devcontainer/util/functions.sh \
    && deployMonaco tenant --for alice && deployMonaco tenant --for bob && undeployMonaco --for alice'
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_REPO/.devcontainer/.monaco/tenant--alice" ]
  [ -f "$FAKE_REPO/.devcontainer/.monaco/tenant--bob/delete.yaml" ]
}

# ── dtui (dynatrace-oss/dtui) ────────────────────────────────────────────────

@test "installDtui: pinned version verified against the reviewed pin AND checksums.txt, installed" {
  source_functions
  pin_devtools
  run installDtui
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtui" ]
  [ "$(echo "$output" | grep -c "Checksum OK for dtui_9.9.9_linux_amd64.tar.gz")" -eq 2 ]
  # Only the binary is installed, not the docs that ship next to it.
  [ ! -e "$INSTALL_DIR/README.md" ]
  refute grep -q "releases/latest" "$CURL_LOG"
}

@test "installDtui: one-byte-corrupt archive is refused — nothing installed" {
  source_functions
  pin_devtools
  corrupt_one_byte "$FIXTURES/dtui_9.9.9_linux_amd64.tar.gz"
  run installDtui
  [ "$status" -eq 1 ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  echo "$output" | grep -q "INTEGRITY: Checksum MISMATCH for dtui_9.9.9_linux_amd64.tar.gz"
}

@test "installDtui: asset missing from checksums.txt is refused (version not pinned)" {
  source_functions
  pin_devtools
  export DTUI_VERSION=9.9.8
  cp "$FIXTURES/dtui_9.9.9_linux_amd64.tar.gz" "$FIXTURES/dtui_9.9.8_linux_amd64.tar.gz"
  run installDtui
  [ "$status" -eq 1 ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  echo "$output" | grep -q "no valid expected checksum"
}

@test "installDtui: a version the repo overrode falls back to the release file, with a warning" {
  source_functions
  pin_devtools
  export DTUI_VERSION=9.9.8
  cp "$FIXTURES/dtui_9.9.9_linux_amd64.tar.gz" "$FIXTURES/dtui_9.9.8_linux_amd64.tar.gz"
  (cd "$FIXTURES" && sha256sum dtui_9.9.8_linux_amd64.tar.gz >> checksums.txt)
  run installDtui
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtui" ]
  echo "$output" | grep -q "DTUI v9.9.8 is not the framework's pinned version"
}

@test "installDtui: DTUI_VERSION empty resolves the LATEST dtui release" {
  source_functions
  pin_devtools
  export DTUI_VERSION=""
  run installDtui
  [ "$status" -eq 0 ]
  grep -q "api.github.com/repos/dynatrace-oss/dtui/releases/latest" "$CURL_LOG"
  grep -q "dtui/releases/download/v9.9.9/dtui_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  [ -x "$INSTALL_DIR/dtui" ]
}

@test "installDtui: a DTUI_VERSION that is not x.y.z is refused before any download" {
  source_functions
  pin_devtools
  export DTUI_VERSION="latest"
  run installDtui
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "DTUI_VERSION 'latest' is not a version"
  [ ! -s "$CURL_LOG" ]
}

@test "installDtui: arm64 machine downloads the arm64 asset; unknown arch refused" {
  source_functions
  pin_devtools
  export FAKE_UNAME_M=aarch64
  run installDtui
  [ "$status" -eq 0 ]
  grep -q "dtui_9.9.9_linux_arm64.tar.gz" "$CURL_LOG"
  refute grep -q "amd64" "$CURL_LOG"
  rm -f "$INSTALL_DIR/dtui"; : > "$CURL_LOG"
  export FAKE_UNAME_M=armv7l
  run installDtui
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "dtui: unsupported architecture 'armv7l'"
  [ ! -s "$CURL_LOG" ]
}

@test "installDtui: the amd64 archive under the arm64 name is refused (per-arch pin)" {
  source_functions
  pin_devtools
  export FAKE_UNAME_M=aarch64
  cp "$FIXTURES/dtui_9.9.9_linux_amd64.tar.gz" "$FIXTURES/dtui_9.9.9_linux_arm64.tar.gz"
  run installDtui
  [ "$status" -eq 1 ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  echo "$output" | grep -q "MISMATCH"
}

@test "installDtui: a present binary is kept only with the pinned sha256 AND --version naming the version" {
  source_functions
  pin_devtools
  export DTUI_PIN_BIN_SHA256_AMD64="$(fake_present_dtui 9.9.9)"
  run installDtui
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "dtui v9.9.9 already present"
  [ ! -s "$CURL_LOG" ]
  # Negative control: the bytes match the pin, the version does not → replaced.
  export DTUI_PIN_BIN_SHA256_AMD64="$(fake_present_dtui 9.9.10)"
  run installDtui
  [ "$status" -eq 0 ]
  grep -q "dtui_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  "$INSTALL_DIR/dtui" --version | grep -qx "dtui version 9.9.9"
}

@test "installDtui: a dtui answering only 'dtui version' (not --version) is NOT trusted" {
  source_functions
  pin_devtools
  printf '#!/bin/bash\n[ "$1" = "version" ] && echo "dtui version 9.9.9" && exit 0\nexit 1\n' > "$INSTALL_DIR/dtui"
  chmod +x "$INSTALL_DIR/dtui"
  export DTUI_PIN_BIN_SHA256_AMD64="$(sha256sum "$INSTALL_DIR/dtui" | cut -d' ' -f1)"
  run installDtui
  [ "$status" -eq 0 ]
  refute grep -q "already present" <<< "$output"
  grep -q "dtui_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
}

@test "installDTTools: corrupt dtui archive is refused, NOT fatal, dtctl and Monaco still install" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  corrupt_one_byte "$FIXTURES/dtui_9.9.9_linux_amd64.tar.gz"
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ -x "$INSTALL_DIR/monaco" ]
  echo "$output" | grep -q "devtools INTEGRITY FAILED: .*dtui_9.9.9_linux_amd64.tar.gz"
  echo "$output" | grep -q "devtools (non-fatal): dtui not installed"
}

@test "installDTTools: a failed dtui download is non-fatal and dropped as creation noise" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  rm -f "$FIXTURES"/dtui_*
  run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ -x "$INSTALL_DIR/monaco" ]
  echo "$output" | grep -q "devtools (non-fatal): .*dtui: download of v9.9.9 failed"
  local left
  left=$(printf '%s\n' "$output" | grep -i -E 'error|failed' | _creationNoiseFilter || true)
  [ -z "$left" ]
}

# ── dtwiz (dynatrace-oss/dtwiz) ──────────────────────────────────────────────

@test "installDtwiz: pinned version verified against the reviewed pin AND checksums.txt, installed" {
  source_functions
  pin_devtools
  run installDtwiz
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtwiz" ]
  [ "$(echo "$output" | grep -c "Checksum OK for dtwiz_9.9.9_linux_amd64.tar.gz")" -eq 2 ]
  [ ! -e "$INSTALL_DIR/README.md" ]
  grep -q "github.com/dynatrace-oss/dtwiz/releases/download/v9.9.9/checksums.txt" "$CURL_LOG"
  # The release asset, never dtwiz's install.sh (no checksum, posts events).
  refute grep -q "install.sh\|raw.githubusercontent" "$CURL_LOG"
}

@test "installDtwiz: one-byte-corrupt archive is refused — nothing installed" {
  source_functions
  pin_devtools
  corrupt_one_byte "$FIXTURES/dtwiz_9.9.9_linux_amd64.tar.gz"
  run installDtwiz
  [ "$status" -eq 1 ]
  [ ! -e "$INSTALL_DIR/dtwiz" ]
  echo "$output" | grep -q "INTEGRITY: Checksum MISMATCH for dtwiz_9.9.9_linux_amd64.tar.gz"
}

@test "installDtwiz: DTWIZ_VERSION empty resolves the LATEST dtwiz release" {
  source_functions
  pin_devtools
  export DTWIZ_VERSION=""
  run installDtwiz
  [ "$status" -eq 0 ]
  grep -q "api.github.com/repos/dynatrace-oss/dtwiz/releases/latest" "$CURL_LOG"
  [ -x "$INSTALL_DIR/dtwiz" ]
}

@test "installDtwiz: a non-x.y.z DTWIZ_VERSION is refused before any download" {
  source_functions
  pin_devtools
  export DTWIZ_VERSION="snapshot-main"
  run installDtwiz
  [ "$status" -eq 1 ]
  echo "$output" | grep -q "DTWIZ_VERSION 'snapshot-main' is not a version"
  [ ! -s "$CURL_LOG" ]
}

@test "installDtwiz: a version the repo overrode falls back to the release file, with a warning" {
  source_functions
  pin_devtools
  export DTWIZ_VERSION=9.9.8
  cp "$FIXTURES/dtwiz_9.9.9_linux_amd64.tar.gz" "$FIXTURES/dtwiz_9.9.8_linux_amd64.tar.gz"
  (cd "$FIXTURES" && sha256sum dtwiz_9.9.8_linux_amd64.tar.gz >> checksums.txt)
  run installDtwiz
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "DTWIZ v9.9.8 is not the framework's pinned version"
}

@test "installDtwiz: arm64 machine downloads and verifies the arm64 asset" {
  source_functions
  pin_devtools
  export FAKE_UNAME_M=aarch64
  run installDtwiz
  [ "$status" -eq 0 ]
  grep -q "dtwiz_9.9.9_linux_arm64.tar.gz" "$CURL_LOG"
  refute grep -q "amd64" "$CURL_LOG"
}

@test "installDtwiz: a present dtwiz is kept only on the pinned sha256 AND a matching 'dtwiz version: <v>'" {
  source_functions
  pin_devtools
  export DTWIZ_PIN_BIN_SHA256_AMD64="$(fake_present_dtwiz 9.9.9)"
  run installDtwiz
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "dtwiz v9.9.9 already present"
  [ ! -s "$CURL_LOG" ]
  # Negative control: right bytes per the pin, wrong version -> replaced.
  export DTWIZ_PIN_BIN_SHA256_AMD64="$(fake_present_dtwiz 9.9.10)"
  run installDtwiz
  [ "$status" -eq 0 ]
  grep -q "dtwiz_9.9.9_linux_amd64.tar.gz" "$CURL_LOG"
  "$INSTALL_DIR/dtwiz" version | grep -qx "dtwiz version: 9.9.9"
}

@test "installDTTools: corrupt dtwiz archive is an INTEGRITY failure, NOT fatal, the others still install" {
  source_functions
  pin_devtools
  unset DT_DTCTL_TOKEN
  corrupt_one_byte "$FIXTURES/dtwiz_9.9.9_linux_amd64.tar.gz"
  run installDTTools
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL_DIR/dtwiz" ]
  [ -x "$INSTALL_DIR/dtctl" ]
  [ -x "$INSTALL_DIR/dtui" ]
  [ -x "$INSTALL_DIR/monaco" ]
  echo "$output" | grep -q "devtools INTEGRITY FAILED: .*dtwiz_9.9.9_linux_amd64.tar.gz"
  echo "$output" | grep -q "devtools (non-fatal): dtwiz not installed"
}

@test "installDTTools: DT_TOOLS=dtwiz installs dtwiz only" {
  source_functions
  pin_devtools
  DT_TOOLS=dtwiz run installDTTools
  [ "$status" -eq 0 ]
  [ -x "$INSTALL_DIR/dtwiz" ]
  [ ! -e "$INSTALL_DIR/dtctl" ]
  [ ! -e "$INSTALL_DIR/dtui" ]
  [ ! -e "$INSTALL_DIR/monaco" ]
  echo "$output" | grep -q "Installing Dynatrace tools: dtwiz 9.9.9"
}
