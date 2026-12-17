"""sync check-tenant — refuse an invalid .devcontainer/tenant.yaml (brief 466).

Runs against one training checkout (default: the current directory), so a training repo's own CI
can call it. Exit 0 = valid (including no file, which means Orbital touches nothing); exit 1 =
invalid, with every issue printed. Mirror of Orbital's shared/tenant_manifest.py.
"""

import sys

from sync.core.tenant_manifest import check_repo


def run(args):
    path = getattr(args, "path", ".") or "."
    res = check_repo(path)
    if res["status"] == "invalid":
        print(f"x tenant: {len(res['issues'])} issue(s) in {path}")
        for issue in res["issues"]:
            print(f"  - {issue}")
        sys.exit(1)
    if res["status"] == "absent":
        print("+ tenant: no .devcontainer/tenant.yaml (Orbital applies nothing)")
        return
    kinds = {}
    for it in res["items"]:
        kinds[it["type"]] = kinds.get(it["type"], 0) + 1
    print(f"+ tenant: {len(res['items'])} item(s) ({', '.join(f'{n} {k}' for k, n in sorted(kinds.items()))}); "
          f"applying needs: {', '.join(res['permissions']) or 'nothing'}")
