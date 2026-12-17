"""shared.tenant_manifest — schema cases, and the permission delta against today's policy."""

import copy

import pytest

from sync.core import tenant_manifest as tm

OK = """
version: 1
items:
  - id: assist
    type: settings
    schemaId: service:davis.copilot.datamining-blocklist
    value: {enableCopilot: true, piiBlockingEnabled: true}
  - id: aws-ext
    type: extension
    name: com.dynatrace.extension.da-aws
  - id: aws-conn
    type: cloud_connection
    provider: aws
    step: learner
  - id: rum
    type: requires
    permission: rum:frontends:write
"""


def doc():
    return copy.deepcopy(tm.parse(OK))


def issues_of(d):
    return tm.check(d)[1]


def test_sample_is_valid_and_defaults_mode():
    items, issues = tm.check(doc())
    assert issues == []
    assert [i["mode"] for i in items] == ["apply", "apply", "apply", "check"]


def test_absent_means_touch_nothing():
    r = tm.resolve(None)
    assert r["status"] == "absent" and r["items"] == [] and r["permissions"] == []


def test_not_yaml_and_not_mapping_are_invalid():
    assert tm.resolve("a: [")["status"] == "invalid"
    assert tm.resolve("- 1")["status"] == "invalid"
    assert tm.resolve("")["status"] == "invalid"


@pytest.mark.parametrize("mutate,needle", [
    (lambda d: d.pop("version"), "version must be 1"),
    (lambda d: d.update(itmes=[]), "unknown key 'itmes'"),
    (lambda d: d.update(items=[]), "non-empty list"),
    (lambda d: d["items"][0].update(typo=1), "unknown key 'typo'"),
    (lambda d: d["items"][0].update(type="settngs"), "type must be one of"),
    (lambda d: d["items"][0].pop("value"), "value is required"),
    (lambda d: d["items"][0].update(value={}), "non-empty mapping"),
    (lambda d: d["items"][0].update(schemaId="nope"), "schemaId must look like"),
    (lambda d: d["items"][1].update(version="1.2"), "latest' or an exact"),
    (lambda d: d["items"][2].update(provider="oci"), "provider must be one of"),
    (lambda d: d["items"][2].update(step="auto"), "step must be one of"),
    (lambda d: d["items"][0].update(mode="write"), "mode must be apply or check"),
    (lambda d: d["items"][3].update(mode="apply"), "requires is check-only"),
    (lambda d: d["items"][1].update(id="assist"), "used twice"),
    (lambda d: d["items"][1].update(id="Bad Id"), "id must be lowercase"),
    (lambda d: d["items"][3].update(permission="rum"), "service:resource:action"),
])
def test_invalid_cases_name_the_problem(mutate, needle):
    d = doc()
    mutate(d)
    assert any(needle in i for i in issues_of(d)), issues_of(d)


def test_bucket_retention_bounds():
    d = {"version": 1, "items": [{"id": "b", "type": "bucket", "name": "lab_logs", "retentionDays": 0}]}
    assert any("retentionDays" in i for i in issues_of(d))
    d["items"][0]["retentionDays"] = True  # bool is not an int here
    assert any("retentionDays" in i for i in issues_of(d))
    d["items"][0]["retentionDays"] = 35
    assert issues_of(d) == []


def test_check_mode_items_need_no_permission():
    d = doc()
    for it in d["items"]:
        it["mode"] = "check" if it["type"] != "requires" else "check"
    items, _ = tm.check(d)
    assert tm.required_permissions(items) == []


def test_launchpad_welcome_optional_and_accessor():
    only = "version: 1\nlaunchpad:\n  welcome: Welcome to Perform 2027\n"
    r = tm.resolve(only)
    assert r["status"] == "valid" and r["items"] == [] and tm.launchpad_welcome(r) == "Welcome to Perform 2027"
    both = tm.resolve(OK + "launchpad:\n  welcome: Hi\n")
    assert both["status"] == "valid" and len(both["items"]) == 4 and tm.launchpad_welcome(both) == "Hi"
    assert tm.launchpad_welcome(tm.resolve(OK)) == "" and tm.launchpad_welcome(tm.resolve(None)) == ""
    assert tm.launchpad_welcome(None) == ""


@pytest.mark.parametrize("lp", [
    "launchpad: {welcome: ''}", "launchpad: {welcome: 5}", "launchpad: {title: x}", "launchpad: {}",
    "launchpad: x", "launchpad: {welcome: '" + "a" * 121 + "'}", 'launchpad: {welcome: "a\\nb"}'])
def test_invalid_launchpad_is_invalid_and_never_defaults(lp):
    r = tm.resolve(f"version: 1\n{lp}\n")
    assert r["status"] == "invalid" and tm.launchpad_welcome(r) == ""


def test_neither_items_nor_launchpad_is_still_invalid():
    assert tm.resolve("version: 1\n")["status"] == "invalid"
    assert tm.resolve("version: 1\nitems: []\n")["status"] == "invalid"


def test_check_repo_absent_valid_invalid(tmp_path):
    assert tm.check_repo(str(tmp_path))["status"] == "absent"
    (tmp_path / ".devcontainer").mkdir()
    f = tmp_path / ".devcontainer" / "tenant.yaml"
    f.write_text(OK)
    assert tm.check_repo(str(tmp_path))["status"] == "valid"
    f.write_text("version: 1\nitems: [{id: a, type: nope}]")
    assert tm.check_repo(str(tmp_path))["status"] == "invalid"


def test_cli_exit_codes(tmp_path):
    from types import SimpleNamespace
    from sync.commands import check_tenant as cmd
    assert cmd.run(SimpleNamespace(path=str(tmp_path))) is None          # absent: valid
    (tmp_path / ".devcontainer").mkdir()
    (tmp_path / ".devcontainer" / "tenant.yaml").write_text("version: 2\nitems: []")
    with pytest.raises(SystemExit) as e:
        cmd.run(SimpleNamespace(path=str(tmp_path)))
    assert e.value.code == 1
