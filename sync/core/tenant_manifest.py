"""sync check-tenant core — MIRROR of orbital shared/tenant_manifest.py (brief 466). Change both or neither;
sync/tests/test_core_tenant_manifest.py carries the same cases.

Per-training tenant manifest (brief 466) — what a training needs on its tenant, declared by the training.

A training says, in ``.devcontainer/tenant.yaml`` (next to ``delivery.yaml``), what must be
true of the tenant its learners work in. Orbital applies ONLY what is declared; a training
with no file touches nothing. This module is the schema + validator; it applies nothing.

    version: 1
    items:
      - id: assist                       # unique within the file
        type: settings                   # settings | extension | cloud_connection | app | bucket | requires
        schemaId: service:davis.copilot.datamining-blocklist
        scope: environment
        value: {enableCopilot: true, piiBlockingEnabled: true}   # ONLY these fields are written
      - id: aws-ext
        type: extension
        name: com.dynatrace.extension.da-aws
        version: latest                  # latest | an exact x.y.z
      - id: aws-conn
        type: cloud_connection
        provider: aws                    # aws | azure | gcp
        step: learner                    # learner (a lab step does it) | automated
      - id: can-write-rum
        type: requires                   # CHECK only, never widens anything
        permission: rum:frontends:write

``launchpad: {welcome: "…"}`` is optional (brief 468): the welcome line of the home launchpad, plain text 1-120
chars; with it ``items`` may be empty or absent. Read it with ``launchpad_welcome(resolve(text))``.

``mode`` is ``apply`` (default) or ``check`` (verify only, never write). ``requires`` is always check.
Unknown keys, bad values, duplicate ids and a missing ``version`` make the file INVALID, never defaulted.
``required_permissions`` lists what applying the manifest needs, so the delta against today's
service-user policy (dashboard/tenant_policy.py) is computed, not guessed.
"""

from __future__ import annotations

import re
from typing import Any

import yaml

FILE = ".devcontainer/tenant.yaml"
VERSION = 1
TYPES = ("settings", "extension", "cloud_connection", "app", "bucket", "requires")
MODES = ("apply", "check")
PROVIDERS = ("aws", "azure", "gcp")
STEPS = ("learner", "automated")

_ID = re.compile(r"^[a-z0-9][a-z0-9-]{0,39}$")
_SCHEMA_ID = re.compile(r"^(builtin|app|service):[A-Za-z0-9_.:-]+$")
_EXT_NAME = re.compile(r"^[a-z0-9][a-z0-9.-]*\.[a-z0-9.-]+$")
_APP_ID = re.compile(r"^[a-z0-9][a-z0-9.-]*\.[a-z0-9.-]+$")
_VERSION = re.compile(r"^(latest|\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?)$")
_PERMISSION = re.compile(r"^[a-z][a-z0-9-]*:[a-z][a-z0-9.-]*:[a-z][a-z0-9.-]*$")
_BUCKET = re.compile(r"^[a-z][a-z0-9_-]{2,99}$")
_SCOPE = re.compile(r"^(environment|[A-Za-z][A-Za-z0-9_:.-]*)$")

# type -> keys allowed beyond id/type/mode (value True = required)
_KEYS = {
    "settings": {"schemaId": True, "scope": False, "value": True},
    "extension": {"name": True, "version": False},
    "cloud_connection": {"provider": True, "step": False},
    "app": {"appId": True, "version": False},
    "bucket": {"name": True, "retentionDays": True, "table": False},
    "requires": {"permission": True},
}

# What APPLYING each type asks of the service user. `requires` needs none (it only reads the
# effective permissions). settings under an `app:` schema also need the app's own scopes, not listed.
_PERMS = {
    "settings": ["settings:objects:read", "settings:objects:write", "settings:schemas:read"],
    "extension": ["extensions:definitions:read", "extensions:definitions:write"],
    "cloud_connection": ["extensions:configurations:read", "extensions:configurations:write",
                         "extensions:definitions:read"],
    "app": ["app-engine:apps:install"],
    "bucket": ["storage:buckets:write"],
    "requires": [],
}


