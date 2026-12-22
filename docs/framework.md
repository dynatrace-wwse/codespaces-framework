

![run codespace](img/framework.png){ align=right ; width="400";}
This section outlines the structure and purpose of each component in the Codespaces Enablement Framework, as visualized in the architecture diagram.


---

## 🏗️ Versioned Pull Model

The framework uses a **versioned cache model** where consumer repos pull framework files at runtime instead of storing them locally. Each repo pins a `FRAMEWORK_VERSION` and only keeps custom files.

### How the Cache Works

When a container starts, `source_framework.sh` resolves framework files through a three-tier cache:

1. **Container cache** (`$HOME/.cache/dt-framework/<version>/`) — fastest, lost on rebuild
2. **Host cache** (`.devcontainer/.cache/dt-framework/<version>/`) — persists across rebuilds
3. **Git clone** — fallback, clones from `codespaces-framework` at the pinned tag via sparse-checkout

```
source_framework.sh
  ├── DEV MODE (functions.sh exists locally) → source directly
  └── CACHE MODE (consumer repos)
       ├── Tier 1: Container cache hit → source from cache
       ├── Tier 2: Host cache hit → copy to container, source
       └── Tier 3: git clone --sparse → populate both caches, source
```

### File Classification

Files in `.devcontainer/` are classified into categories that determine how the framework manages them:

#### Category A — Framework-owned (removed from repos, pulled from cache)

