"""Training variables: the `variables:` block of .devcontainer/yaml/dt-tokens.yaml (brief 445).

A training declares the values it needs that are ASSIGNED by a person, never minted:

    variables:
      - env_var: WORKSHOP_DISPENSER_URL
        source: assigned          # the only value; minted tokens stay under `tokens:`
        secret: false             # plain: writers and trainers may read the value
        required: true            # default true: a missing value is an ERROR at start
        description: Dispenser endpoint (advanced track).
        documentationUrl: https://dynatrace-wwse.github.io/enablement-otel-at-scale/00-setup/

Orbital stores the values (org value per training, workshop override per workshop) and
writes them into the seat's .devcontainer/.env. GitHub Codespaces knows nothing about
dt-tokens.yaml, so the same names are mirrored into devcontainer.json's `"secrets"`
section, which makes Codespaces prompt for them.

Owner decision D1 (2026-12-15): the mirror replaces ONLY the `"secrets"` section. Every
other byte of devcontainer.json belongs to the author and is never rewritten, and the
drift check compares only that section — only the declared names in it, in fact:
entries the author added by hand (DT_ENVIRONMENT, …) are kept as they are.

The parse is STRICT. A typo in the block (an unknown key, a wrong type, a bad name) is
an error, never a silent fallback to "no variables": a fallback would start every
environment without the value and without an error — the one outcome the owner ruled
out. Orbital applies the same rules (provisioning/training_vars.py); keep them equal.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path

import yaml

TOKENS_FILE = ".devcontainer/yaml/dt-tokens.yaml"
DEVCONTAINER_FILE = ".devcontainer/devcontainer.json"

NAME_RE = re.compile(r"^[A-Z][A-Z0-9_]{2,63}$")
# Prefixes and names Orbital or the framework write themselves. A training variable
# with one of these names could override a minted token or Orbital's own lines.
RESERVED_PREFIXES = ("DT_", "ORBITAL_", "TK_", "GITHUB_", "CODESPACE", "FRAMEWORK_",
                     "GH_", "AWS_", "KUBE", "K8S_", "OTEL_")
RESERVED_NAMES = frozenset({
    "PATH", "HOME", "USER", "SHELL", "LANG", "TERM", "PWD", "HOSTNAME", "LOGNAME",
    "REPO_PATH", "INSTANTIATION_TYPE", "ENV_FILE", "COUNT_FILE", "RUN_ENV",
    "CLUSTER_ENGINE", "CLUSTER_NAME",
})
MAX_VARIABLES = 16
MAX_DESCRIPTION = 300
ALLOWED_KEYS = frozenset({"env_var", "source", "secret", "required", "description",
                          "documentationUrl"})
SOURCES = ("assigned",)


class TrainingVariablesInvalid(ValueError):
    """The `variables:` block exists but is not valid. Carries every issue found."""

    def __init__(self, issues: list[str]):
        super().__init__("; ".join(issues))
        self.issues = issues


@dataclass(frozen=True)
class TrainingVariable:
    env_var: str
    secret: bool = False
    required: bool = True
    description: str = ""
    documentation_url: str = ""
    source: str = "assigned"

    def prompt_entry(self) -> dict:
        """The devcontainer.json `secrets` entry Codespaces prompts with."""
        entry = {"description": self.description or self.env_var}
        if self.documentation_url:
            entry["documentationUrl"] = self.documentation_url
        return entry


def reserved(name: str) -> bool:
    return name in RESERVED_NAMES or name.startswith(RESERVED_PREFIXES)


def parse_variables(data) -> list[TrainingVariable]:
    """The `variables:` list of one parsed dt-tokens.yaml mapping, strictly.

    Absent or empty → []. Anything malformed raises TrainingVariablesInvalid with
    every issue, so one run reports them all.
    """
    if data is None:
        return []
    if not isinstance(data, dict):
        raise TrainingVariablesInvalid(["dt-tokens.yaml is not a mapping"])
    block = data.get("variables")
    if block is None:
        return []
    if not isinstance(block, list):
        raise TrainingVariablesInvalid(["variables: must be a list"])
    issues: list[str] = []
    out: list[TrainingVariable] = []
    seen: set[str] = set()
    if len(block) > MAX_VARIABLES:
        issues.append(f"variables: {len(block)} declared, at most {MAX_VARIABLES}")
    for i, item in enumerate(block):
        where = f"variables[{i}]"
        if not isinstance(item, dict):
            issues.append(f"{where}: must be a mapping")
            continue
        unknown = sorted(set(map(str, item)) - ALLOWED_KEYS)
        if unknown:
            issues.append(f"{where}: unknown key(s) {', '.join(unknown)} "
                          f"(allowed: {', '.join(sorted(ALLOWED_KEYS))})")
        name = item.get("env_var")
        if not isinstance(name, str) or not NAME_RE.match(name):
            issues.append(f"{where}: env_var {name!r} must match {NAME_RE.pattern}")
            continue
        where = f"variables[{i}] {name}"
        if reserved(name):
            issues.append(f"{where}: name is reserved (DT_*, ORBITAL_*, … are written "
                          "by Orbital or the framework)")
        if name in seen:
            issues.append(f"{where}: declared twice")
        seen.add(name)
        source = item.get("source", "assigned")
        if source not in SOURCES:
            issues.append(f"{where}: source {source!r} is not supported "
                          "(only 'assigned'; minted tokens go under tokens:)")
        flags = {}
        for key, default in (("secret", False), ("required", True)):
            val = item.get(key, default)
            if not isinstance(val, bool):
                issues.append(f"{where}: {key} must be true or false, got {val!r}")
                val = default
            flags[key] = val
        desc = item.get("description", "")
        if not isinstance(desc, str):
            issues.append(f"{where}: description must be text")
            desc = ""
        elif len(desc) > MAX_DESCRIPTION or "\n" in desc.strip():
            issues.append(f"{where}: description must be one line, "
                          f"at most {MAX_DESCRIPTION} characters")
        url = item.get("documentationUrl", "")
        if not isinstance(url, str) or (url and not url.startswith("https://")):
            issues.append(f"{where}: documentationUrl must be an https:// URL")
            url = ""
        out.append(TrainingVariable(env_var=name, secret=flags["secret"],
                                    required=flags["required"],
                                    description=desc.strip(),
                                    documentation_url=url, source="assigned"))
    if issues:
        raise TrainingVariablesInvalid(issues)
    return out


def load_repo_variables(repo_path) -> list[TrainingVariable]:
    """The repo's declared variables. No repo dt-tokens.yaml → [] (the framework
    default declares none). A YAML error is an error, not 'no variables'."""
    f = Path(repo_path) / TOKENS_FILE
    if not f.is_file():
        return []
    try:
        data = yaml.safe_load(f.read_text())
    except yaml.YAMLError as exc:
        raise TrainingVariablesInvalid([f"{TOKENS_FILE}: YAML error: {exc}"]) from exc
    return parse_variables(data)


# ── devcontainer.json: find and replace ONLY the "secrets" section ──────────


def _scan(text: str):
    """Yield (index, char) for every character OUTSIDE strings and comments, and
    ("str", start, end) tokens for strings. JSONC: // and /* */ comments."""
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == '"':
                    break
                j += 1
            yield ("str", i, j + 1)
            i = j + 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        yield ("ch", i, c)
        i += 1


