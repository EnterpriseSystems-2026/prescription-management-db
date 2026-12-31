#!/usr/bin/env bash
set -euo pipefail

# KAN-92: Validate prescription-management-db fixture docs, reconciliation SQL,
# and KAN-73/KAN-71 _audit column-level grants against the authoritative API schema
# on an ephemeral MySQL 8.4 container.

API_DIR="${1:?Usage: validate-db-fixtures.sh <path-to-api-repo>}"

umask 077
PROFILE="${2:?Specify counter or reporting}"
CASES="${3:?Supply fictional-cases.json}"
[[ "$PROFILE" == counter || "$PROFILE" == reporting ]]
: "${PMS_TEST_PASSWORD:?Set a synthetic login password}"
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
RUN_PASS="$(openssl rand -hex 20)"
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
RUN_USER="${DB}r"
AUD_USER="${DB}r_audit"
SERVER_UUID=""


admin_sql() {
  mysql --defaults-file="${ADMIN_CNF}" --batch --skip-column-names -e "$1"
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
      admin_sql "DROP USER IF EXISTS '${RUN_USER}'@'127.0.0.1';" 2>/dev/null || true
      admin_sql "DROP DATABASE IF EXISTS \`${DB}\`;" 2>/dev/null || true
      local rem_dbs rem_users
      rem_dbs="$(admin_sql "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name = '${DB}';" 2>/dev/null || echo "err")"
      rem_users="$(admin_sql "SELECT COUNT(*) FROM mysql.user WHERE user LIKE '${DB}%';" 2>/dev/null || echo "err")"
      echo "Cleanup verification: remaining_dbs=${rem_dbs}, remaining_users=${rem_users}"
      [[ "$rem_dbs" == 0 && "$rem_users" == 0 ]] || exit_code=1
    else
      exit_code=1
    fi
  fi
  if [[ -n "${CONTAINER_ID:-}" ]]; then
    docker rm -fv "$CONTAINER_ID" >/dev/null || exit_code=1
  fi
  rm -rf "${TMP_DIR}"
  exit "${exit_code}"
}
trap cleanup EXIT

echo "=== 2. Starting ephemeral MySQL 8.4 container ==="
CONTAINER_ID=$(docker run -d --rm \
  --name "${CONTAINER_NAME}" \
  --network host \
  -e MYSQL_ROOT_PASSWORD="${ROOT_PASS}" \
  mysql:8.4 \
  --port="${PORT}" \
  --bind-address=127.0.0.1 \
  --tls-version=TLSv1.3 \
  --mysqlx=OFF --log-bin-trust-function-creators=1)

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

[[ -n "$SERVER_UUID" && "$(admin_sql 'SELECT VERSION()')" == 8.4.* ]]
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
    --connection "${MIG_CONN}" >/dev/null
)

TABLE_COUNT="$(admin_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB}';")"
TRIGGER_COUNT="$(admin_sql "SELECT COUNT(*) FROM information_schema.triggers WHERE trigger_schema='${DB}' AND trigger_name='freeze_supplied_item';")"
echo "Schema verified: tables=${TABLE_COUNT}, freeze_supplied_item_trigger=${TRIGGER_COUNT}"
[[ "${TABLE_COUNT}" -eq 21 ]]
[[ "${TRIGGER_COUNT}" -eq 1 ]]

[[ $(admin_sql "SELECT COUNT(*) FROM $DB.__EFMigrationsHistory") == 8 ]]
sed "s/^user=.*/user=$MIG_USER/;s/^password=.*/password=$MIG_PASS/" "$ADMIN_CNF" > "$TMP_DIR/migrate.cnf"
for pass in 1 2; do
  node scripts/seed.mjs "$PROFILE" "$CASES" | mysql --defaults-file="$TMP_DIR/migrate.cnf" "$DB"
  # Compare every application table, including random salts and security stamps.
  fingerprint=$(admin_sql "CHECKSUM TABLE $(admin_sql "SELECT GROUP_CONCAT(CONCAT('$DB.',table_name) ORDER BY table_name) FROM information_schema.tables WHERE table_schema='$DB'")")
  [[ "$fingerprint" != *NULL* ]]
  if [[ $pass == 1 ]]; then baseline="$fingerprint"; else [[ "$fingerprint" == "$baseline" ]]; fi
done
check_value() {
  local actual
  actual=$(mysql --defaults-file="$ADMIN_CNF" -BN "$DB" -e "$1")
  [[ "$actual" == "$2" ]] || { echo "Expected $2, got $actual for $1"; exit 1; }
}
for pair in stores:2 staff:11 staff_accounts:11 organisation_grants:1 customers:4 medicines:5; do
  check_value "SELECT COUNT(*) FROM ${pair%:*}" "${pair#*:}"
