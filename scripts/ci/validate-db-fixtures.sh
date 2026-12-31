#!/usr/bin/env bash
set -euo pipefail

# KAN-92: Validate prescription-management-db fixture docs, reconciliation SQL,
# and KAN-73/KAN-71 _audit column-level grants against the authoritative API schema
# on an ephemeral MySQL 8.4 container.

API_DIR="${1:?Usage: validate-db-fixtures.sh <path-to-api-repo>}"

echo "=== 1. Checking fixture documentation and README links ==="
REQUIRED_DOCS=(
  "KAN-53-Customer-Fixtures.md"
  "KAN-57-Stock-Fixtures.md"
  "KAN-61-Medication-Fixtures.md"
  "KAN-69-Supply-Fixtures.md"
  "KAN-73-Audit-Fixtures.md"
  "KAN-77-Warning-Fixtures.md"
  "KAN-81-Report-Fixtures.md"
)
for doc in "${REQUIRED_DOCS[@]}"; do
  if [[ ! -f "${doc}" ]]; then
    echo "ERROR: Missing required fixture doc: ${doc}" >&2
    exit 1
  fi
  if ! grep -Fq "(${doc})" README.md; then
    echo "ERROR: README.md does not link to ${doc}" >&2
    exit 1
  fi
done
echo "All 7 fixture docs exist and are linked from README.md."

PORT=13306
CONTAINER_NAME="pms-db-ci-mysql-$(openssl rand -hex 4)"
TMP_DIR="$(mktemp -d)"
ADMIN_CNF="${TMP_DIR}/admin.cnf"
AUDIT_CNF="${TMP_DIR}/audit.cnf"
CA_FILE="${TMP_DIR}/ca.pem"
ROOT_PASS="$(openssl rand -hex 24)"
MIG_PASS="$(openssl rand -hex 20)"
AUD_PASS="$(openssl rand -hex 20)"
RUN_ID="$(openssl rand -hex 8)"
DB="pmsdbci${RUN_ID}"
MIG_USER="${DB}m"
AUD_USER="${DB}r_audit"
SERVER_UUID=""

echo "::add-mask::${ROOT_PASS}"
echo "::add-mask::${MIG_PASS}"
echo "::add-mask::${AUD_PASS}"

admin_sql() {
  mysql --defaults-extra-file="${ADMIN_CNF}" --batch --skip-column-names -e "$1"
}

cleanup() {
  local exit_code=$?
  set +e
  if [[ -f "${ADMIN_CNF}" && -n "${SERVER_UUID}" ]]; then
    local live_uuid
    live_uuid="$(admin_sql "SELECT @@server_uuid;" 2>/dev/null || true)"
    if [[ "${live_uuid}" == "${SERVER_UUID}" ]]; then
      admin_sql "DROP USER IF EXISTS '${MIG_USER}'@'127.0.0.1';" 2>/dev/null || true
      admin_sql "DROP USER IF EXISTS '${AUD_USER}'@'127.0.0.1';" 2>/dev/null || true
      admin_sql "DROP DATABASE IF EXISTS \`${DB}\`;" 2>/dev/null || true
      local rem_dbs rem_users
      rem_dbs="$(admin_sql "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name = '${DB}';" 2>/dev/null || echo "err")"
      rem_users="$(admin_sql "SELECT COUNT(*) FROM mysql.user WHERE user LIKE '${DB}%';" 2>/dev/null || echo "err")"
      echo "Cleanup verification: remaining_dbs=${rem_dbs}, remaining_users=${rem_users}"
    fi
  fi
  docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
  rm -rf "${TMP_DIR}"
  exit "${exit_code}"
}
trap cleanup EXIT

echo "=== 2. Starting ephemeral MySQL 8.4 container ==="
docker run -d --rm \
  --name "${CONTAINER_NAME}" \
  --network host \
  -e MYSQL_ROOT_PASSWORD="${ROOT_PASS}" \
  mysql:8.4 \
  --port="${PORT}" \
  --bind-address=127.0.0.1 \
  --tls-version=TLSv1.3 \
  --log-bin-trust-function-creators=1 >/dev/null

for i in $(seq 1 60); do
  if docker exec "${CONTAINER_NAME}" test -f /var/lib/mysql/ca.pem 2>/dev/null; then
    docker cp "${CONTAINER_NAME}:/var/lib/mysql/ca.pem" "${CA_FILE}"
    chmod 644 "${CA_FILE}"
    break
  fi
  sleep 1
done

cat > "${ADMIN_CNF}" <<EOF
[client]
host=127.0.0.1
port=${PORT}
user=root
password=${ROOT_PASS}
ssl-mode=VERIFY_CA
ssl-ca=${CA_FILE}
EOF
chmod 600 "${ADMIN_CNF}"

for i in $(seq 1 60); do
  if SERVER_UUID="$(admin_sql "SELECT @@server_uuid;" 2>/dev/null)" && [[ -n "${SERVER_UUID}" ]]; then
    break
  fi
  sleep 1
