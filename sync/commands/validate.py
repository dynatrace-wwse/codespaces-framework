"""sync validate — Validate repos.yaml entries and local repo state."""

import re
import sys

from sync.core.repos import load_repos, validate_repos
from sync.core.github_api import check_repo_exists, GHAPIError
from sync.commands.migrate import (
    _validate_devcontainer, _validate_readme, _resolve_repo_path, _get_category_a,
    _removable_files,
    SOURCE_FRAMEWORK_TEMPLATE, THIN_MAKEFILE,
)


def _validate_local(repo_entry, repo_path):
    """Validate a local repo clone against framework expectations."""
    from pathlib import Path

    path = Path(repo_path)
    if not path.is_dir() or not (path / ".devcontainer").is_dir():
        print(f"  📭 {repo_entry.url}: local clone not found at {path}")
        return

    print(f"\n── {repo_entry.url} ({path}) ──")

    # devcontainer.json validation
    dc_issues = _validate_devcontainer(path)
    if dc_issues:
        print(f"  ❌ devcontainer.json: {len(dc_issues)} issue(s)")
        for issue in dc_issues:
            print(f"    ❌ {issue}")
    else:
        print(f"  ✅ devcontainer.json valid")

    # Category A files that should NOT be present (migration leftovers)
    cat_a_files, cat_a_dirs = _get_category_a(repo_entry.image_tier)
    leftovers = []
    for f in cat_a_files:
        if (path / f).exists():
            leftovers.append(f)
    for d in cat_a_dirs:
        if (path / d).is_dir() and _removable_files(path, d):
            leftovers.append(f"{d}/")

    if leftovers:
        print(f"  ⚠️  migration: {len(leftovers)} Category A leftover(s) — run sync migrate")
        for f in leftovers:
            print(f"    ❌ {f}")
    else:
        print(f"  ✅ migration clean (no Category A files)")

    # Verify source_framework.sh matches the framework template
    sf = path / ".devcontainer/util/source_framework.sh"
    if not sf.exists():
        print(f"  ❌ source_framework.sh missing")
    else:
        content = sf.read_text()
        m = re.search(r'FRAMEWORK_VERSION="\$\{FRAMEWORK_VERSION:-([^}]+)\}"', content)
        if not m:
            print(f"  ❌ source_framework.sh — no FRAMEWORK_VERSION pin found")
        else:
            pinned = m.group(1)
            expected = SOURCE_FRAMEWORK_TEMPLATE % pinned
            if content == expected:
                print(f"  ✅ source_framework.sh matches template ({pinned})")
            else:
                print(f"  ⚠️  source_framework.sh outdated — run sync migrate to update")

    # Verify Makefile matches the framework template
    mf = path / ".devcontainer/Makefile"
    if not mf.exists():
        print(f"  ❌ Makefile missing")
    else:
        if mf.read_text() == THIN_MAKEFILE:
            print(f"  ✅ Makefile matches template")
        else:
            print(f"  ⚠️  Makefile outdated — run sync migrate to update")

    # Verify a DT-deploying post-create.sh validates credentials first
    _validate_post_create(path)

    # Verify README badges and footer
    _validate_readme(repo_entry, path)

    # Verify docs structure
    _validate_docs(repo_entry, path)

    # Verify the declared delivery block (ENH-152)
    _validate_delivery(path)

    # Verify the declared training variables (brief 445)
    _validate_training_variables(path)


# Deploy functions that consume Dynatrace credentials (DT_OPERATOR_TOKEN) at
# runtime. A post-create.sh that calls any of these MUST first declare the
# credentials via variablesNeeded so a missing Codespaces secret fails loudly
# instead of half-creating the container. dynatraceDeployOperator is always the
# first DT step, so it is sufficient as the trigger.
DT_DEPLOY_FUNCS = ("dynatraceDeployOperator",)