def find_prompt_section(text: str):
    """(value_start, value_end) of the root object's `"secrets"` value — the span
    from its `{` to its matching `}` inclusive — or None when there is none.
    Also returns the root object's closing brace index as the third element."""
    depth = 0
    root_close = None
    pending_key = None          # a string at depth 1, waiting for its ':'
    want_value = False
    start = None
    for tok in _scan(text):
        if tok[0] == "str":
            if depth == 1 and not want_value:
                pending_key = text[tok[1] + 1:tok[2] - 1]
            continue
        _, i, c = tok
        if c in " \t\r\n":
            continue
        if depth == 1 and c == ":" and pending_key is not None:
            want_value = pending_key == "secrets"
            pending_key = None
            continue
        if c in "{[":
            if depth == 1 and want_value and c == "{" and start is None:
                start = i
                section_depth = depth + 1
            depth += 1
            continue
        if c in "}]":
            depth -= 1
            if start is not None and depth == section_depth - 1 and c == "}" \
                    and want_value:
                return start, i + 1, None
            if depth == 0:
                root_close = i
            continue
        if depth == 1 and c == ",":
            want_value = False
            pending_key = None
    return None if root_close is None else (None, None, root_close)


def _loads_jsonc(fragment: str):
    cleaned = "".join(t[2] if t[0] == "ch" else fragment[t[1]:t[2]]
                      for t in _scan(fragment))
    cleaned = re.sub(r",\s*([}\]])", r"\1", cleaned)
    return json.loads(cleaned)