class TenantManifestError(ValueError):
    """The file is not YAML, or not a mapping."""


def parse(text: str) -> Any:
    try:
        return yaml.safe_load(text)
    except yaml.YAMLError as e:
        raise TenantManifestError(f"tenant.yaml is not valid YAML: {e}") from e


def check(data: Any) -> tuple[list[dict], list[str]]:
    """Return ``(items, issues)``. ``items`` has defaults filled (mode); empty ``issues`` = valid."""
    issues: list[str] = []
    if not isinstance(data, dict):
        return [], ["tenant.yaml must be a mapping with version and items"]
    for k in data:
        if k not in ("version", "items", "launchpad"):
            issues.append(f"unknown key {k!r} (allowed: version, items, launchpad)")
    if data.get("version") != VERSION:
        issues.append(f"version must be {VERSION}")
    has_lp = "launchpad" in data
    if has_lp:
        issues += _check_launchpad(data["launchpad"])
    raw = data.get("items")
    if raw is None and has_lp:
        return [], issues                      # a manifest that only sets the launchpad text
    if not isinstance(raw, list) or (not raw and not has_lp):
        return [], issues + ["items must be a non-empty list"]
    items, seen = [], set()
    for n, it in enumerate(raw):
        where = f"items[{n}]"
        if not isinstance(it, dict):
            issues.append(f"{where} must be a mapping")
            continue
        iid = it.get("id")
        if not isinstance(iid, str) or not _ID.match(iid):
            issues.append(f"{where}.id must be lowercase letters, digits, dashes (max 40)")
        elif iid in seen:
            issues.append(f"{where}.id {iid!r} is used twice")
        else:
            seen.add(iid)
        where = f"items[{iid if isinstance(iid, str) else n}]"
        typ = it.get("type")
        if typ not in TYPES:
            issues.append(f"{where}.type must be one of {', '.join(TYPES)}")
            continue
        allowed = _KEYS[typ]
        for k in it:
            if k not in ("id", "type", "mode", *allowed):
                issues.append(f"{where}: unknown key {k!r} for type {typ}")
        for k, req in allowed.items():
            if req and k not in it:
                issues.append(f"{where}: {k} is required for type {typ}")
        mode = it.get("mode", "check" if typ == "requires" else "apply")
        if mode not in MODES:
            issues.append(f"{where}.mode must be apply or check")
        elif typ == "requires" and mode != "check":
            issues.append(f"{where}: requires is check-only")
            mode = "check"
        issues += _check_values(where, typ, it)
        items.append({**it, "mode": "check" if typ == "requires" else mode})
    return items, issues


WELCOME_MAX = 120


def _check_launchpad(lp: Any) -> list[str]:
    if not isinstance(lp, dict):
        return ["launchpad must be a mapping (only welcome is allowed)"]
    out = [f"launchpad: unknown key {k!r} (allowed: welcome)" for k in lp if k != "welcome"]
    w = lp.get("welcome")
    if "welcome" not in lp:
        out.append("launchpad.welcome is required")
    elif not isinstance(w, str) or not w.strip() or len(w) > WELCOME_MAX or any(ord(c) < 32 for c in w):
        out.append(f"launchpad.welcome must be plain text, 1-{WELCOME_MAX} characters, one line")
    return out


