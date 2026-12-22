#!/usr/bin/env bash
# Ephemeral PR environment: zero-copy clone of PROD + the PR's dbt project, built on a sample.
#
#   CONN=<conn> scripts/ci/pr_env.sh create  <pr_number>
#   CONN=<conn> scripts/ci/pr_env.sh build   <pr_number> [dbt select] [sample_rows]
#   CONN=<conn> scripts/ci/pr_env.sh drop    <pr_number>
#
# In GitHub Actions CONN is unset and `snow ... -x` uses the OIDC temporary connection.
#
# What a PR env is (and isn't):
#  * RAW/SILVER/GOLD/OPS data is a zero-copy clone of CTG_PROD - real data, no storage cost
#    until written.
#  * Cloned tasks/alerts are suspended immediately: their bodies reference CTG_PROD.
#  * OPS.PUBLISH_CHANGESET in the clone is rendered against CTG_PROD and must NOT be called;
#    CI validates through dbt build + the audit gate view in the clone instead.
#  * The Cortex Search service and semantic view are not exercised here (they point at PROD);
#    the eval gate runs against PROD after deploy (deploy.yml).
set -euo pipefail

ACTION="${1:?create|build|drop}"
PR="${2:?pr number}"
[[ "$PR" =~ ^[0-9]+$ ]] || { echo "PR number must be numeric" >&2; exit 1; }
DB="CTG_PR_${PR}"
ROLE="${ROLE:-CTG_PIPELINE_ADMIN}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

conn_args() { if [[ -n "${CONN:-}" ]]; then echo "-c $CONN"; else echo "-x"; fi; }
snow_sql() { snow sql $(conn_args) --role "$ROLE" "$@"; }

case "$ACTION" in
  create)
    snow_sql -q "CREATE OR REPLACE DATABASE ${DB} CLONE CTG_PROD COMMENT = 'Ephemeral CI env for PR ${PR}; dropped on PR close or after 3 days'"
    # Suspend every cloned task/alert (bodies reference PROD objects).
    snow_sql --format json -q "SHOW TASKS IN DATABASE ${DB}" | python3 "${ROOT}/scripts/ci/suspend_stmts.py" TASK > /tmp/ctg_pr_suspend.sql
    snow_sql --format json -q "SHOW ALERTS IN DATABASE ${DB}" | python3 "${ROOT}/scripts/ci/suspend_stmts.py" ALERT >> /tmp/ctg_pr_suspend.sql
    if [[ -s /tmp/ctg_pr_suspend.sql ]]; then snow_sql -f /tmp/ctg_pr_suspend.sql >/dev/null; fi
    snow dbt deploy CTG_DBT --source "${ROOT}/dbt" --database "${DB}" --schema OPS $(conn_args) --role "$ROLE"
    echo "created ${DB}"
    ;;
  build)
    SELECT="${3:-}"
    SAMPLE="${4:-2000}"
    [[ "$SAMPLE" =~ ^[0-9]+$ ]] || { echo "sample_rows must be numeric" >&2; exit 1; }
    [[ "$SELECT" =~ ^[A-Za-z0-9_+:\ .,-]*$ ]] || { echo "bad dbt selector" >&2; exit 1; }
    SEL_ARG=""; [[ -n "$SELECT" ]] && SEL_ARG="--select changeset ${SELECT}"
    snow_sql -q "USE WAREHOUSE CTG_TRANSFORM_WH; EXECUTE DBT PROJECT ${DB}.OPS.CTG_DBT
      ENV_VARS = ('DBT_DATABASE' = '${DB}')
      ARGS = 'build ${SEL_ARG} --vars \"{mode: initial, sample_rows: ${SAMPLE}, run_id: pr-${PR}}\"'" \
      | tee /tmp/ctg_pr_build.log | grep -E "PASS=|ERROR|FAIL" || true
    grep -q "ERROR=0" /tmp/ctg_pr_build.log || { echo "dbt build failed" >&2; exit 1; }
    # Publish-level invariants (the WAP gate) against the PR's freshly built stage.
    # The shrink guard compares a *sample* with full prod, so it is expected to fire here;
    # every other blocking check must pass.
    FAILED=$(snow_sql --format json -q "SELECT check_name, failures FROM ${DB}.SILVER_STAGE.AUDIT_GATE
              WHERE is_blocking_failure AND check_name <> 'initial rebuild shrink guard'" \
             | python3 "${ROOT}/scripts/ci/format_gate.py")
    if [[ -n "$FAILED" ]]; then echo "audit gate failed: $FAILED" >&2; exit 1; fi
    echo "audit gate passed"
    ;;
  drop)
    snow_sql -q "DROP DATABASE IF EXISTS ${DB}"
    ;;
  *)
    echo "unknown action $ACTION" >&2; exit 1 ;;
esac
