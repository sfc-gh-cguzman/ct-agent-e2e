#!/usr/bin/env bash
# Deploy the CTG_INGEST Code Bundle: upload sources to a versioned stage prefix, then
# CREATE CODE BUNDLE (first time) or ALTER CODE BUNDLE ... ADD VERSION.
#
#   CONN=my-conn ./scripts/deploy_bundle.sh [version]   # local, named connection
#   ./scripts/deploy_bundle.sh [version]                      # CI: snow -x (OIDC env vars)
#
# code_bundle.yml in git carries the PROD EAI and CTG_DB; DB / EAI overrides are rendered into
# the uploaded copy only.
# version defaults to the short git SHA, or a UTC timestamp outside git.
set -euo pipefail

if [[ -n "${CONN:-}" ]]; then CONN_ARGS=(-c "$CONN"); else CONN_ARGS=(-x); fi
ROLE="${ROLE:-CTG_PIPELINE_ADMIN}"
DB="${DB:-CTG_PROD}"
EAI="${EAI:-CTG_CTGOV_EAI}"
[[ "$DB" =~ ^[A-Za-z0-9_]+$ && "$EAI" =~ ^[A-Za-z0-9_]+$ ]] || { echo "bad DB/EAI" >&2; exit 1; }
BUNDLE="${DB}.OPS.CTG_INGEST"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${ROOT}/bundles/ctg_ingest"
VERSION="${1:-$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || date -u +%Y%m%dT%H%M%S)}"
[[ "$VERSION" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "bad version: $VERSION" >&2; exit 1; }
DEST="@${DB}.OPS.CODE/ctg_ingest/${VERSION}"

snow_sql() { snow sql "${CONN_ARGS[@]}" --role "$ROLE" "$@"; }

RENDERED="$(mktemp -d)"
trap 'rm -rf "$RENDERED"' EXIT
sed -e "s/^\(    - \)CTG_CTGOV_EAI$/\1${EAI}/" -e "s/^\(    - CTG_DB: \)CTG_PROD$/\1${DB}/" \
  "${SRC}/code_bundle.yml" > "${RENDERED}/code_bundle.yml"
grep -q "^    - ${EAI}$" "${RENDERED}/code_bundle.yml" && grep -q "CTG_DB: ${DB}$" "${RENDERED}/code_bundle.yml" \
  || { echo "failed to render code_bundle.yml" >&2; exit 1; }

echo "Uploading ${SRC} -> ${DEST}"
# Explicit file list: no tests, caches, or venvs end up in the bundle.
while IFS= read -r f; do
  rel="${f#"$SRC"/}"
  dir="$(dirname "$rel")"; [[ "$dir" == "." ]] && dir="" || dir="/${dir}"
  [[ "$rel" == "code_bundle.yml" ]] && f="${RENDERED}/code_bundle.yml"
  snow stage copy "$f" "${DEST}${dir}/" "${CONN_ARGS[@]}" --role "$ROLE" --overwrite >/dev/null
done < <(find "$SRC" -type f \( -name '*.py' -o -name 'code_bundle.yml' -o -name 'requirements.txt' \) \
         -not -path '*/__pycache__/*' | sort)

snow_sql -q "LIST ${DEST}"

EXISTS=$(snow_sql --format json -q "SHOW CODE BUNDLES LIKE 'CTG_INGEST' IN SCHEMA ${DB}.OPS" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')
if [[ "$EXISTS" == "0" ]]; then
  snow_sql -q "CREATE CODE BUNDLE ${BUNDLE} FROM '${DEST}' COMMENT = 'CT.gov v2 ingest (version ${VERSION})'"
else
  snow_sql -q "ALTER CODE BUNDLE ${BUNDLE} ADD VERSION FROM '${DEST}'"
fi
snow_sql -q "DESCRIBE CODE BUNDLE ${BUNDLE}"
