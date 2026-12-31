# KAN-81 · Disposable prescription report fixtures

[API verification](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/docs/testing/KAN-81-KAN-79-verification.md) · [Ordered API checks](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/README.md#disposable-persistence-and-http-checks) · [Report tests](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/tests/PrescriptionManagement.Api.Tests/ReportApiTests.cs)

Run only against fresh, owned MySQL 8.4 schemas. Never run disposable report fixtures against `pms_dev` or shared databases. EF Core migrations remain authoritative in `prescription-management-api`. Existing tables and indexes (`staff_assignments`, `prescription_requests`, `completions`, `request_items`) support KAN-81 with no migration and no additional runtime privileges.

## Setup and least-privilege permissions

1. Follow the API README ordered checks through step 9 (`CustomerHttpRoundTrip`) on two fresh disposable schemas over TLS VerifyCA.
2. In step 10, grant runtime `SELECT` only on `prior_medications`, `medicines`, `request_items` and `completions`. Keep `audit_events` `INSERT`-only for runtime.
3. Run `dotnet test -c Release --no-build --filter FullyQualifiedName~ReportHttpRoundTrip` **before** `MedicationPersistenceRoundTrip` so the `P01`–`P03` fixture remains isolated from counter supply fixtures. The test removes `P01`–`P03` and restores store B's time zone before exiting.
4. Continue through step 17 (`ConfirmationHttpRoundTrip`) to verify live split-batch report grain on an independent counter dataset.

## Isolated P01–P03 fixtures (clock 17 January 2027)

Both stores start in `Europe/London`. A refused request and a rolled-back completion are also exercised and must contribute zero rows and zero units.

| Receipt | Store | Customer | Medicine | Units | Completed at (UTC) |
| --- | --- | --- | --- | ---: | --- |
| `P01` | A | `C001` | `M101` | 1 | `2027-01-15 00:00:00` |
| `P02` | A | `C002` | `M102` | 2 | `2027-01-15 23:59:00` |
| `P03` | B | `C001` | `M102` | 3 | `2027-01-16 00:00:00` |

| Filter slice (`Europe/London` unless noted) | Expected receipts (newest first) | Prescriptions | Units |
| --- | --- | ---: | ---: |
| All permitted stores (A and B) | `P03`, `P02`, `P01` | 3 | 6 |
| `2027-01-15` to `2027-01-15` | `P02`, `P01` | 2 | 3 |
| `2027-01-15` with store B in `America/New_York` | `P03`, `P02`, `P01` | 3 | 6 |
| `customerId = C001` | `P03`, `P01` | 2 | 4 |
| `medicineId = M102` | `P03`, `P02` | 2 | 5 |
| `2027-01-15` + `C001` + `M101` | `P01` | 1 | 1 |
| `2027-01-15` + `C001` + `M102` | Empty | 0 | 0 |
| Store A scope only | `P02`, `P01` | 2 | 3 |

## Live split-batch grain reconciliation (step 17)

In `ConfirmationHttpRoundTrip` (independent of `P01`–`P03`), query store A for `C001` and `M101` on `2027-01-15`. The 5-unit supply allocated across two batches (`A1` 4 + `A2` 1) must appear once for 5 units, alongside the later 1-unit sale and recovered 1-unit HTTP confirmation: expect **3 prescriptions and 7 units** regardless of retries or multiple batch movements.

## Reconciliation SQL

Run as the disposable observer identity (no join to `stock_movements`, `customers`, or clinical tables):

```sql
-- 1. Receipt-grain report query with per-store UTC day boundaries
-- For 2027-01-15 in Europe/London: [2027-01-15 00:00:00, 2027-01-16 00:00:00)
-- For 2027-01-15 in America/New_York: [2027-01-15 05:00:00, 2027-01-16 05:00:00)
WITH permitted(store_id, start_utc, end_utc) AS (
    SELECT 'A', TIMESTAMP '2027-01-15 00:00:00', TIMESTAMP '2027-01-16 00:00:00'
    UNION ALL
    SELECT 'B', TIMESTAMP '2027-01-15 00:00:00', TIMESTAMP '2027-01-16 00:00:00'
),
matches_scoped AS (
    SELECT c.receipt_ref, c.completed_at, a.store_id, r.customer_id, i.medicine_id, i.units
    FROM permitted p
    JOIN staff_assignments a ON a.store_id = p.store_id
    JOIN prescription_requests r ON r.opened_by = a.assignment_id AND r.state = 'completed'
    JOIN completions c ON c.request_id = r.request_id AND c.confirmed_by = r.opened_by
    JOIN request_items i ON i.request_id = r.request_id
    WHERE c.completed_at >= p.start_utc
      AND c.completed_at <  p.end_utc
)
SELECT COUNT(*) AS prescriptions, COALESCE(SUM(units), 0) AS total_units
FROM matches_scoped;

-- 2. Confirm split-batch movements never multiply receipt rows (step 17 live check)
SELECT c.receipt_ref, i.units AS receipt_units, COUNT(m.batch_id) AS batch_rows,
       COALESCE(SUM(m.units), 0) AS moved_units
FROM completions c
JOIN prescription_requests r ON r.request_id = c.request_id AND r.state = 'completed'
JOIN staff_assignments a ON a.assignment_id = r.opened_by AND c.confirmed_by = r.opened_by
JOIN request_items i ON i.request_id = r.request_id
LEFT JOIN stock_movements m ON m.item_id = i.item_id
WHERE a.store_id = 'A' AND r.customer_id = 'C001' AND i.medicine_id = 'M101'
GROUP BY c.receipt_ref, c.completed_at, i.units
ORDER BY c.completed_at DESC, c.receipt_ref DESC;
```

## Cleanup

After `ReportHttpRoundTrip`, confirm `P01`–`P03` and temporary medicines/completions are removed and store B is back in `Europe/London`. At the end of the disposable run, confirm zero active sessions (`revoked_at IS NULL` in `staff_sessions`) and zero bound encounters (`request_id IS NOT NULL` in `session_encounters`), clear test variables, re-verify server UUID and ownership marker, and drop only the run-owned schemas and temporary accounts.
