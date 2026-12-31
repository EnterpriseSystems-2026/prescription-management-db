import { readFileSync } from 'node:fs';
import { pbkdf2Sync, randomBytes } from 'node:crypto';

const [profile, file] = process.argv.slice(2);
const password = process.env.PMS_TEST_PASSWORD;
if (!password || password.length < 16 || !['counter', 'reporting'].includes(profile))
  throw Error('Expected counter or reporting and PMS_TEST_PASSWORD (16+ characters)');
const data = JSON.parse(readFileSync(file, 'utf8'));
const report = profile === 'reporting';
const sql = ['START TRANSACTION;'];

// Encode text as hex to avoid dependence on MySQL escaping modes.
function literal(value) {
  if (value === null) return 'NULL';
  if (typeof value === 'boolean') return Number(value);
  if (Number.isSafeInteger(value)) return value;
  if (typeof value !== 'string') throw Error('Invalid fixture value');
  return "CONVERT(X'" + Buffer.from(value).toString('hex') + "' USING utf8mb4)";
}

// Skip existing keys without an UPDATE (supplied lines are immutable).
function add(table, columns, ...values) {
  const key = columns.split(',')[0];
  sql.push(`INSERT INTO ${table} (${columns}) SELECT ${values.map(literal).join(',')}
    WHERE NOT EXISTS (SELECT 1 FROM ${table} WHERE ${key} = ${literal(values[0])});`);
}

function hash() {
  // Identity v3 marker, HMAC-SHA512, 100000 iterations, 16-byte salt.
  const header = Buffer.alloc(13);
  header[0] = 1;
  header.writeUInt32BE(2, 1);
  header.writeUInt32BE(100000, 5);
  header.writeUInt32BE(16, 9);
  const salt = randomBytes(16);
  return Buffer.concat([header, salt, pbkdf2Sync(password, salt, 100000, 32, 'sha512')]).toString('base64');
}

for (const s of data.stores)
  add('stores', 'store_id,store_name,time_zone', s.storeId, s.storeName, s.timeZone);
for (const s of data.staff) {
  const id = s.staffId;
  const ref = 'fixture:' + id;
  add('staff', 'staff_id,identity_ref,display_name', id, ref, s.displayName);
  add('staff_accounts', 'identity_ref,normalized_user_name,password_hash,security_stamp,enabled',
    ref, id, hash(), randomBytes(16).toString('hex'), s.enabled && (!report || ['S003','S006','S009'].includes(id)));
  if (!report && id === 'S005') {
    s.grants.push({ grantId: 'W2I', role: 'inventory', storeId: 'A' },
                  { grantId: 'W2C', role: 'counter', storeId: 'A' });
  }
  for (const g of s.grants) {
    if (g.role === 'administrator')
      add('organisation_grants', 'grant_id,staff_id,active_from', g.grantId, id, '2025-01-01');
    else
      add('staff_assignments', 'assignment_id,staff_id,store_id,role,active_from',
        g.grantId, id, g.storeId, g.role, '2025-01-01');
  }
}
for (const m of data.medicines)
  add('medicines', 'medicine_id,display_name,dob_check', m.medicineId, m.displayName, m.dobCheck);
for (const c of data.customers) {
  const reviewed = !report && ['C001','C004'].includes(c.customerId) ? '2026-12-05' : null;
  add('customers', 'customer_id,full_name,address,birth_date,registration,allergy_reviewed_at,condition_reviewed_at,history_reviewed_at,identity_version',
    c.customerId, c.name, c.address, c.birthDate, c.active ? 'active' : 'inactive', reviewed, reviewed, reviewed, 1);
}

const batchColumns = 'batch_id,store_id,medicine_id,lot_code,expires_on,on_hand';
if (!report) {
  const c = data.clinical.C001;
  add('allergies', 'allergy_id,customer_id,substance', 'AL1', 'C001', c.allergies.entries[0]);
  add('customer_conditions', 'condition_id,customer_id,description', 'CC1', 'C001', c.conditions.entries[0]);
  for (const h of c.history.entries)
    add('prior_medications', 'prior_id,customer_id,medicine_name,source_ref,taken_on',
      h.reference, 'C001', h.medicineName, h.reference, h.takenOn);
  for (const b of data.batches)
    add('stock_batches', batchColumns, b.batchId, b.storeId, b.medicineId, b.lotCode,
      b.expiresOn, b.batchId === 'A3' ? 9 : b.onHand);
  add('stock_batches', batchColumns, 'EDGE', 'A', 'M103', 'LOT-EDGE', '2027-01-15', 1);
} else {
  for (const r of data.reportOnly) {
    const id = r.reference;
    const staff = data.staff.find(s => s.grants.some(g => g.role === 'counter' && g.storeId === r.storeId));
    const owner = staff.grants.find(g => g.role === 'counter' && g.storeId === r.storeId).grantId;
    const med = data.medicines.find(m => m.medicineId === r.medicineId);
    const at = seconds => new Date(Date.parse(r.eventAt) - seconds * 1000).toISOString().slice(0,19).replace('T',' ');
    const done = r.state === 'completed';
    add('prescription_requests', 'request_id,customer_id,opened_by,state,revision,opened_at,updated_at',
      id, r.customerId, owner, r.state, 2, at(60), at(0));
    add('request_items', 'item_id,request_id,medicine_id,units,usable_after,medicine_name_snapshot',
      id, id, r.medicineId, r.units, done ? 0 : null, done ? med.displayName : null);
    const check = (type, outcome, seconds) =>
      add('verifications', 'event_id,request_id,checked_by,revision,check_type,outcome,checked_at',
        id + type, id, owner, 2, type, outcome, at(seconds));
    check('customerMatch', 'pass', 30);
    if (med.dobCheck) check('productDob', done ? 'pass' : 'fail', 10);
    if (!done) continue;
    add('stock_batches', batchColumns, id, r.storeId, r.medicineId, id, '2027-02-28', 0);
    add('completions', 'request_id,receipt_ref,confirmed_by,completed_at', id, id, owner, at(0));
    add('stock_movements', 'item_id,batch_id,units', id, id, r.units);
    add('audit_events', 'event_id,at_utc,actor_staff_id,effective_role,scope_snapshot,action,outcome,reason,target_ref,correlation_id',
      'supply' + id, at(0), staff.staffId, 'counter', JSON.stringify({store:r.storeId}), 'supply', 'success', 'completed', id, id);
  }
}
console.log(sql.join('\n') + '\nCOMMIT;');