done

echo "MySQL 8.4 ready (version: $(admin_sql "SELECT VERSION();"))."

echo "=== 3. Applying authoritative EF migrations via least-privilege migrator ==="
admin_sql "CREATE DATABASE \`${DB}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;"
admin_sql "CREATE USER '${MIG_USER}'@'127.0.0.1' IDENTIFIED BY '${MIG_PASS}' REQUIRE SSL;"
admin_sql "GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, REFERENCES, TRIGGER ON \`${DB}\`.* TO '${MIG_USER}'@'127.0.0.1';"

MIG_CONN="Server=127.0.0.1;Port=${PORT};Database=${DB};User ID=${MIG_USER};Password=${MIG_PASS};SslMode=VerifyCA;SslCa=${CA_FILE};tls-version=TLSv1.3;"
(
  cd "${API_DIR}"
  dotnet tool run dotnet-ef database update \
    -p src/PrescriptionManagement.Infrastructure \
    -s src/PrescriptionManagement.Api \
    --configuration Release \
    --no-build \
    --connection "${MIG_CONN}"
)

TABLE_COUNT="$(admin_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB}';")"
TRIGGER_COUNT="$(admin_sql "SELECT COUNT(*) FROM information_schema.triggers WHERE trigger_schema='${DB}' AND trigger_name='freeze_supplied_item';")"
echo "Schema verified: tables=${TABLE_COUNT}, freeze_supplied_item_trigger=${TRIGGER_COUNT}"
[[ "${TABLE_COUNT}" -eq 21 ]]
[[ "${TRIGGER_COUNT}" -eq 1 ]]

echo "=== 4. Validating reconciliation SQL blocks from KAN-69, KAN-73, KAN-77, KAN-81 ==="
python3 - "${DB}" "${ADMIN_CNF}" <<'PY'
import re, subprocess, sys

db, cnf = sys.argv[1], sys.argv[2]
files = [
    "KAN-69-Supply-Fixtures.md",
    "KAN-73-Audit-Fixtures.md",
    "KAN-77-Warning-Fixtures.md",
    "KAN-81-Report-Fixtures.md",
]
total = 0
for fname in files:
    text = open(fname, encoding="utf-8").read()
    blocks = re.findall(r"```sql\r?\n(.*?)```", text, flags=re.S)
    for block in blocks:
        # Skip template GRANT blocks containing placeholders
        if "<schema>" in block or "<runtime-user>" in block:
            continue
        # Split on semicolon at end of statement
        stmts = [s.strip() for s in block.split(";") if s.strip()]
        for stmt in stmts:
            # Skip pure comment fragments
            lines = [l for l in stmt.splitlines() if l.strip() and not l.strip().startswith("--")]
            if not lines:
                continue
            total += 1
            res = subprocess.run(
                ["mysql", f"--defaults-extra-file={cnf}", db, "--batch", "-e", stmt + ";"],
                capture_output=True, text=True
            )
            if res.returncode != 0:
                print(f"SQL failed in {fname}:\n{stmt}\nSTDERR: {res.stderr}", file=sys.stderr)
                sys.exit(1)
print(f"Validated {total} reconciliation SQL statements cleanly against MySQL 8.4.")
assert total == 10, f"Expected 10 reconciliation queries, got {total}"
PY

echo "=== 5. Validating KAN-73/KAN-71 _audit column-level SELECT grant ==="
admin_sql "CREATE USER '${AUD_USER}'@'127.0.0.1' IDENTIFIED BY '${AUD_PASS}' REQUIRE SSL;"
admin_sql "GRANT SELECT (event_id, at_utc, actor_staff_id, effective_role, scope_snapshot, action, outcome, reason, correlation_id) ON \`${DB}\`.audit_events TO '${AUD_USER}'@'127.0.0.1';"

cat > "${AUDIT_CNF}" <<EOF
[client]
host=127.0.0.1
port=${PORT}
user=${AUD_USER}
password=${AUD_PASS}
ssl-mode=VERIFY_CA
ssl-ca=${CA_FILE}
EOF
chmod 600 "${AUDIT_CNF}"

mysql --defaults-extra-file="${AUDIT_CNF}" "${DB}" --batch -e "SELECT event_id, at_utc, action FROM audit_events LIMIT 1;" >/dev/null

set +e
ERR_OUT="$(mysql --defaults-extra-file="${AUDIT_CNF}" "${DB}" --batch -e "SELECT target_ref FROM audit_events LIMIT 1;" 2>&1)"
ERR_CODE=$?
set -e

if [[ "${ERR_CODE}" -eq 0 ]] || ! grep -Fq "1143" <<<"${ERR_OUT}"; then
  echo "ERROR: Expected MySQL error 1143 when _audit user selects target_ref, got exit=${ERR_CODE}: ${ERR_OUT}" >&2
  exit 1
fi
echo "Verified _audit column grant: permitted columns readable, target_ref denied with error 1143."
