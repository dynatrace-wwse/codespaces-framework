"""sync training-variables — check (or regenerate) a training's declared variables (brief 445).

Reads the `variables:` block of .devcontainer/yaml/dt-tokens.yaml strictly and compares
each declared name against devcontainer.json's `"secrets"` section, which is what makes
GitHub Codespaces prompt for it. `--write` regenerates ONLY that section: declared names
get their generated entry, every other entry and every other byte of devcontainer.json
stay the author's (owner decision D1).

Exit 0 = valid and in sync (including no block at all); exit 1 = invalid or drifted.
A training repo's own CI can run it against its checkout.
"""

import sys
from pathlib import Path

from sync.core.training_vars import (
    DEVCONTAINER_FILE, TrainingVariablesInvalid, check_repo, load_repo_variables,
    write_prompt_section,
)


def run(args):
    path = Path(getattr(args, "path", ".") or ".")
    if getattr(args, "write", False):
        try:
            variables = load_repo_variables(path)
        except TrainingVariablesInvalid as exc:
            print(f"x training variables: {len(exc.issues)} issue(s) in {path}")
            for issue in exc.issues:
                print(f"  - dt-tokens.yaml {issue}")
            sys.exit(1)
        dc = path / DEVCONTAINER_FILE
        if variables and dc.is_file():
            before = dc.read_text()
            try:
                after = write_prompt_section(before, variables)
            except ValueError as exc:
                print(f"x training variables: {exc}")
                sys.exit(1)
            if after != before:
                dc.write_text(after)
                print(f"~ {DEVCONTAINER_FILE}: secrets section regenerated "
                      f"({len(variables)} declared variable(s))")
    variables, issues = check_repo(path)
    if issues:
        print(f"x training variables: {len(issues)} issue(s) in {path}")
        for issue in issues:
            print(f"  - {issue}")
        if any("devcontainer.json" in i for i in issues):
            print("  fix: sync training-variables --write")
        sys.exit(1)
    if not variables:
        print("+ training variables: none declared")
        return
    names = ", ".join(f"{v.env_var}{' (secret)' if v.secret else ''}"
                      f"{'' if v.required else ' (optional)'}" for v in variables)
    print(f"+ training variables: {names}; devcontainer.json secrets in sync")