def check_post_create_credentials(content):
    """Guard: a DT-deploying post-create.sh must validate credentials first.

    Returns a list of issue strings. Empty list means OK or not applicable
    (the script does not actively deploy Dynatrace).

    Rules (only active — uncommented — lines count):
      - find the first line that calls a DT_DEPLOY_FUNCS function
      - if none: no Dynatrace deploy, nothing to enforce -> []
      - otherwise require an earlier `variablesNeeded ... DT_OPERATOR_TOKEN:true`
        line; missing or positioned after the deploy is an issue.
    """
    deploy_re = re.compile(r"^\s*(" + "|".join(DT_DEPLOY_FUNCS) + r")\b")
    validate_re = re.compile(r"^\s*variablesNeeded\b.*\bDT_OPERATOR_TOKEN:true\b")

    deploy_line = None
    validate_line = None
    for i, line in enumerate(content.splitlines()):
        if deploy_line is None and deploy_re.match(line):
            deploy_line = i
        if validate_line is None and validate_re.match(line):
            validate_line = i

    if deploy_line is None:
        return []

    if validate_line is None:
        return [
            "deploys Dynatrace (dynatraceDeployOperator) but never calls "
            "variablesNeeded DT_OPERATOR_TOKEN:true — missing credentials would "
            "half-create the container instead of failing loudly"
        ]
    if validate_line > deploy_line:
        return [
            "variablesNeeded DT_OPERATOR_TOKEN:true runs after "
            "dynatraceDeployOperator — credential validation must come first"
        ]
    return []


def _validate_post_create(path):
    """Validate that a DT-deploying post-create.sh validates credentials first."""
    from pathlib import Path

    pc = Path(path) / ".devcontainer/post-create.sh"
    if not pc.exists():
        print(f"  ❌ post-create.sh missing")
        return

    issues = check_post_create_credentials(pc.read_text())
    if issues:
        print(f"  ⚠️  post-create credentials: {len(issues)} issue(s)")
        for issue in issues:
            print(f"    ❌ {issue}")
    else:
        print(f"  ✅ post-create credential validation")

    # The shared-workshop build script deploys Dynatrace too, and is held to
    # the same rule. Optional: most repos have none.
    wpc = Path(path) / ".devcontainer/workshop-post-create.sh"
    if wpc.exists():
        issues = check_post_create_credentials(wpc.read_text())
        if issues:
            print(f"  ⚠️  workshop-post-create credentials: {len(issues)} issue(s)")
            for issue in issues:
                print(f"    ❌ {issue}")
        else:
            print(f"  ✅ workshop-post-create credential validation")


def _validate_delivery(path):
    """Validate the delivery front matter in <docs_dir>/index.md (ENH-152)."""
    from sync.core.delivery import check_repo

    effective, issues = check_repo(path)
    if issues:
        print(f"  ❌ delivery: {len(issues)} issue(s)")
        for issue in issues:
            print(f"    ❌ {issue}")
    else:
        print(
            f"  ✅ delivery: {effective['availability']}, tenancy {effective['tenancy']}, "
            f"shared infra {'yes' if effective['sharedInfra'] else 'no'}"
        )


def check_training_variables(path):
    """(variables, issues) for a training's `variables:` block (brief 445): strict
    parse of dt-tokens.yaml plus drift against devcontainer.json `secrets`."""
    from sync.core.training_vars import check_repo

    return check_repo(path)


def _validate_training_variables(path):
    variables, issues = check_training_variables(path)
    if issues:
        print(f"  ❌ training variables: {len(issues)} issue(s) — sync training-variables --write")
        for issue in issues:
            print(f"    ❌ {issue}")
    elif variables:
        print(f"  ✅ training variables: {', '.join(v.env_var for v in variables)}")


