#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
api=../prescription-management-api
cases=../prescription-management-docs/05-development-readiness/data/fictional-cases.json
[[ -f "$cases" && -d "$api" ]]
if [[ -z "${PMS_TEST_PASSWORD:-}" ]]; then
  read -rs -p 'Disposable staff password (16+ characters): ' PMS_TEST_PASSWORD
  echo
fi
[[ ${#PMS_TEST_PASSWORD} -ge 16 ]] || { echo "Password too short"; exit 1; }
(
  cd "$api"
  dotnet tool restore
  dotnet restore --locked-mode
  dotnet build -c Release --no-restore -warnaserror
)
export PMS_TEST_PASSWORD
exec bash scripts/ci/validate-db-fixtures.sh "$api" "${1:-counter}" "$cases" --interactive