def _check_values(where: str, typ: str, it: dict) -> list[str]:
    out: list[str] = []

    def bad(key, rule):
        if key in it:
            out.append(f"{where}.{key} {rule}")

    if typ == "settings":
        if "schemaId" in it and not (isinstance(it["schemaId"], str) and _SCHEMA_ID.match(it["schemaId"])):
            bad("schemaId", "must look like builtin:…, app:… or service:…")
        if "scope" in it and not (isinstance(it["scope"], str) and _SCOPE.match(it["scope"])):
            bad("scope", "must be 'environment' or an entity/scope id")
        if "value" in it and not (isinstance(it["value"], dict) and it["value"]):
            bad("value", "must be a non-empty mapping (only these fields are written)")
    elif typ == "extension":
        if "name" in it and not (isinstance(it["name"], str) and _EXT_NAME.match(it["name"])):
            bad("name", "must be an extension id such as com.dynatrace.extension.da-aws")
        if "version" in it and not (isinstance(it["version"], str) and _VERSION.match(it["version"])):
            bad("version", "must be 'latest' or an exact x.y.z")
    elif typ == "cloud_connection":
        if it.get("provider") not in PROVIDERS and "provider" in it:
            bad("provider", f"must be one of {', '.join(PROVIDERS)}")
        if "step" in it and it["step"] not in STEPS:
            bad("step", f"must be one of {', '.join(STEPS)}")
    elif typ == "app":
        if "appId" in it and not (isinstance(it["appId"], str) and _APP_ID.match(it["appId"])):
            bad("appId", "must be an app id such as dynatrace.devobs.debugger")
        if "version" in it and not (isinstance(it["version"], str) and _VERSION.match(it["version"])):
            bad("version", "must be 'latest' or an exact x.y.z")
    elif typ == "bucket":
        if "name" in it and not (isinstance(it["name"], str) and _BUCKET.match(it["name"])):
            bad("name", "must be a bucket name (lowercase, digits, _ -)")
        rd = it.get("retentionDays")
        if "retentionDays" in it and not (isinstance(rd, int) and not isinstance(rd, bool) and 1 <= rd <= 3650):
            bad("retentionDays", "must be an integer 1..3650")
    elif typ == "requires":
        if "permission" in it and not (isinstance(it["permission"], str) and _PERMISSION.match(it["permission"])):
            bad("permission", "must look like service:resource:action")
    return out


def required_permissions(items: list[dict]) -> list[str]:
    """What applying the manifest's `apply` items asks of the service user, in order, once each."""
    out: list[str] = []
    for it in items:
        if it.get("mode") != "apply":
            continue
        for p in _PERMS[it["type"]]:
            if p not in out:
                out.append(p)
    return out


def resolve(text: str | None) -> dict:
    """Wire shape: ``{status: absent|valid|invalid, items, issues, permissions}``. Absent = touch nothing."""
    if text is None:
        return {"status": "absent", "items": [], "issues": [], "permissions": [], "launchpad": {}}
    try:
        items, issues = check(parse(text))
    except TenantManifestError as e:
        return {"status": "invalid", "items": [], "issues": [str(e)], "permissions": [], "launchpad": {}}
    if issues:
        return {"status": "invalid", "items": [], "issues": issues, "permissions": [], "launchpad": {}}
    lp = data_lp(text)
    return {"status": "valid", "items": items, "issues": [], "permissions": required_permissions(items),
            "launchpad": lp}


def data_lp(text: str) -> dict:
    """The validated launchpad mapping of an already-valid file, else {}."""
    d = parse(text)
    return dict(d["launchpad"]) if isinstance(d, dict) and isinstance(d.get("launchpad"), dict) else {}


def launchpad_welcome(resolved: dict | None) -> str:
    """The welcome line of a ``resolve()`` answer; "" when absent or the file is invalid
    (invalid never falls back to anything else: the caller keeps its own default)."""
    if not resolved or resolved.get("status") != "valid":
        return ""
    return str((resolved.get("launchpad") or {}).get("welcome") or "")


def check_repo(path: str = ".") -> dict:
    """``resolve`` for a training checkout: reads ``.devcontainer/tenant.yaml`` (absent = no items)."""
    import os
    f = os.path.join(path, FILE)
    if not os.path.isfile(f):
        return resolve(None)
    with open(f, encoding="utf-8") as fh:
        return resolve(fh.read())