| File | Purpose |
|------|---------|
| `util/functions.sh` | Core framework functions (the main library) |
| `util/variables.sh` | Global variables, colors, port ranges |
| `util/greeting.sh` | Terminal welcome message |
| `test/test_functions.sh` | Test assertion functions ([reference](testing.md#test-function-reference)) |
| `makefile.sh` | Docker build/run logic for local development |
| `runlocal/helper.sh` | ENV file loader, repo name resolver |
| `Dockerfile` | Base image build (consumers pull pre-built image) |
| `entrypoint.sh` | Docker socket GID mapping |
| `kind-cluster.yml` | Legacy location (moved to `yaml/kind/`) |
| `apps/` | Demo applications (astroshop, todo-app, etc.) |
| `p10k/` | PowerLevel10k zsh theme config |
| `yaml/` | Dynakube manifests, Kind cluster config |

#### Category B — Thin wrappers (replaced during migration)

| File | Purpose |
|------|---------|
| `Makefile` | Bootstraps cache, delegates to cached `makefile.sh` |

#### Custom files — Repo-specific (never removed)

| File | Purpose |
|------|---------|
| `devcontainer.json` | Container config (image, runArgs, secrets) |
| `post-create.sh` | Repo-specific setup automation |
| `post-start.sh` | Repo-specific post-start actions |
| `util/source_framework.sh` | Version pin + cache logic |
| `util/my_functions.sh` | Repo-specific custom functions |
| `util/workshop-my-functions.sh` | Shared-infrastructure functions — loaded only on the workshop shared machine (optional, ENH-186) |
| `test/integration.sh` | Repo-specific integration tests |
| `.env` | Secrets for local runs and MCP (gitignored) |
| `manifests/` | Repo-specific K8s manifests |

### Image Tiers

Defined per repo in `repos.yaml` via the `image_tier` field:

| Tier | Description | Default |
|------|-------------|---------|
| `minimal` | Core framework only | — |
| `k8s` | Core + Kind cluster, entrypoint, Dynakube yaml | ✅ |
| `ai` | Same as k8s (extensible for future AI-specific files) | — |

### After Migration — Clean Repo Structure

```
.devcontainer/
  devcontainer.json      # Container config
  .env                   # Secrets (gitignored)
  post-create.sh         # Repo-specific setup
  post-start.sh          # Repo-specific post-start
  Makefile               # Thin wrapper → delegates to cache
  .cache/                # Framework cache (gitignored)
  util/
    source_framework.sh  # Version pin + cache mechanism
    my_functions.sh      # Custom functions
    workshop-my-functions.sh  # Shared machine only (trainings with workshop-post-create.sh)
  test/
    integration.sh       # Repo-specific integration tests
  manifests/             # Repo-specific K8s manifests (if any)
```

Everything else comes from the framework cache at the pinned `FRAMEWORK_VERSION`.

---


## 🟦 Container Configuration

Defines the development container for VS Code and Codespaces.

- **devcontainer.json**: Main configuration file. Defines the pre-built image (`shinojosa/dt-enablement`), runtime arguments, volume mounts, lifecycle hooks, and secrets. Extensions are kept empty to ensure portability across platforms (ARM and AMD).
- **`.env`**: Secrets and environment variables for local runs and MCP server. Located at `.devcontainer/.env` (gitignored). Used by all instantiation types: Codespaces reads from GitHub secrets, VS Code/Docker reads from this file.

---


## 🟩 Documentation Workflow (`docs/`)

- **docs/**: Contains all documentation and site configuration.
- **mkdocs.yaml**: Per-repo config using `INHERIT: mkdocs-base.yaml` to inherit the framework's base theme, extensions, and plugins. Only repo-specific fields are defined here — `training_name`, `site_name`, `repo_name`, `repo_url`, `nav`, and `extra.rum_snippet`. A consuming repo defines no `theme:` and no `extra_css:` of its own; everything visual comes from the base.
- **`training_name`**: the training's display name, read by Orbital — **not an MkDocs key**. ENH-009 split a training's *identity* from its *name*: the identity is `<org>/<repo>` and is never shown, the name is only ever displayed. Orbital resolves the name through three rungs, in order: `training_name`, then `site_name` with the `Dynatrace Enablement/Observability Lab: ` prefix stripped, then the repo name. Declaring rung 1 lets a repo say what the training is *called* without that also having to be the docs site's page title. Two things about it are load-bearing. It must sit at **column 0** — Orbital anchors its match on line start, so moving it under `extra:` to tidy it away would parse fine as YAML and be invisible to Orbital. And MkDocs does not know the key, so **every build logs `Unrecognised configuration name: training_name`**; that warning is expected. Consuming repos build with plain `mkdocs build` and stay green, but this repository's own `validate-docs.yaml` uses `mkdocs build --strict`, where the same warning is fatal — so do not add `training_name` to this repository's `mkdocs.yaml` or to `mkdocs-base.yaml`.
- **mkdocs-base.yaml**: Framework-owned base configuration — Material theme, a dark-first custom Dynatrace palette, the markdown extensions, and the two asset references `extra_css: stylesheets/extra.css` and `extra_javascript: javascripts/mermaid.min.js`. Those assets live in this repository and are **fetched at build time** at the repo's pinned `FRAMEWORK_VERSION`, which is why none of the three files is committed in a consuming repo. A repo must fetch every asset the base references: MkDocs does not warn about a missing `extra_css` or `extra_javascript` target — not even under `--strict` — it just emits a tag pointing at a 404. `.github/scripts/check_referenced_assets.py` is the check that does catch it.
- **Repository files in a page (ENH-173)**: `pymdownx.snippets` has `base_path: ["docs", "."]`, so an include inside a code fence can show any tracked file of the repository, not only one under `docs/`. `docs/` is searched first, so every existing `--8<-- "snippets/…"` resolves as before. The Dynatrace Enablement app inlines the same file when it imports the training, whatever framework version the repo pins; older versions only lack it on the published site.

  ````markdown
  ```bash { title="scripts/setup.sh" linenums="1" lines="40" .window }
  --8<-- "scripts/setup.sh"
  ```
  ````

  MkDocs shows `title` and ignores `lines` and `.window`, which the app reads as the block's height and an "Open in window" button.
- **.github/workflows/deploy-ghpages.yaml**: GitHub Actions workflow that builds the site and publishes it to GitHub Pages. The trigger differs between this repository and the repos that consume it. **Here**, publication happens on push to `main` only — that is, after a pull request is merged. **In consuming repos**, it still triggers on push to `main` *and* `docs/*`, so a push to a `docs/*` branch publishes the public site before review.
- **.github/workflows/validate-docs.yaml**: builds the site with `mkdocs build --strict` and checks the referenced assets, **without publishing** — it holds no `pages: write` permission and no environment. It runs on pull requests to `main` and on pushes to `docs/**` and `rfe/**`. This workflow exists in this repository only; consuming repos have no build-without-publish check.

### Live documentation, locally

Inside the dev container:

- **installMkdocs**: installs the pinned MkDocs requirements from `docs/requirements/requirements-mkdocs.txt`, then calls `fetchMkdocsBase` and `exposeMkdocs`.
- **fetchMkdocsBase**: if `mkdocs.yaml` starts with `INHERIT:`, it downloads the same framework files the docs workflow (`deploy-ghpages.yaml`) fetches, from the same URL at the same pinned `FRAMEWORK_VERSION`: `mkdocs-base.yaml` and `docs/stylesheets/extra.css`. **This is the step that makes a fresh clone previewable** — without the base `mkdocs serve` fails on the missing inherit target, and without the stylesheet it renders correct content in default Material styling instead of the Dynatrace theme.
- **exposeMkdocs**: starts `mkdocs serve` on port 8000 in the background and exposes it appropriately for the instantiation type (forwarded port in Codespaces, ingress where one exists, `localhost:8000` otherwise).

!!! note "What `fetchMkdocsBase` fetches, and what it leaves alone"
    - **Only when absent.** Each file is downloaded only if it is not already on disk, exactly like
      the base always was. A file that is present — a repo's own stylesheet, or one you are editing
      to try a change — is never overwritten. The trade-off is the same for both files: after a
      `FRAMEWORK_VERSION` bump in an existing workspace, delete `mkdocs-base.yaml` and
      `docs/stylesheets/extra.css` and run `fetchMkdocsBase` again to preview the new version. CI is
      unaffected; it always fetches both fresh.
    - **Never over a committed file.** If `docs/stylesheets/extra.css` is tracked by git but missing
      from the working tree, it prints a warning (`git restore docs/stylesheets/extra.css`) instead of
      fetching the framework copy over it. No consuming repo commits one today — both files are in the
      synced `.gitignore` — but this repository does.
    - **Never fatal.** `functions.sh` is sourced into your shell, so a failed download (offline, a
      tag that does not exist) prints a `WARN` and returns 0; nothing partial is left behind, and
      `installMkdocs` still starts `mkdocs serve`. Run `fetchMkdocsBase` again once the network is back.
    - **Not `mermaid.min.js`.** The workflow also fetches the vendored `docs/javascripts/mermaid.min.js`.
      The local preview does not: when that file is missing, Material's own loader falls back to the
      unpkg CDN, so diagrams still render locally.

    This repository is the exception: it *owns* all three files, so they are committed here and
    `mkdocs serve` works straight out of a clone.

### Deploying to GitHub Pages

- **deployGhdocs**: Builds and deploys the documentation to GitHub Pages using `mkdocs gh-deploy`.

---


## 🟨 App Repository (`apps/`)

This directory contains the application code and sample apps. Each app has its own subfolder inside `apps/` in the framework cache.

### Nginx Ingress + App Exposure

Apps are published through **nginx ingress-nginx** on port 80. Each `registerApp` call creates an Ingress with **three rules** so the app is reachable in every instantiation type without any extra configuration:

| Rule | Matches | Example URL | Environment |
|------|---------|-------------|-------------|
| `<app>.<public-ip>.sslip.io` | sslip.io magic-DNS host | `http://todoapp.203.0.113.10.sslip.io` | VS Code / local container / remote VM |
| `<app>.<hostname>` | machine hostname | `http://todoapp.codespace-abc123` | VS Code / Host-header curl in CI |
| *(catch-all, no host)* | any other Host header | `https://{name}-80.app.github.dev` | **GitHub Codespaces** |

[sslip.io](https://sslip.io) is a wildcard DNS service that resolves `<anything>.<ip>.sslip.io` directly to `<ip>`. No DNS record management needed.

The controller probes its readiness after 1 s and then every 2 s (chart default: 10 s and 10 s), so with the image cached it is ready about 5 s after the install instead of about 13 s.

On k3d the controller runs with `use-forwarded-headers: "true"` (`.devcontainer/yaml/ingress/values-k3d.yaml`): an incoming `X-Forwarded-Host` / `-Proto` is passed to the app instead of being overwritten with this hop's own values. Orbital routes an app window with `Host` = the sslip host and `X-Forwarded-Host` = the public window host. Dynatrace RUM picks the application host from `X-Forwarded-Host` first, so without this every learner app was detected under the sslip host. Routing still matches on `Host`. A request without `X-Forwarded-Host` is unchanged. Kind (Codespaces) keeps the default.

!!! note "The app's identity moves from the sslip host to the public host (intended)"
    With this, an app behind Orbital sees `Host` = its public window host (`todoapp--<job>.<orbital-host>`), no longer `todoapp.<worker-ip>.sslip.io`. That is deliberate: the per-seat RUM frontend rule already matches the public host, and nothing should key on the sslip name. It also reaches apps that read `Host` themselves (allowed-host lists, CSRF origin checks, OAuth `redirect_uri`): they now see the public host they are actually served on. Prove it with `bash .devcontainer/test/integration_forwarded_host.sh`.

!!! warning "Shared box: `registerApp` warns when Orbital cannot reach the app"
    On a workshop's shared machine (`ORBITAL_SHARED_ROLE=shared`, exactly) Orbital opens every app through the box's port 80, with the app's sslip host as `Host`. There `registerApp` prints a warning, and still registers the app, when:

    - no ingress controller holds the cluster's LoadBalancer address (`ingress-nginx/ingress-nginx-controller` has no IP: `installIngressController` never ran, or an app's own LoadBalancer Service took the port first);
    - `K3D_LB_HTTP_PORT` is not `80`, so something else must route the host's :80;
    - the `<app>-ingress` it just wrote no longer carries the sslip host (a chart owns that name).

    These are the three causes of "could not connect to app" on a shared box (ENH-163 F10). Warnings only: the function never fails, and nothing is checked anywhere else.

#### How each environment reaches the app

=== "VS Code / Local container"

    Port 80 on the host maps directly to the nginx ingress LoadBalancer. The app is reachable via its sslip.io URL:

    ```
    Browser → http://todoapp.203.0.113.10.sslip.io
                  DNS: sslip.io resolves to 203.0.113.10
                  nginx ingress matches Host header → todoapp service:80
    ```

    `devcontainer.json` forwards port 80: `"forwardPorts": [80]`

=== "GitHub Codespaces"

    Codespaces forwards port 80 from the container and exposes it at `{codespacename}-80.app.github.dev`. Incoming requests carry a Host header that nginx doesn't recognise (it contains the Codespace name, not the sslip.io pattern). The **catch-all ingress rule** (no `host:` field) handles these:

    ```
    Browser → https://{codespacename}-80.app.github.dev
                  Codespaces tunnel → container port 80
                  nginx: no host rule matches → catch-all → primary app service:80
    ```

    `getAppURL` returns `https://${CODESPACE_NAME}-80.app.github.dev` automatically.

    !!! info "Multiple apps in one Codespace"
        When multiple apps are registered the **last** one registered owns the catch-all. Secondary apps are still reachable via their sslip.io host (`app.127.0.0.1.sslip.io`) — `detectIP()` returns `127.0.0.1` in Codespaces which resolves back to the container.

=== "Orbital (CI/CD ops server)"

    On the ops server, ports 80/443 are owned by the server's own nginx. Each CI job gets a K3d cluster on a non-default port (`K3D_LB_HTTP_PORT=30080`). The `assertRunningApp` test function probes via **Host-header curl** — no browser needed:

    ```bash
    # assertRunningApp sends:
    curl --fail --max-time 5 \
      -H "Host: todoapp.203.0.113.10.sslip.io" \
      http://localhost:30080
    ```

    The Host header matches the sslip.io ingress rule; nginx routes correctly even on the non-default port.

#### IP detection (`detectIP`)

| Condition | IP used | Result |
|-----------|---------|--------|
| `$EXTERNAL_IP` set | that value | explicit override |
| GitHub Codespaces | `127.0.0.1` | sslip.io host resolves to loopback; catch-all handles Codespaces URL |
| Otherwise | public IP via `ifconfig.me`, fallback `hostname -I` | standard sslip.io URL |

Apps are registered with `registerApp <name> <namespace> <service> <port>` which creates the Ingress resource and writes to the **app registry** (`~/.cache/dt-framework/app-registry`). The registry persists across shell sessions so `deployApp` can show status even after a restart.

### Managing Apps with `deployApp`

The `deployApp` function deploys and undeploys applications to your Kubernetes cluster:

![deployApps](img/deployApps.png){ align=center ; } 

#### To deploy an app
```sh
deployApp 2          # by number
deployApp b          # by character
deployApp astroshop  # by name
```

#### To undeploy an app
```sh
deployApp 2 -d
deployApp astroshop -d
```

---


## 🟧 Running Locally

To quickly start a local development container:

```sh
cd .devcontainer
make start
```

The thin **Makefile** bootstraps the framework cache (if missing) and delegates to the cached `makefile.sh`. Available targets:

| Target | Description |
|--------|-------------|
| `make start` | Build if needed, run or attach to container |
| `make build` | Build Docker image |
| `make build-nocache` | Full rebuild without cache |
| `make buildx` | Multi-arch build (amd64/arm64) with push |
| `make integration` | Run integration tests in container |
| `make clean-cache` | Clear the framework cache |
| `make clean-start` | Kill containers, clear cache, fresh start |

The Makefile generates a `cached_makefile.sh` wrapper during bootstrap that correctly sets `ENV_FILE`, `RepositoryName`, and `VOLUMEMOUNTS` to point to the repo (not the cache), ensuring backward compatibility with any cached framework version.

---


## 🟪 GitHub Actions & Integration Tests

Automation for CI/CD and integration testing:

- **.github/workflows/integration-tests.yaml**: Runs integration tests on every PR. The `main` branch is protected — the integration-test check must pass before merging.
- **test/integration.sh**: Repo-specific test runner. Loads the framework, then runs assertions.

### Integration Test Function

- **runIntegrationTests**: Triggers integration tests by running the repo's `test/integration.sh` script.

```bash title="integration.sh" linenums="1"
#!/bin/bash
# Load framework
source .devcontainer/util/source_framework.sh

printInfoSection "Running integration Tests for $RepositoryName"

assertRunningPod dynatrace operator
assertRunningPod dynatrace activegate
# assertRunningPod dynatrace oneagent
#   ^ intentionally not asserted on K3d: cluster nodes are containers, so the
#     OneAgent DaemonSet cannot reach the host kernel and stays CrashLoopBackOff.
#     See the K3d limitation note in the Testing section.

# App is reachable via nginx ingress + sslip.io magic DNS
assertRunningApp todoapp
```

These assertions check that required pods are running and the application is accessible. If any
assertion fails, the PR is blocked from merging. The full list of assertions, including three that
are **placeholders and can never fail**, is in [Testing](testing.md#test-function-reference).

---


## 🟫 Kubernetes Cluster

The framework supports two Kubernetes engines, selected by the `CLUSTER_ENGINE` variable. **K3d is the default** for all new labs.

| Engine | Variable | Strengths | When to use |
|--------|----------|-----------|-------------|
| **K3d** (default) | `CLUSTER_ENGINE=k3d` | Fast startup, built-in LB, native ingress on ports 80/443, multi-worker | All new labs, CI/CD |
| **Kind** | `CLUSTER_ENGINE=kind` | Real Linux kernel features in nodes | CloudNativeFullStack OneAgent (requires kernel namespaces) |

### K3d Cluster (Default)

[K3d](https://k3d.io) runs [K3s](https://k3s.io/) (lightweight Kubernetes) inside Docker. It ships with a built-in LoadBalancer that maps host ports `80` and `443` directly to the nginx ingress controller — no NodePort tricks needed.

```bash
# K3d cluster created with:
k3d cluster create enablement \
  -p "80:80@loadbalancer" \
  -p "443:443@loadbalancer" \
  --k3s-arg "--disable=traefik@server:0"   # traefik replaced by nginx ingress
```

Configurable env vars (override before calling `startK3dCluster`):

| Variable | Default | Purpose |
|----------|---------|---------|
| `K3D_CLUSTER_NAME` | `enablement` | Cluster name |
| `K3D_LB_HTTP_PORT` | `80` | Host port → ingress HTTP |
| `K3D_LB_HTTPS_PORT` | `443` | Host port → ingress HTTPS |
| `K3D_API_PORT` | `6443` | Host port → k8s API server |

!!! tip "Orbital (ops server) overrides"
    On the CI/CD ops server, the host's own nginx already owns ports 80/443. Each CI job overrides to non-conflicting ports:
    ```bash
    K3D_LB_HTTP_PORT=30080  K3D_LB_HTTPS_PORT=30443  K3D_API_PORT=6444
    ```
    `assertRunningApp` reads `K3D_LB_HTTP_PORT` for its Host-header curl probe, so tests work correctly without any code changes.

#### K3d Cluster Functions

| Function | Description |
|----------|-------------|
| `startK3dCluster` | Start, attach to, or create the K3d cluster |
| `createK3dCluster` | Create cluster from env config, install nginx ingress |
| `attachK3dCluster` | Merge kubeconfig and switch context to `k3d-enablement` |
| `stopK3dCluster` | Stop the K3d cluster |
| `deleteK3dCluster` | Delete the cluster and all resources |

Aliases: `startK3sCluster`, `createK3sCluster`, `attachK3sCluster`, etc. map to the same functions for backward compatibility.

### Kind Cluster (Alternative)

[Kind](https://kind.sigs.k8s.io/) (Kubernetes IN Docker) creates Kubernetes nodes as Docker containers. Kind nodes have full Linux kernel access inside Sysbox containers, which enables OneAgent CloudNativeFullStack mode.

```bash
CLUSTER_ENGINE=kind startCluster
```

The Kind cluster config is at `yaml/kind/kind-cluster.yml`.

#### Kind Cluster Functions

| Function | Description |
|----------|-------------|
| `startKindCluster` | Start, attach, or create the Kind cluster |
| `createKindCluster` | Create cluster from `yaml/kind/kind-cluster.yml` |
| `attachKindCluster` | Configure kubeconfig for `kind-kind` context |
| `stopKindCluster` | Stop the Kind container |
| `deleteKindCluster` | Delete the cluster |

### Unified Cluster API

Use these regardless of engine — they route based on `CLUSTER_ENGINE`:

| Function | Description |
|----------|-------------|
| `startCluster` | Start the cluster (K3d or Kind based on `CLUSTER_ENGINE`) |
| `stopCluster` | Stop the cluster |
| `deleteCluster` | Delete the cluster |

The `kubectl` client, `helm`, and `k9s` are automatically configured after `startCluster`.


---


## 🐳 Docker Socket Mapping (`entrypoint.sh`)

The container accesses the host's Docker daemon via the mounted Docker socket (`/var/run/docker.sock`). The `entrypoint.sh` script (baked into the Docker image) handles:

- Host-to-container Docker GID mapping
- Hostname resolution in `/etc/hosts`
- User permission setup

This enables Kind and other Docker-based tools to work inside the dev environment.


---


## 🟦 Container Post-Creation & Start

!!! tip "Repository-Specific Logic"
	Use these files to define logic for automating the creation and setup of your enablement.

- **post-create.sh**: Runs after the container is created. Loads the framework, then executes setup steps:

	```bash title=".devcontainer/post-create.sh" linenums="1"
	#!/bin/bash
	export SECONDS=0
	source .devcontainer/util/source_framework.sh

	setUpTerminal
	startK3dCluster
	installK9s
	dynatraceDeployOperator
	deployAppOnly
	deployTodoApp
	finalizePostCreation

	printInfoSection "Your dev container finished creating"
	```

- **post-start.sh**: Runs every time the container starts (e.g., refresh tokens, expose services).


---


## 🟥 Core Functions (`util/`)

Reusable shell functions loaded into every shell session:

- **functions.sh**: Main library. Includes logging, Kubernetes helpers, deployment functions, environment management, and tracking. It also sources `test/test_functions.sh`, which is why the [test assertions](testing.md#test-function-reference) are available in every shell.
- **source_framework.sh**: Version-aware loader. Handles DEV MODE (local files) and CACHE MODE (two-tier cache with git clone fallback).
- **greeting.sh**: Welcome message with environment info. Call `printGreeting` or open a new terminal.
- **variables.sh**: Central variables (image versions, port ranges, ENV_FILE path).

### Key variables (`variables.sh`)

| Variable | Default | Description |
|----------|---------|-------------|
| `FRAMEWORK_VERSION` | pinned per repo | Framework tag to pull from cache |
| `MAGIC_DOMAIN` | `sslip.io` | Wildcard DNS for app ingress hosts |
| `K3D_CLUSTER_NAME` | `enablement` | K3d cluster name |
| `K3D_LB_HTTP_PORT` | `80` | K3d LB → ingress HTTP (Orbital overrides to `30080`) |
| `K3D_LB_HTTPS_PORT` | `443` | K3d LB → ingress HTTPS (Orbital overrides to `30443`) |
| `APP_REGISTRY` | `~/.cache/dt-framework/app-registry` | Persisted ingress registrations |
| `CLUSTER_ENGINE` | `k3d` | Cluster engine (`k3d` or `kind`) |
| `ENV_FILE` | `.devcontainer/.env` | Secrets file path |
| `DT_TOOLS` | unset | Opt-in Dynatrace tools installed early by `setUpTerminal`: `dtctl`, `dtui`, `dtwiz`, `monaco` or `all` ([dtctl, dtui, dtwiz & Monaco](dtctl-monaco.md)) |

---


## 🟫 Custom Functions (`my_functions.sh`)

`my_functions.sh` is the per-repo extension point — it is sourced **after** `functions.sh`, so it can override any framework function or add entirely new ones. Custom functions are called from `post-create.sh` and `post-start.sh`.

```bash title=".devcontainer/util/my_functions.sh" linenums="1"
#!/bin/bash
# Repository-specific functions. Sourced after functions.sh.

deployMyApp() {
  printInfoSection "Deploying My Custom App"

  kubectl create ns myapp 2>/dev/null || true
  kubectl apply -n myapp -f "$REPO_PATH/manifests/myapp.yaml"

  waitForAllReadyPods myapp

  # Register with the app registry so assertRunningApp and deployApp work
  registerApp "myapp" "myapp" "myapp-svc" 8080
}
```

### Shared infrastructure: `workshop-my-functions.sh` (ENH-186)

A training with shared infrastructure (it ships `.devcontainer/workshop-post-create.sh`) can
keep the shared machine's functions in their own file,
`.devcontainer/util/workshop-my-functions.sh`. `functions.sh` sources it **only on the
workshop shared machine**, right after `my_functions.sh` (so a function of the same name
there wins on the shared machine):

| Box | `ORBITAL_SHARED_ROLE` | `workshop-my-functions.sh` |
|---|---|---|
| Workshop shared machine (Orbital) | `shared` | sourced |
| Shared machine the training editor builds | `shared` | sourced |
| Learner seat, trainer seat, editor trainer environment | unset | **not** sourced |
| GitHub Codespace, local run | unset | **not** sourced |

The signal is Orbital's, never a guess: Orbital writes `ORBITAL_SHARED_ROLE=shared` into the
shared job's `.devcontainer/.env` and into no other job's (`orbital shared/shared_seat.py`
`env_lines`). The match is exact — `learner`, `true`, `1`, `SHARED` load nothing. Next to it
Orbital sets `ORBITAL_WORKSHOP_ID`: the workshop id (`ws_…`) in a workshop, and
`editor-<job id>` when the training editor builds the shared machine. Name resources from
`getDtSessionId`, not from `ORBITAL_WORKSHOP_ID`.

Call these functions only from `workshop-post-create.sh` / `workshop-post-start.sh`. The file
is optional; `sync migrate` creates a commented stub for a shared training and never
overwrites one, and `sync validate` flags it in a training **without**
`workshop-post-create.sh` (it would never be loaded there). Tests:
`.devcontainer/test/unit/test_workshop_my_functions.bats`.

### Link buttons: `link_<name>` and `dtLink` (brief 401)

A lab step in the Enablement app can carry a **link button** — "Open my Release Evaluation",
"Open my trace" — that opens a page of the learner's *own* tenant which only the environment
knows how to find (a dashboard id, a trace id, a DQL result). The app's directive names the
link; the training supplies it as a function in `my_functions.sh`, so a training adds links
without a framework change:

```bash title=".devcontainer/util/my_functions.sh"
link_releaseDashboard() {
  # ONE relative tenant path on stdout. Exit 0 = ok, 2 = not available yet (reason on stderr).
  local id
  id=$(dtctl get documents -o json 2>/dev/null \
       | jq -r --arg n "$(seatId) · Release Evaluation" '.[] | select(.name==$n) | .id' | head -1)
  [ -n "$id" ] || { echo "Your dashboard is not deployed yet — finish step 2 first." >&2; return 2; }
  echo "/ui/apps/dynatrace.dashboards/dashboard/$id"
}
```

| | Contract |
|---|---|
| Name | `link_` + a plain identifier: a letter, then letters, digits or `_`, at most 48 characters |
| Arguments | **none** — the function gets no arguments and no stdin |
| Output | one **relative** path on the tenant (`/ui/apps/…`), last non-empty stdout line; earlier lines are ignored |
| Exit | `0` ok · `2` not available yet — the stderr line is shown to the learner · anything else is an error |

`dtLink` (in `functions.sh`, **since framework 1.26.6** — a training on an older `FRAMEWORK_VERSION`
pin has no `dtLink`, and the app's button then tells the learner to ask the trainer) is the only caller:

- `dtLink <name>` — prints the full URL (`DT_ENVIRONMENT`'s apps origin + the path). Works in any
  terminal, Codespaces included: this is what a learner without the app runs.
- `dtLink --resolve <name>` — prints `DTLINK:<path>` and nothing else on stdout. This is the
  fixed command the app runs, through Orbital, in the learner's own environment.

Exit codes: `64` bad name or extra arguments · `127` no such `link_<name>` · `65` the function
printed no valid path (or, in URL mode, `DT_ENVIRONMENT` is not an https URL) · otherwise the
function's own code.

**Security — why the rules are strict.** The app runs this on a click, in a container that
holds the seat's Dynatrace tokens, and opens what comes back in a new tab.

- The name is an identifier and only `link_*` is callable, so a crafted page cannot run
  `deployMonaco`, `applySolution` or `a;curl …` through a link button.
- A valid path starts with exactly one `/`, contains only URL path/query/fragment characters
  (no whitespace, `\`, quotes, `<`, `>`, backtick or non-ASCII), is at most 2048 characters, and is
  neither protocol-relative (`//host`) nor an encoded one (`/%2F…`, `/%5C…`). So
  `javascript:`, `data:`, `https://other.host` and `/\other.host` can never come back.
- The app checks the same rules again on its side, and takes the origin from the tenant the
  learner is signed in to — never from the container.

On the GitHub Pages site the app's `<!-- LAB_LINK -->` directive is an HTML comment and is not
shown. If Pages readers should be told, add a plain sentence beside it: "run
`dtLink releaseDashboard` in your terminal". Tests: `.devcontainer/test/unit/test_dtlink.bats`.

### Common patterns

| Pattern | How to implement |
|---------|-----------------|
| Deploy a custom app and register it | `registerApp <name> <namespace> <service> <port>` |
| Override a framework function | Redefine it in `my_functions.sh` (sourced last, wins) |
| Give a lab step a link button | `link_<name>` in `my_functions.sh`, see "Link buttons" above |
| Add DT credentials to a K8s secret | `dynatraceEvalReadSaveCredentials` then `kubectl create secret ...` |
| Wait for pods to stabilize | `waitForAllReadyPods <namespace>` |
| Deploy via Helm | Standard `helm install` inside the function |
| Use repo path | `$REPO_PATH` is exported by `source_framework.sh` |

!!! warning "Don't hardcode NodePort numbers"
    Older repos in the fleet used `kubectl patch service ... nodePort: 30100` and forwarded that port from the container. With K3d + nginx ingress, **port 80 is the single entry point**. Use `registerApp` to create the Ingress (including the catch-all rule for Codespaces), and expose only port 80 in `devcontainer.json`.

```bash
# Old pattern — broken on K3d (NodePort 30100 not guaranteed; no Codespaces routing)
kubectl patch service frontend --type='json' \
  --patch='[{"op":"replace","path":"/spec/ports/0/nodePort","value":30100}]'
# devcontainer.json had: "forwardPorts": [30100]

# New pattern — works in VS Code, Codespaces, and Orbital
registerApp "myapp" "myapp" "frontend" 80
# devcontainer.json: "forwardPorts": [80]
# integration.sh:
assertRunningApp "myapp"
```

---


## 📄 License

This project is licensed under the Apache 2.0 License.

---

<div class="grid cards" markdown>
- [Let's continue:octicons-arrow-right-24:](user-experience.md)
</div>