done
if [[ $PROFILE == counter ]]; then
  for pair in staff_assignments:13 allergies:1 customer_conditions:1 prior_medications:2 stock_batches:9 completions:0; do
    check_value "SELECT COUNT(*) FROM ${pair%:*}" "${pair#*:}"
  done
  check_value "SELECT GROUP_CONCAT(q ORDER BY store_id,medicine_id) FROM
    (SELECT store_id,medicine_id,SUM(on_hand) q FROM stock_batches WHERE expires_on >= '2027-01-15'
     AND medicine_id IN ('M101','M102','M103') GROUP BY store_id,medicine_id) b" '10,9,1,24,14'
else
  for pair in staff_assignments:11 prescription_requests:4 request_items:4 verifications:6 completions:3 stock_batches:3 stock_movements:3 audit_events:3; do
    check_value "SELECT COUNT(*) FROM ${pair%:*}" "${pair#*:}"
  done
  check_value "SELECT SUM(m.units) FROM stock_movements m JOIN request_items i USING(item_id)
    JOIN completions c USING(request_id) WHERE i.units=m.units AND i.usable_after=0" 6
fi
echo "$PROFILE counts and second-pass checksums verified"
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
                ["mysql", f"--defaults-file={cnf}", db, "--batch", "-e", stmt + ";"],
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
admin_sql "CREATE USER '${RUN_USER}'@'127.0.0.1' IDENTIFIED BY '${RUN_PASS}' REQUIRE SSL;"
mysql --defaults-file="$ADMIN_CNF" <<SQL
GRANT SELECT ON ${DB}.staff TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.stores TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.staff_assignments TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.organisation_grants TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.staff_accounts TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE, DELETE ON ${DB}.staff_sessions TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT, DELETE ON ${DB}.session_assignments TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE ON ${DB}.session_encounters TO '${RUN_USER}'@'127.0.0.1';
GRANT INSERT ON ${DB}.audit_events TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.medicines TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, UPDATE (on_hand) ON ${DB}.stock_batches TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT ON ${DB}.stock_movements TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.customers TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.allergies TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.customer_conditions TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE (state, revision, updated_at, operation_generation, operation_id, operation_status) ON ${DB}.prescription_requests TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT ON ${DB}.verifications TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT ON ${DB}.prior_medications TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT (item_id, request_id, medicine_id, units), UPDATE (medicine_id, units, usable_after, medicine_name_snapshot) ON ${DB}.request_items TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT, INSERT ON ${DB}.completions TO '${RUN_USER}'@'127.0.0.1';
GRANT SELECT (event_id, at_utc, actor_staff_id, effective_role, scope_snapshot, action, outcome, reason, correlation_id) ON ${DB}.audit_events TO '${AUD_USER}'@'127.0.0.1';
SQL
sed "s/^user=.*/user=$RUN_USER/;s/^password=.*/password=$RUN_PASS/" "$ADMIN_CNF" > "$TMP_DIR/runtime.cnf"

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

mysql --defaults-file="${AUDIT_CNF}" "${DB}" --batch -e "SELECT event_id, at_utc, action FROM audit_events LIMIT 1;" >/dev/null

set +e
ERR_OUT="$(mysql --defaults-file="${AUDIT_CNF}" "${DB}" --batch -e "SELECT target_ref FROM audit_events LIMIT 1;" 2>&1)"
ERR_CODE=$?
set -e

if [[ "${ERR_CODE}" -eq 0 ]] || ! grep -Fq "1143" <<<"${ERR_OUT}"; then
  echo "ERROR: Expected MySQL error 1143 when _audit user selects target_ref, got exit=${ERR_CODE}: ${ERR_OUT}" >&2
  exit 1
fi
echo "Verified _audit column grant: permitted columns readable, target_ref denied with error 1143."

deny() {
  local err
  if err=$(mysql --defaults-file="$1" "$DB" -e "$2" 2>&1); then exit 1; fi
  grep -Eq 'ERROR 114[23] ' <<< "$err"
}
for statement in 'SELECT event_id FROM' 'UPDATE audit_events SET outcome=outcome WHERE FALSE' 'DELETE FROM'; do
  if [[ $statement != UPDATE* ]]; then statement+=" audit_events"; fi
  deny "$TMP_DIR/runtime.cnf" "$statement"
done
deny "$AUDIT_CNF" 'SELECT * FROM customers'
deny "$AUDIT_CNF" 'DELETE FROM audit_events WHERE FALSE'
mysql --defaults-file="$TMP_DIR/runtime.cnf" "$DB" -e "
  START TRANSACTION;
  INSERT INTO audit_events(event_id,at_utc,action,outcome,reason,correlation_id)
  VALUES ('probe',UTC_TIMESTAMP(),'supply','success','completed','probe');
  ROLLBACK;"
echo "Runtime audit INSERT and reader isolation verified."
if [[ "${4:-}" == --interactive ]]; then
  echo "Ready. Use mysql --defaults-file=$TMP_DIR/runtime.cnf $DB or $AUDIT_CNF for audit review."
  echo "CA: $CA_FILE. Press Enter to destroy this disposable instance."
  read -r
fi