def read_prompt_section(text: str) -> dict | None:
    """The parsed `"secrets"` object, {} when the key is absent, None when the
    file has no root object or the section is not valid JSON(C)."""
    found = find_prompt_section(text)
    if found is None:
        return None
    s, e, _ = found
    if s is None:
        return {}
    try:
        val = _loads_jsonc(text[s:e])
    except json.JSONDecodeError:
        return None
    return val if isinstance(val, dict) else None


def drift(variables: list[TrainingVariable], prompts: dict) -> list[str]:
    """Declared variables whose secrets entry is missing or differs."""
    out = []
    for v in variables:
        got = prompts.get(v.env_var)
        if got is None:
            out.append(f"{v.env_var}: missing from devcontainer.json secrets")
        elif got != v.prompt_entry():
            out.append(f"{v.env_var}: devcontainer.json secrets entry differs from "
                       "dt-tokens.yaml (description / documentationUrl)")
    return out


def _render(prompts: dict, indent: str) -> str:
    body = json.dumps(prompts, indent=2, ensure_ascii=False)
    return body.replace("\n", "\n" + indent)


def write_prompt_section(text: str, variables: list[TrainingVariable]) -> str:
    """`text` with ONLY the `"secrets"` section changed: declared variables set to
    their generated entry, every other entry kept. Adds the section when absent.
    Raises ValueError when the file has no root object or an unreadable section."""
    found = find_prompt_section(text)
    if found is None:
        raise ValueError("devcontainer.json has no root object")
    s, e, root_close = found
    if s is not None:
        current = read_prompt_section(text)
        if current is None:
            raise ValueError("devcontainer.json secrets section is not valid JSON")
        merged = dict(current)
        for v in variables:
            merged[v.env_var] = v.prompt_entry()
        line_start = text.rfind("\n", 0, s) + 1
        indent = re.match(r"[ \t]*", text[line_start:]).group(0)
        return text[:s] + _render(merged, indent) + text[e:]
    merged = {v.env_var: v.prompt_entry() for v in variables}
    if not merged:
        return text
    # Insert before the root's closing brace; add a comma after the last member
    # unless the object is empty or already ends with one.
    last = None
    for tok in _scan(text[:root_close]):
        if tok[0] == "str":
            last = "x"
        elif tok[2] not in " \t\r\n":
            last = tok[2]
    sep = "" if last in ("{", ",") else ","
    head = text[:root_close].rstrip()
    return (head + sep + '\n  "secrets": ' + _render(merged, "  ") + "\n"
            + text[root_close:])


def check_repo(repo_path) -> tuple[list[TrainingVariable], list[str]]:
    """(variables, issues) for one training checkout. Issues cover an invalid
    block and drift between dt-tokens.yaml and devcontainer.json `secrets`."""
    try:
        variables = load_repo_variables(repo_path)
    except TrainingVariablesInvalid as exc:
        return [], [f"dt-tokens.yaml {i}" for i in exc.issues]
    if not variables:
        return [], []
    dc = Path(repo_path) / DEVCONTAINER_FILE
    if not dc.is_file():
        return variables, [f"{DEVCONTAINER_FILE} missing"]
    prompts = read_prompt_section(dc.read_text())
    if prompts is None:
        return variables, [f"{DEVCONTAINER_FILE}: could not read the secrets section"]
    return variables, drift(variables, prompts)
