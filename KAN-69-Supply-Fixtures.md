# KAN-69 · Disposable atomic supply fixtures

[API verification](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/docs/testing/KAN-69-verification.md) · [Ordered API checks](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/README.md#disposable-persistence-and-http-checks) · [Persistence tests](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/main/tests/PrescriptionManagement.Api.Tests/SupplyPersistenceTests.cs)

Run only against fresh, owned MySQL 8.4 schemas. Never run disposable supply fixtures against `pms_dev` or shared databases. EF Core migrations and the model snapshot remain authoritative in `prescription-management-api`. Migration 8 (`20261230081332_SupplyMovements`) adds `stock_movements` (21 InnoDB tables including `__EFMigrationsHistory`), restrictive foreign keys to `request_items` and `stock_batches`, `ck_movement_units` (`units > 0`) and the `BEFORE UPDATE` trigger `freeze_supplied_item` on `request_items`.

## Setup and least-privilege permissions

1. Follow the API README ordered checks through step 15 (`SupplyUpgrade`) on two fresh disposable schemas (`pmsit<run>a` and `pmsit<run>b`) over TLS VerifyCA. Only target A rehearses the empty rollback; downgrade is guarded by `ck_empty_movements` and blocked once any movement exists.
2. Keep the migration identity separate from the runtime identity. Before step 16, keep the step 14 runtime grants and add only:
   - `SELECT, INSERT` on `stock_movements`
   - `INSERT` on `completions`
   - `UPDATE (on_hand)` on `stock_batches`
   - `UPDATE (usable_after, medicine_name_snapshot)` on `request_items`
3. Verify the runtime identity cannot `UPDATE` or `DELETE` `completions` or `stock_movements`, and that `freeze_supplied_item` rejects any update to a supplied `request_items` row (`SQLSTATE '45000'`). Keep `audit_events` `INSERT`-only for runtime. Review trigger privileges and MySQL binary logging policy before any hosted deployment.
4. Run `dotnet test -c Release --no-build --filter FullyQualifiedName~AtomicSupplyRoundTrip` once per fresh target.

## Synthetic fixtures and expected outcomes

| Scenario | Fixture setup (15 January 2027) | Expected database evidence |
| --- | --- | --- |
| FEFO split allocation | Request 5 units of M101 at store A (`A0` 5 expired, `A1` 4 eligible, `A2` 6 eligible; store B `B1` 24). | Two movements (`A1` 4, `A2` 1), `A1.on_hand = 0`, `A2.on_hand = 5`, `A0` unchanged at 5, `B1` unchanged at 24. One completion, one history line with `usable_after = 5` and frozen medicine name. |
| Idempotent retry | Subsequent sale reduces A/M101 usable stock to 4; catalogue renames M101. | Retry returns original receipt name, `usable_after = 5`, receipt reference and UTC timestamp with no extra movement, deduction or supply audit event. |
| Refusals and rollback | Missing product evidence, wrong store, 11-unit shortage, invalid audit actor, or post-flush rollback. | Zero new movements, zero completions, null snapshots on unsupplied lines and unchanged `on_hand` across all batches. |
| Last-unit contention | Two concurrent Counter assignments request 1 unit of M103 expiring on the business date. | Competing connection waits/times out while winner holds batch lock; after commit, loser sees shortage. Exactly 1 movement and 1 completion survive. |

## Reconciliation SQL

Run as the disposable migration/observer account after `AtomicSupplyRoundTrip` (before `ConfirmationHttpRoundTrip`):

```sql
-- 1. Every live supplied line reconciles exactly to its stock movements (0 rows expected)
-- Exclude KAN-61 partial completions (R61A-R61C) which have no stock movements
SELECT i.item_id, i.request_id, i.units AS line_units,
       COALESCE(SUM(m.units), 0) AS moved_units,
       i.usable_after, i.medicine_name_snapshot
FROM request_items i
JOIN completions c ON c.request_id = i.request_id
LEFT JOIN stock_movements m ON m.item_id = i.item_id
WHERE c.request_id NOT IN ('R61A', 'R61B', 'R61C')
GROUP BY i.item_id, i.request_id, i.units, i.usable_after, i.medicine_name_snapshot
HAVING i.units <> COALESCE(SUM(m.units), 0)
    OR i.usable_after IS NULL
    OR i.medicine_name_snapshot IS NULL;

-- 2. Unsupplied lines hold no movements, completions or snapshots (0 rows expected)
SELECT i.item_id, i.request_id
FROM request_items i
LEFT JOIN completions c ON c.request_id = i.request_id
LEFT JOIN stock_movements m ON m.item_id = i.item_id
WHERE c.request_id IS NULL
  AND (m.item_id IS NOT NULL OR i.usable_after IS NOT NULL OR i.medicine_name_snapshot IS NOT NULL);

-- 3. Post-run totals: expect 3 new completions (6 total with KAN-61), 4 movements, B/M101 = 24
SELECT (SELECT COUNT(*) FROM completions) AS completions_total,
       (SELECT COUNT(*) FROM stock_movements) AS movements_total,
       (SELECT on_hand FROM stock_batches WHERE batch_id = 'B1') AS store_b_m101_on_hand;
```

## Cleanup

Confirm zero active sessions (`revoked_at IS NULL` in `staff_sessions`) and zero bound encounters (`request_id IS NOT NULL` in `session_encounters`). Clear process test environment variables, re-verify the disposable server UUID and ownership marker, then drop only the run-owned schemas and temporary accounts (`m` and `r`). Never roll back a populated ledger to migration 7.
