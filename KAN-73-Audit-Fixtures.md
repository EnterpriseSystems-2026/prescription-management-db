# KAN-73 · Disposable audit ordering and access fixtures

[API verification](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/docs/testing/KAN-73-verification.md) · [KAN-71 protected review](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/docs/testing/KAN-71-verification.md) · [Persistence tests](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/tests/PrescriptionManagement.Api.Tests/AuditPersistenceTests.cs)

Run only against fresh, owned MySQL 8.4 schemas. Never run disposable audit fixtures against `pms_dev` or shared databases. EF Core migrations remain authoritative in `prescription-management-api`. KAN-73 reuses `audit_events` from migration 1 (`20261228081102_SessionPersistence`) with no new migration: microsecond UTC `at_utc`, binary-collated `event_id` and `action`, and composite indexes on `(at_utc, event_id)` and `(action, at_utc, event_id)`.

## Setup and least-privilege permissions

1. Follow the API README ordered checks through step 17 (`ConfirmationHttpRoundTrip`) on two fresh disposable schemas over TLS VerifyCA.
2. Keep the runtime account `INSERT`-only on `audit_events`. Verify that `SELECT`, `UPDATE` and `DELETE` against `audit_events` fail with MySQL error `1142` as runtime.
3. Run `dotnet test -c Release --no-build --filter FullyQualifiedName~AuditOrderingRoundTrip` once per fresh target. The runtime login inserts the synthetic events; only the disposable migration/observer login reads pages for reconciliation.
4. For step 19 (`AuditReviewHttpRoundTrip`, KAN-71), keep runtime unchanged and provision a separate TLS user `<runtime-user>_audit` with an independent password and only the column-level `SELECT` grant below (omitting `target_ref`, `staff_accounts`, and all write rights):

```sql
GRANT SELECT (event_id, at_utc, actor_staff_id, effective_role, scope_snapshot,
              action, outcome, reason, correlation_id)
ON `<schema>`.audit_events TO '<runtime-user>_audit'@'<api-host>';
```

## Synthetic fixtures and expected pages

The runtime account inserts eight synthetic events on 1 January 2030 UTC (`E739` at `00:00:00.000000`, tied events `E732`–`E735` at `00:00:00.000001`, `E731` at `00:00:00.000002`, and `E730` at the exclusive upper bound `2030-01-02 00:00:00.000000`). Only `E734` uses action `signIn`; the others use `auditReview`. After page 1 is read, runtime appends `E736` at `00:00:01.000000` (`auditReview`).

| Action filter | Page 1 | Page 2 (cursor) | Page 3 (cursor) | Page 4 | Fresh page 1 after append |
| --- | --- | --- | --- | --- | --- |
| All | `E731`, `E735` | `E734`, `E733` | `E732`, `E739` | Empty | `E736`, `E731` |
| `auditReview` | `E731`, `E735` | `E733`, `E732` | `E739` | Empty | `E736`, `E731` |

Appended newer rows sort ahead of the cursor and do not duplicate or skip rows on subsequent pages. Cursor continuation does not freeze backdated inserts.

## Reconciliation SQL

Run as the disposable observer/reader identity for the half-open window `[2030-01-01 00:00:00.000000, 2030-01-02 00:00:00.000000)`:

```sql
-- 1. First page (all actions, page size 2)
SELECT event_id, at_utc, action
FROM audit_events
WHERE at_utc >= '2030-01-01 00:00:00.000000'
  AND at_utc <  '2030-01-02 00:00:00.000000'
ORDER BY at_utc DESC, event_id DESC
LIMIT 2;

-- 2. Cursor continuation after previous page's last row (at_utc, event_id)
-- Example continuing after ('2030-01-01 00:00:00.000001', 'E735') for action = 'auditReview'
SELECT event_id, at_utc, action
FROM audit_events
WHERE action = 'auditReview'
  AND at_utc >= '2030-01-01 00:00:00.000000'
  AND at_utc <  '2030-01-02 00:00:00.000000'
  AND (at_utc < '2030-01-01 00:00:00.000001'
       OR (at_utc = '2030-01-01 00:00:00.000001' AND event_id < 'E735'))
ORDER BY at_utc DESC, event_id DESC
LIMIT 2;

-- 3. Confirm E730 at the exclusive upper bound is excluded and E735 remains unaltered
SELECT event_id, action, reason
FROM audit_events
WHERE event_id IN ('E730', 'E735')
ORDER BY event_id;
```

## Cleanup

Confirm zero active sessions (`revoked_at IS NULL` in `staff_sessions`), zero bound encounters (`request_id IS NOT NULL` in `session_encounters`) and six stock movements if run after step 17. Clear process test variables, re-verify the disposable server UUID and ownership marker, then drop only the run-owned schemas and temporary accounts (`m`, `r`, and `r_audit`).
