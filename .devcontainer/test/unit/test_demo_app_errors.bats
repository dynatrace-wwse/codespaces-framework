#!/usr/bin/env bats
# BUG 326 — the demo apps logged errors that were not the faults a training injects:
# a tracer exporting to a host that never exists, startup races, a class-less Ingress.
# These tests pin each fix to the manifest or function that carries it, so a later
# edit that drops one fails here instead of reappearing as noise in a tenant.

APPS="$BATS_TEST_DIRNAME/../../apps"

setup() {
  export TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  export REPO_PATH="$TEST_DIR/workspaces/test-repo"
  mkdir -p "$REPO_PATH/.devcontainer/util" "$REPO_PATH/.devcontainer/test"
  echo '# variables stub' > "$REPO_PATH/.devcontainer/util/variables.sh"
  echo '# test stub' > "$REPO_PATH/.devcontainer/test/test_functions.sh"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# Lines of one Deployment's document in a multi-document manifest.
deployment_doc() {
  awk -v n="$2" 'BEGIN{RS="\n---"} /\nkind: Deployment/ && $0 ~ "\n  name: " n "\n" {print}' "$1"
}

@test "hipstershop: every service whose image hardcodes a Jaeger host is pointed at trace-sink" {
  local f
  for f in recommendationservice emailservice; do
    tr -d '\r' < "$APPS/hipstershop/manifests/$f.yaml" | grep -A1 'name: JAEGER_SERVICE_ADDR' | grep -q 'value: "trace-sink:9411"'
  done
  tr -d '\r' < "$APPS/hipstershop/manifests/currencyservice.yaml" | grep -A1 'name: JAEGER_SERVICE_ADDR' | grep -q 'value: "trace-sink:6832"'
}

@test "hipstershop: trace-sink listens on exactly the ports those services export to" {
  local f="$APPS/hipstershop/manifests/trace-sink.yaml"
  grep -q 'endpoint: 0.0.0.0:9411' "$f"
  grep -q 'endpoint: 0.0.0.0:6832' "$f"
  grep -q 'kind: Service' "$f"
  grep -A2 'name: jaeger-thrift-binary' "$f" | grep -q 'port: 6832'
  grep -A4 'name: jaeger-thrift-binary' "$f" | grep -q 'protocol: UDP'
  # spans are dropped, never forwarded: OneAgent already traces these services
  grep -q 'exporters: \[nop\]' "$f"
}

@test "hipstershop: cartservice is not the leaking demoability image" {
  ! grep -q 'image: gcr.io/dynatrace-demoability/cartservice' "$APPS/hipstershop/manifests/cartservice.yaml"
  grep -q 'image: us-central1-docker.pkg.dev/google-samples/microservices-demo/cartservice:' "$APPS/hipstershop/manifests/cartservice.yaml"
}

@test "astroshop: product-catalog waits for the collector, frontend for checkout, accounting creates orders" {
  local f="$APPS/astroshop/yaml/astroshop-deployment.yaml"
  deployment_doc "$f" product-catalog | grep -q 'until nc -z otel-collector 4317'
  deployment_doc "$f" frontend | grep -q 'until nc -z checkout 8080'
  deployment_doc "$f" accounting | grep -q -- '--if-not-exists'
  deployment_doc "$f" accounting | grep -A1 -- '- --topic' | grep -q -- '- orders'
  # the topic CLI must not load the image's OTel javaagent (it exports to localhost:4318 and errors)
  deployment_doc "$f" accounting | grep -A1 'name: KAFKA_OPTS' | grep -q 'value: ""'
}

@test "easytrade: every MSSQL client waits for db, and db is ready only once loaded" {
  local f
  for f in contentcreator pricing-service loginservice manager; do
    grep -q 'until nc -z db 1433' "$APPS/easytrade/manifests/$f.yaml"
  done
  grep -q 'readinessProbe' "$APPS/easytrade/manifests/db.yaml"
  grep -q 'dbo.Balancehistory' "$APPS/easytrade/manifests/db.yaml"
}

@test "deployUnguard installs the chart without its class-less Ingress" {
  cd "$REPO_PATH"
  source "$BATS_TEST_DIRNAME/../../util/functions.sh" 2>/dev/null || true
  export ARCH=x86_64
  helm() { echo "$*" >> "$TEST_DIR/helm"; return 0; }
  waitForAllReadyPods() { :; }
  registerApp() { :; }
  printInfoSection() { :; }
  printInfo() { :; }
  run deployUnguard
  [ "$status" -eq 0 ]
  grep -q '^install unguard oci://ghcr.io/dynatrace-oss/unguard/chart/unguard .*--set localDev.enabled=false' "$TEST_DIR/helm"
}

@test "deployment_doc helper selects one Deployment, not the whole file (control)" {
  local f="$APPS/astroshop/yaml/astroshop-deployment.yaml"
  # the frontend document must not contain product-catalog's wait, or every assertion above is vacuous
  ! deployment_doc "$f" frontend | grep -q 'until nc -z otel-collector 4317'
  deployment_doc "$f" frontend | grep -q 'name: frontend'
}
