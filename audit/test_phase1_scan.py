"""phase1-scan.py, run as ops-gen2scan.service runs it: a subprocess with --all --output."""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent / "phase1-scan.py"
TRACKED_RESULTS = SCRIPT.parent / "phase1-results.json"


@pytest.fixture
def scan(tmp_path):
    data = tmp_path / "data"
    docs = data / "in-snapshot" / "docs"
    docs.mkdir(parents=True)
    (docs / "index.md").write_text("Open the Data Explorer\nThen write DQL\n")
    (data / "in-snapshot" / "doc_count.txt").write_text("1\n")
    repos = tmp_path / "repos.yaml"
    # The missing repo comes first: the scan must get past it.
    repos.write_text("repos:\n  - name: not-in-snapshot\n  - name: in-snapshot\n")

    def run(*args):
        env = {**os.environ, "AUDIT_DATA_DIR": str(data), "REPOS_YAML": str(repos)}
        return subprocess.run([sys.executable, str(SCRIPT), *args], env=env,
                              cwd=tmp_path, capture_output=True, text=True)
    return run, data, tmp_path


def test_repo_missing_from_snapshot_does_not_stop_the_scan(scan):
    run, data, tmp = scan
    out = tmp / "out.json"
    r = run("--all", "--output", str(out))
    assert r.returncode == 0, r.stderr
    assert json.loads((data / "not-in-snapshot" / "phase1.json").read_text())["risk"] == "N/A"
    repos = json.loads(out.read_text())["repos"]
    assert repos["not-in-snapshot"]["risk"] == "N/A"
    assert repos["in-snapshot"]["risk"] == "YELLOW"
    assert repos["in-snapshot"]["gen2_count"] == 1


def test_output_leaves_the_committed_results_alone(scan):
    run, _, tmp = scan
    before = TRACKED_RESULTS.read_bytes()
    assert run("--output", str(tmp / "out.json")).returncode == 0
    assert TRACKED_RESULTS.read_bytes() == before


def test_unknown_argument_is_refused(scan):
    run, _, _ = scan
    assert run("--no-such-flag").returncode == 2
