#!/usr/bin/env python3
"""Sync CLI — framework version management across dynatrace-wwse repos."""

import argparse
import sys

try:
    import argcomplete
    _HAS_ARGCOMPLETE = True
except ImportError:
    _HAS_ARGCOMPLETE = False


def main():
    parser = argparse.ArgumentParser(
        prog="sync",
        description="Manage framework versions across dynatrace-wwse repos",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    # push-update
    pu = subparsers.add_parser(
        "push-update", help="Pull main, branch, migrate, commit, push, create PR"
    )
    pu.add_argument(
        "--framework-version", default=None, help="Target framework version (X.Y.Z). Defaults to the latest git tag."
    )
    pu.add_argument("--repo", help="Target a specific repo (default: all sync-managed)")
    pu.add_argument("--dry-run", action="store_true", help="Preview changes without creating PRs")
    pu.add_argument("--force", action="store_true", help="Update even if already at target version")
    pu.add_argument("--auto-merge", action="store_true", help="Enable auto-merge on created PRs")
    pu.add_argument("--json", action="store_true", dest="json_output", help="JSON output")

    # status
    st = subparsers.add_parser("status", help="Show version drift across repos")
    st.add_argument("--json", action="store_true", dest="json_output", help="JSON output")

    # diff
    di = subparsers.add_parser("diff", help="Preview what push-update would change")
    di.add_argument("--framework-version", help="Target version (default: latest tag)")
    di.add_argument("--json", action="store_true", dest="json_output", help="JSON output")

    # validate
    va = subparsers.add_parser("validate", help="Validate repos.yaml and local repo state")
    va.add_argument("--repo", help="Validate a specific repo entry")

    # tag
    tg = subparsers.add_parser(
        "tag", help="Create combined version tags (vFramework_RepoVersion) on consumer repos"
    )
    tg.add_argument(
        "--framework-version", required=True, help="Framework version (e.g. 1.2.5)"
    )
    tg.add_argument(
        "--bump",
        choices=["patch", "minor", "major"],
        help="Bump the repo version part before tagging",
    )
    tg.add_argument("--release", action="store_true", help="Create GitHub Releases with auto-generated notes")
    tg.add_argument("--force", action="store_true", help="Skip pre-flight checks")
    tg.add_argument("--dry-run", action="store_true", help="Preview without creating tags")
    tg.add_argument("--repo", help="Target a specific repo (default: all sync-managed)")
    tg.add_argument("--exclude", help="Exclude a specific repo name")

    # bump-repo-version
    br = subparsers.add_parser("bump-repo-version", help="Bump repo version component")
    br.add_argument(
        "--part",
        choices=["patch", "minor", "major"],
        default="patch",
        help="Version part to bump (default: patch)",
    )
    br.add_argument("--repo", required=True, help="Target repo (owner/name)")

    # migrate-mkdocs
    mm = subparsers.add_parser(
        "migrate-mkdocs", help="Migrate mkdocs.yaml to INHERIT pattern"
    )
    mm.add_argument("--repo", required=True, help="Target repo (owner/name)")
    mm.add_argument("--dry-run", action="store_true", help="Preview without changes")

    # list
    ls = subparsers.add_parser("list", help="List registered repos")
    ls.add_argument("--ci-enabled", action="store_true", help="Only repos with ci: true")
    ls.add_argument("--sync-managed", action="store_true", help="Only sync-managed repos")
    ls.add_argument("--json", action="store_true", dest="json_output", help="JSON output")

    # migrate
    mi = subparsers.add_parser(
        "migrate",
        help="Migrate repos from repos.yaml to versioned pull model",
    )
    mi.add_argument(
        "--repo",
        help="Migrate a specific repo (default: all sync-managed repos)",
    )
    mi.add_argument(
        "--framework-version",
        default="1.2.7",
        help="Framework version to pin (default: 1.2.7)",
    )
    mi.add_argument("--dry-run", action="store_true", help="Audit only, no changes")

    # release
    rl = subparsers.add_parser(
        "release",
        help="Create GitHub Release for current or bumped framework version",
    )
    rl.add_argument(
        "--part",
        choices=["patch", "minor", "major"],
        default=None,
        help="Bump version (patch/minor/major) before releasing. Omit to release the current tag.",
    )
    rl.add_argument("--dry-run", action="store_true", help="Preview without tagging/pushing")

    # list-pr
    lp = subparsers.add_parser(
        "list-pr",
        help="List open PRs across repos, optionally approve/merge passing ones",
    )
    lp.add_argument("--framework-version", help="Filter PRs by sync branch version")
    lp.add_argument("--repo", help="Target a specific repo (default: all sync-managed)")
    lp.add_argument("--approve", action="store_true", help="Approve PRs with passing CI")
    lp.add_argument("--merge", action="store_true", help="Merge passing PRs")
    lp.add_argument("--close", action="store_true", help="Close matching PRs")
    lp.add_argument("-c", "--comment", help="Comment to add when closing PRs")
    lp.add_argument("--failed", action="store_true", help="Show only failing PRs with error details from CI logs")

    # list-issues
    li = subparsers.add_parser(
        "list-issues",
        help="List open issues across repos",
    )
    li.add_argument("--repo", help="Target a specific repo (default: all sync-managed)")
    li.add_argument("--label", help="Filter by label")

    # clone
    cl = subparsers.add_parser(
        "clone",
        help="Clone all repos from repos.yaml that aren't local yet",
    )
    cl.add_argument("--repo", help="Clone a specific repo")
    cl.add_argument("--all", action="store_true", dest="clone_all",
                    help="Include non-sync-managed repos (website, tracker, etc.)")

    # protect-main
    pm = subparsers.add_parser(
        "protect-main",
        help="Enable branch protection on the default branch (require CI, enforce admins)",
    )
    pm.add_argument("--repo", help="Target a specific repo (owner/name or name; accepts repos outside repos.yaml)")
    pm.add_argument("--branch", help="Override branch name (default: resolve from GitHub API)")
    pm.add_argument("--check", action="append", metavar="CONTEXT",
                    help="Required status-check context (repeatable; default: codespaces-integration-test-with-dynatrace-deployment)")
    pm.add_argument("--dry-run", action="store_true", help="Preview without applying")

    # cleanup-branches
    cb = subparsers.add_parser(
        "cleanup-branches",
        help="Delete merged branches (local + remote) across repos",
    )
    cb.add_argument("--repo", help="Target a specific repo (default: all sync-managed)")
    cb.add_argument("--dry-run", action="store_true", help="List branches without deleting")

    # checkout
    co = subparsers.add_parser(
        "checkout",
        help="Checkout main across repos and show status",
    )
    co.add_argument("--repo", help="Target a specific repo (default: all sync-managed)")
    co.add_argument("--pull", action="store_true", help="Pull latest from origin after checkout")

    # ci-status
    cs = subparsers.add_parser(
        "ci-status",
        help="Show latest CI run status across repos",
    )
    cs.add_argument("--repo", help="Target a specific repo (default: all with ci: true)")
    cs.add_argument("--all", action="store_true", dest="all_workflows",
                    help="Show all workflows (default: latest per workflow)")

    # revert
    rv = subparsers.add_parser(
        "revert",
        help="Revert uncommitted changes in repos (undo migrate, etc.)",
    )
    rv.add_argument("--repo", help="Revert a specific repo (default: all sync-managed repos)")

    # generate-registry
    gr = subparsers.add_parser(
        "generate-registry", help="Generate HTML registry page"
    )
    gr.add_argument("--output", required=True, help="Output HTML file path")

    # generate-json
    gj = subparsers.add_parser(
        "generate-json", help="Generate repos.json for the org GitHub Pages registry"
    )
    gj.add_argument("--output", help="Output file path (default: stdout)")

    # check-delivery (ENH-152)
    cd = subparsers.add_parser(
        "check-delivery",
        help="Check a training repo's delivery front matter; exit 1 when invalid",
    )
    cd.add_argument("path", nargs="?", default=".", help="Training repo checkout (default: .)")

    # check-tenant (brief 466)
    ct = subparsers.add_parser(
        "check-tenant",
        help="Check a training repo's .devcontainer/tenant.yaml; exit 1 when invalid",
    )
    ct.add_argument("path", nargs="?", default=".", help="Training repo checkout (default: .)")

    # training-variables (brief 445)
    tv = subparsers.add_parser(
        "training-variables",
        help="Check a training's dt-tokens.yaml variables against devcontainer.json secrets; exit 1 when invalid",
    )
    tv.add_argument("path", nargs="?", default=".", help="Training repo checkout (default: .)")
    tv.add_argument("--write", action="store_true",
                    help="Regenerate ONLY the devcontainer.json secrets section from the declaration")

    if _HAS_ARGCOMPLETE:
        argcomplete.autocomplete(parser)

    args = parser.parse_args()

    # Import and dispatch to command handlers
    if args.command == "push-update":
        from sync.commands.push_update import run
    elif args.command == "status":
        from sync.commands.status import run
    elif args.command == "diff":
        from sync.commands.diff_cmd import run
    elif args.command == "validate":
        from sync.commands.validate import run
    elif args.command == "tag":
        from sync.commands.tag import run
    elif args.command == "bump-repo-version":
        from sync.commands.bump_repo_version import run
    elif args.command == "migrate-mkdocs":
        from sync.commands.migrate_mkdocs import run
    elif args.command == "list":
        from sync.commands.list_cmd import run
    elif args.command == "migrate":
        from sync.commands.migrate import run
    elif args.command == "release":
        from sync.commands.release import run
    elif args.command == "list-pr":
        from sync.commands.list_pr import run
    elif args.command == "list-issues":
        from sync.commands.list_issues import run
    elif args.command == "clone":
        from sync.commands.clone import run
    elif args.command == "protect-main":
        from sync.commands.protect_main import run
    elif args.command == "cleanup-branches":
        from sync.commands.cleanup_branches import run
    elif args.command == "checkout":
        from sync.commands.checkout import run
    elif args.command == "ci-status":
        from sync.commands.ci_status import run
    elif args.command == "revert":
        from sync.commands.revert import run
    elif args.command == "generate-registry":
        from sync.commands.generate_registry import run
    elif args.command == "generate-json":
        from sync.commands.generate_json import run
    elif args.command == "check-delivery":
        from sync.commands.check_delivery import run
    elif args.command == "check-tenant":
        from sync.commands.check_tenant import run
    elif args.command == "training-variables":
        from sync.commands.training_variables import run
    else:
        parser.print_help()
        sys.exit(1)

    run(args)


if __name__ == "__main__":
    main()
