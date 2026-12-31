# KAN-77 · Disposable low-stock warning and receipt fixtures

[API verification](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/docs/testing/KAN-77-KAN-75-verification.md) · [Ordered API checks](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/README.md#disposable-persistence-and-http-checks) · [Confirmation tests](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/tests/PrescriptionManagement.Api.Tests/ConfirmationApiTests.cs)

Run only against fresh, owned MySQL 8.4 schemas. Never run disposable warning fixtures against `pms_dev` or shared databases. EF Core migrations remain authoritative in `prescription-management-api`. Existing mappings (`stock_batches`, `stock_movements`, `request_items`, `completions`) suffice for KAN-77: no migration, no mutable warning flag and no new runtime database rights are required.

## Setup and least-privilege permissions

1. Follow the API README ordered checks through step 16 (`AtomicSupplyRoundTrip`) on two fresh disposable schemas over TLS VerifyCA.
2. Keep the exact step 16 runtime grants (`SELECT` and `UPDATE (on_hand)` on `stock_batches`, `SELECT, INSERT` on `stock_movements`, `INSERT` on `completions`, `UPDATE (usable_after, medicine_name_snapshot)` on `request_items`, `INSERT`-only on `audit_events`). Only the separate disposable fixture writer inserts, updates and removes the temporary replenishment batch `A77`.
3. Run `dotnet test -c Release --no-build --filter FullyQualifiedName~ConfirmationHttpRoundTrip` once per fresh target.

## Synthetic fixtures and expected reconciliation (15 January 2027)

At the start of this check, store A holds M101 batches `A0` (5 expired on 14 January), `A2` (4 eligible) and `A67` (6 eligible). Store B holds `B1` (24 eligible). Expiry day (`expires_on >= '2027-01-15'`) counts as usable. Fewer than 10 usable units triggers a warning (for example `Store A · M101 · 9 usable units remaining`).

| Stage | Store and medicine | Physical | Usable | Expected state |
| --- | --- | ---: | ---: | --- |
| Before confirmation | A / M101 | 15 | 10 | Clear (`lowStock = false`, `warningText = null`) |
| Confirm 1 unit from `A2` | A / M101 | 14 | 9 | Receipt (`usable_after = 9`) and live lookup warn |
| Add `A77` (1 unit expiring 2027-01-15) | A / M101 | 15 | 10 | Live lookup clears; receipt retry retains `usable_after = 9` |
| Increase `A77` to 2 units | A / M101 | 16 | 11 | Live lookup clear |
| Remove `A77` | A / M101 | 14 | 9 | Live lookup warns again |
| Supply last unit (competing requests) | A / M103 | 0 | 0 | Winning receipt (`usable_after = 0`) and lookup warn |
| Switch workspace to store B | B / M101 | 24 | 24 | Clear; store A receipt inaccessible |

## Reconciliation SQL

Run as the disposable observer identity at fixed business date `2027-01-15`:

```sql
-- 1. Independent store-scoped physical and usable totals (excluding expired batches)
SELECT store_id,
       medicine_id,
       SUM(on_hand) AS physical_units,
       SUM(CASE WHEN expires_on >= DATE '2027-01-15' THEN on_hand ELSE 0 END) AS usable_units,
       CASE WHEN SUM(CASE WHEN expires_on >= DATE '2027-01-15' THEN on_hand ELSE 0 END) < 10
            THEN 1 ELSE 0 END AS low_stock
FROM stock_batches
WHERE (store_id = 'A' AND medicine_id IN ('M101', 'M103'))
   OR (store_id = 'B' AND medicine_id = 'M101')
GROUP BY store_id, medicine_id
ORDER BY store_id, medicine_id;

-- 2. Verify committed receipt snapshot and movement for the M101 confirmation stay immutable
SELECT c.receipt_ref, i.item_id, i.medicine_id, i.units, i.usable_after,
       m.batch_id, m.units AS moved_units
FROM completions c
JOIN request_items i ON i.request_id = c.request_id
JOIN stock_movements m ON m.item_id = i.item_id
WHERE i.medicine_id = 'M101'
ORDER BY c.completed_at, c.receipt_ref, m.batch_id;
```

After replenishment and retry, the `completions` and `stock_movements` counts must not increase and the saved `usable_after` value of `9` remains unchanged.

## Cleanup

Confirm the temporary `A77` batch has been removed, six stock movements remain across the run, and zero live sessions (`revoked_at IS NULL` in `staff_sessions`) or bound encounters (`request_id IS NOT NULL` in `session_encounters`) persist. Clear process test variables, re-verify the disposable server UUID and ownership marker, then drop only the run-owned schemas and temporary accounts.