def _validate_docs(repo_entry, path):
    """Validate documentation structure for MkDocs GitHub Pages."""
    from pathlib import Path
    path = Path(path)
    issues = []

    # mkdocs.yaml
    mk = path / "mkdocs.yaml"
    if not mk.exists():
        issues.append("mkdocs.yaml missing")
    else:
        content = mk.read_text()
        if "INHERIT:" not in content:
            issues.append("mkdocs.yaml not using INHERIT pattern")
        if "rum_snippet" not in content:
            issues.append("mkdocs.yaml missing rum_snippet in extra (RUM tracking disabled)")

    # docs/ directory
    docs = path / "docs"
    if not docs.is_dir():
        issues.append("docs/ directory missing")
    else:
        # index.md
        if not (docs / "index.md").exists():
            issues.append("docs/index.md missing")

        # overrides/main.html (for RUM)
        overrides = docs / "overrides"
        if not overrides.is_dir():
            issues.append("docs/overrides/ missing")
        elif not (overrides / "main.html").exists():
            issues.append("docs/overrides/main.html missing")

        # requirements
        reqs = docs / "requirements"
        if not reqs.is_dir():
            issues.append("docs/requirements/ missing")
        elif not (reqs / "requirements-mkdocs.txt").exists():
            issues.append("docs/requirements/requirements-mkdocs.txt missing")

    # GitHub Actions workflow for docs deployment
    ghpages = path / ".github/workflows/deploy-ghpages.yaml"
    if not ghpages.exists():
        issues.append(".github/workflows/deploy-ghpages.yaml missing")

    # Integration tests workflow
    ci = path / ".github/workflows/integration-tests.yaml"
    if not ci.exists():
        issues.append(".github/workflows/integration-tests.yaml missing")

    # .vscode/mcp.json
    mcp = path / ".vscode/mcp.json"
    if not mcp.exists():
        issues.append(".vscode/mcp.json missing")

    # test/integration.sh
    ti = path / ".devcontainer/test/integration.sh"
    if not ti.exists():
        issues.append(".devcontainer/test/integration.sh missing")

    # my_functions.sh
    mf = path / ".devcontainer/util/my_functions.sh"
    if not mf.exists():
        issues.append(".devcontainer/util/my_functions.sh missing")

    # workshop-my-functions.sh is loaded only on a shared machine, which only a
    # training with workshop-post-create.sh has (ENH-186): without that script
    # the file is never sourced anywhere.
    wmf = path / ".devcontainer/util/workshop-my-functions.sh"
    if wmf.exists() and not (path / ".devcontainer/workshop-post-create.sh").exists():
        issues.append(".devcontainer/util/workshop-my-functions.sh without "
                      ".devcontainer/workshop-post-create.sh is never loaded")

    if issues:
        print(f"  ⚠️  repo structure: {len(issues)} issue(s)")
        for issue in issues:
            print(f"    ❌ {issue}")
    else:
        print(f"  ✅ repo structure complete")


def run(args):
    target_repo = args.repo

    try:
        repos = load_repos()
    except Exception as e:
        print(f"x Failed to load repos.yaml: {e}", file=sys.stderr)
        sys.exit(1)

    # Schema validation
    errors = validate_repos(repos)
    if errors:
        print("x Schema validation failed:")
        for err in errors:
            print(f"  - {err}")
        sys.exit(1)

    print("+ Schema validation passed")

    # Always skip codespaces-framework (it's the source of truth, not a consumer)
    repos = [r for r in repos if r.name != "codespaces-framework"]

    # Filter to specific repo if requested
    if target_repo:
        repos = [r for r in repos if r.repo == target_repo or r.name == target_repo]
        if not repos:
            print(f"x Repo '{target_repo}' not found in repos.yaml", file=sys.stderr)
            sys.exit(1)

    # GitHub accessibility check
    gh_errors = []
    for repo_entry in repos:
        owner, name = repo_entry.owner, repo_entry.repo_name
        try:
            exists, archived = check_repo_exists(owner, name)
            if not exists:
                gh_errors.append(
                    f"{repo_entry.url}: not found (404)"
                )
            elif archived and repo_entry.status != "archived":
                gh_errors.append(
                    f"{repo_entry.url}: repo is archived on GitHub but status is '{repo_entry.status}'"
                )
        except GHAPIError as e:
            gh_errors.append(f"{repo_entry.url}: API error: {e.message}")

    if gh_errors:
        print("x GitHub accessibility check failed:")
        for err in gh_errors:
            print(f"  - {err}")
        sys.exit(1)

    print(f"+ All {len(repos)} repos accessible on GitHub")

    # Local clone validation (devcontainer.json, migration status, templates)
    for repo_entry in repos:
        try:
            repo_path = _resolve_repo_path(repo_entry.repo_name)
        except Exception:
            repo_path = None
        _validate_local(repo_entry, repo_path)

    print("\n+ validation complete")
