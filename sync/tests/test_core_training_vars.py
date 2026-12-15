"""Tests for sync.core.training_vars and `sync training-variables` (brief 445).

Every rule is proven with its negative: a valid block passes AND each typo fails,
so the strict parse could not be a parser that accepts everything.
"""

import json
import shutil
import textwrap
from pathlib import Path
from types import SimpleNamespace

import pytest
import yaml

from sync.core import training_vars as tv
from sync.commands import training_variables as cmd
from sync.commands.validate import check_training_variables

FRAMEWORK_DC = Path(__file__).resolve().parents[2] / ".devcontainer/devcontainer.json"

GOOD = textwrap.dedent("""\
    tokens:
      - name_suffix: operator
        env_var: DT_OPERATOR_TOKEN
        scopes: [entities.read]
    variables:
      - env_var: WORKSHOP_DISPENSER_URL
        source: assigned
        secret: false
        required: true
        description: Dispenser endpoint (advanced track).
        documentationUrl: https://example.invalid/00-setup/
      - env_var: WORKSHOP_ROOM_PASSWORD
        secret: true
        description: Room password. Rotate per event.
    """)


def _repo(tmp_path, tokens=GOOD, dc_text=None):
    (tmp_path / ".devcontainer/yaml").mkdir(parents=True)
    if tokens is not None:
        (tmp_path / tv.TOKENS_FILE).write_text(tokens)
    dc = tmp_path / tv.DEVCONTAINER_FILE
    if dc_text is None:
        shutil.copy(FRAMEWORK_DC, dc)
    else:
        dc.write_text(dc_text)
    return tmp_path


# ── strict parse ────────────────────────────────────────────────────────────

def test_parse_good_block_defaults():
    vs = tv.parse_variables(yaml.safe_load(GOOD))
    assert [v.env_var for v in vs] == ["WORKSHOP_DISPENSER_URL", "WORKSHOP_ROOM_PASSWORD"]
    assert vs[0].secret is False and vs[0].required is True
    assert vs[1].secret is True and vs[1].required is True     # default required
    assert vs[1].source == "assigned"


@pytest.mark.parametrize("data", [None, {}, {"tokens": []}, {"variables": None},
                                  {"variables": []}])
def test_absent_block_is_no_variables(data):
    assert tv.parse_variables(data) == []


@pytest.mark.parametrize("item,needle", [
    ({"env_var": "WORKSHOP_X", "requred": True}, "unknown key(s) requred"),
    ({"env_var": "workshop_x"}, "must match"),
    ({"env_var": "AB"}, "must match"),
    ({"env_var": "DT_API_TOKEN"}, "reserved"),
    ({"env_var": "ORBITAL_JOB_ID"}, "reserved"),
    ({"env_var": "PATH"}, "reserved"),
    ({"env_var": "WORKSHOP_X", "source": "minted"}, "not supported"),
    ({"env_var": "WORKSHOP_X", "secret": "yes"}, "secret must be true or false"),
    ({"env_var": "WORKSHOP_X", "required": 1}, "required must be true or false"),
    ({"env_var": "WORKSHOP_X", "documentationUrl": "http://x"}, "https://"),
    ({"env_var": "WORKSHOP_X", "description": "a\nb"}, "one line"),
    ("WORKSHOP_X", "must be a mapping"),
])
def test_typo_fails_loudly(item, needle):
    with pytest.raises(tv.TrainingVariablesInvalid) as exc:
        tv.parse_variables({"variables": [item]})
    assert any(needle in i for i in exc.value.issues), exc.value.issues


def test_duplicate_and_too_many():
    with pytest.raises(tv.TrainingVariablesInvalid, match="declared twice"):
        tv.parse_variables({"variables": [{"env_var": "WORKSHOP_X"}] * 2})
    many = [{"env_var": f"WORKSHOP_V{i:02d}"} for i in range(tv.MAX_VARIABLES + 1)]
    with pytest.raises(tv.TrainingVariablesInvalid, match="at most"):
        tv.parse_variables({"variables": many})


def test_block_not_a_list():
    with pytest.raises(tv.TrainingVariablesInvalid, match="must be a list"):
        tv.parse_variables({"variables": {"env_var": "WORKSHOP_X"}})


def test_yaml_error_is_an_error_not_no_variables(tmp_path):
    _repo(tmp_path, tokens="variables:\n  - env_var: [unclosed\n")
    with pytest.raises(tv.TrainingVariablesInvalid, match="YAML error"):
        tv.load_repo_variables(tmp_path)


def test_no_repo_file_is_no_variables(tmp_path):
    _repo(tmp_path, tokens=None)
    assert tv.load_repo_variables(tmp_path) == []
    assert check_training_variables(tmp_path) == ([], [])


