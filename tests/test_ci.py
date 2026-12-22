import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "ci" / "check_dcm_plan.py"


def run(plan, *extra, tmp_path):
    p = tmp_path / "plan.json"
    p.write_text(json.dumps(plan))
    return subprocess.run([sys.executable, str(SCRIPT), str(p), *extra], capture_output=True, text=True)


def op(kind, domain, fqn, changes=None):
    return {"type": kind, "object_id": {"domain": domain, "fqn": fqn}, "changes": changes or []}


def test_plan_guard_allows_creates_and_alters(tmp_path):
    plan = {"status": "SUCCESSFUL", "changeset": [op("CREATE", "TABLE", "DB.S.T"), op("ALTER", "TASK", "DB.S.K")]}
    r = run(plan, tmp_path=tmp_path)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "plan guard passed" in r.stdout


def test_plan_guard_blocks_table_drop(tmp_path):
    plan = {"status": "SUCCESSFUL", "changeset": [op("DROP", "TABLE", "DB.SILVER.STUDIES")]}
    r = run(plan, tmp_path=tmp_path)
    assert r.returncode != 0
    assert "DROP TABLE DB.SILVER.STUDIES" in r.stdout


def test_plan_guard_blocks_column_drop(tmp_path):
    changes = [{"kind": "changed", "attribute_name": "columns",
                "changes": [{"kind": "dropped", "name": "PHASE", "attribute_name": "column"}]}]
    plan = {"status": "SUCCESSFUL", "changeset": [op("ALTER", "TABLE", "DB.SILVER.STUDIES", changes)]}
    assert run(plan, tmp_path=tmp_path).returncode != 0


def test_plan_guard_allow_flag(tmp_path):
    plan = {"status": "SUCCESSFUL", "changeset": [op("DROP", "TABLE", "DB.SILVER.X")]}
    assert run(plan, "--allow-drop", tmp_path=tmp_path).returncode == 0


def test_plan_guard_allows_dropping_views(tmp_path):
    plan = {"status": "SUCCESSFUL", "changeset": [op("DROP", "VIEW", "DB.OPS.V")]}
    assert run(plan, tmp_path=tmp_path).returncode == 0


def test_plan_guard_fails_on_failed_plan(tmp_path):
    assert run({"status": "PLAN_FAILED", "error": "x"}, tmp_path=tmp_path).returncode != 0