# ── devcontainer.json: only the secrets section ─────────────────────────────

def test_framework_devcontainer_secrets_are_found():
    text = FRAMEWORK_DC.read_text()
    prompts = tv.read_prompt_section(text)
    assert "DT_ENVIRONMENT" in prompts and "DT_OPERATOR_TOKEN" in prompts


def test_drift_detected_then_write_fixes_only_the_section(tmp_path):
    _repo(tmp_path)
    vs, issues = tv.check_repo(tmp_path)
    assert len(issues) == 2 and all("missing from" in i for i in issues)

    dc = tmp_path / tv.DEVCONTAINER_FILE
    before = dc.read_text()
    after = tv.write_prompt_section(before, vs)
    s, e, _ = tv.find_prompt_section(before)
    s2, e2, _ = tv.find_prompt_section(after)
    # Everything outside the section is byte-identical — comments included.
    assert after[:s2] == before[:s] and after[e2:] == before[e:]
    prompts = tv.read_prompt_section(after)
    # Author's entries kept, declared ones added.
    assert "DT_ENVIRONMENT" in prompts and "DT_INGEST_TOKEN" in prompts
    assert prompts["WORKSHOP_ROOM_PASSWORD"] == {"description": "Room password. Rotate per event."}
    assert prompts["WORKSHOP_DISPENSER_URL"]["documentationUrl"] == "https://example.invalid/00-setup/"
    dc.write_text(after)
    assert tv.check_repo(tmp_path) == (vs, [])
    # Idempotent.
    assert tv.write_prompt_section(after, vs) == after


def test_changed_description_is_drift(tmp_path):
    _repo(tmp_path)
    dc = tmp_path / tv.DEVCONTAINER_FILE
    vs = tv.load_repo_variables(tmp_path)
    dc.write_text(tv.write_prompt_section(dc.read_text(), vs))
    (tmp_path / tv.TOKENS_FILE).write_text(GOOD.replace("Rotate per event.", "Rotate."))
    _, issues = tv.check_repo(tmp_path)
    assert issues == ["WORKSHOP_ROOM_PASSWORD: devcontainer.json secrets entry differs "
                      "from dt-tokens.yaml (description / documentationUrl)"]


def test_section_inserted_when_absent(tmp_path):
    text = '{\n  // author comment\n  "name": "x", // trailing\n  "image": "y"\n}\n'
    vs = tv.parse_variables(yaml.safe_load(GOOD))
    out = tv.write_prompt_section(text, vs)
    assert out.startswith('{\n  // author comment\n  "name": "x", // trailing\n  "image": "y",')
    assert set(tv.read_prompt_section(out)) == {"WORKSHOP_DISPENSER_URL", "WORKSHOP_ROOM_PASSWORD"}
    assert tv.write_prompt_section(out, vs) == out


def test_nested_secrets_key_is_not_the_section():
    text = '{"customizations": {"secrets": {"A": 1}}, "name": "x"}'
    assert tv.read_prompt_section(text) == {}


def test_secrets_word_inside_a_string_or_comment_is_ignored():
    text = '{"name": "secrets", /* "secrets": {"X":{}} */ "secrets": {"DT_A": {"description": "d"}}}'
    assert tv.read_prompt_section(text) == {"DT_A": {"description": "d"}}


# ── command ─────────────────────────────────────────────────────────────────

def test_command_exit_codes(tmp_path, capsys):
    _repo(tmp_path)
    with pytest.raises(SystemExit) as e:
        cmd.run(SimpleNamespace(path=str(tmp_path), write=False))
    assert e.value.code == 1
    assert "sync training-variables --write" in capsys.readouterr().out
    cmd.run(SimpleNamespace(path=str(tmp_path), write=True))     # fixes, exits 0
    out = capsys.readouterr().out
    assert "secrets section regenerated" in out and "in sync" in out
    cmd.run(SimpleNamespace(path=str(tmp_path), write=False))


def test_command_refuses_invalid_block_even_with_write(tmp_path, capsys):
    _repo(tmp_path, tokens="variables:\n  - env_var: WORKSHOP_X\n    secert: true\n")
    dc = tmp_path / tv.DEVCONTAINER_FILE
    before = dc.read_text()
    with pytest.raises(SystemExit) as e:
        cmd.run(SimpleNamespace(path=str(tmp_path), write=True))
    assert e.value.code == 1
    assert "unknown key(s) secert" in capsys.readouterr().out
    assert dc.read_text() == before


def test_command_no_block(tmp_path, capsys):
    _repo(tmp_path, tokens="tokens: []\n")
    cmd.run(SimpleNamespace(path=str(tmp_path), write=False))
    assert "none declared" in capsys.readouterr().out
