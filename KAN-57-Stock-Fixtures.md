# KAN-57 · Disposable stock batch fixtures

Run only against fresh, owned MySQL 8.4 schemas. Use the API README in order through HistoryHttpRoundTrip. The fifth EF migration, StockBatches, belongs to the API repository. This guide does not provision pms_dev. The earlier synthetic completions have no stock movements and are independent of these opening balances.

## Set up and verify

1. Verify both disposable identities, schema name, server UUID and generation marker. Expect 20 InnoDB tables including migration history and five applied migrations. The four string columns on stock_batches use utf8mb4_0900_bin. Check the store and medicine foreign keys restrict parent deletion.
2. Grant the temporary runtime account SELECT on this table only as its additional privilege. Verify it cannot INSERT, UPDATE or DELETE, even with zero matching rows. Keep credentials out of the test log.
3. Run `dotnet test --no-build --filter FullyQualifiedName~StockBatchRoundTrip` once from the API repository after the ordered setup. The disposable writer reuses A, B and the existing M101 and M102 keys. It adds M103–M105 and the eight rows from the [shared synthetic cases](https://github.com/EnterpriseSystems-2026/prescription-management-docs/blob/main/05-development-readiness/data/fictional-cases.json). Earlier tests rename M101 to check snapshots. Compare catalogue keys and preserve that rename.
4. Reconcile the rows below as the restricted reader. Check that deleting M104 as the writer fails with MySQL 1451. Inspect the query plan for one store and medicine ordered by expires_on and batch_id. Tiny fixtures may favour a scan. Record the actual plan before drawing performance conclusions.
5. Verify zero live sessions and bound encounters. Remove only the run-owned accounts and schemas after rechecking ownership. Never roll back populated stock to an earlier migration.

## Independent reconciliation at 15 January 2027

| Store | Medicine | Batches and physical units | Physical | Eligible |
| --- | --- | --- | ---: | ---: |
| A | M101 | A0 5, A1 4, A2 6 | 15 | 10 |
| B | M101 | B1 24 | 24 | 24 |
| A | M102 | A3 12 | 12 | 12 |
| B | M102 | B2 14 | 14 | 14 |
| A | M104 | A4 3, expired | 3 | 0 |
| A | M105 | A5 0, unexpired | 0 | 0 |

A0 and A4 expired on 14 January. Count positive balances through their expiry date. M103 exists without batches. M999 has no catalogue row. These are persistence expectations for a fixed date. KAN-55 owns runtime calculation and responses.

The test rejects duplicate batch keys and duplicate lots within one store and medicine (1062), invalid parent IDs (1452), negative units and whitespace-only labels (3819). A rolled-back transaction checks same-lot reuse at another store and for another medicine, case-sensitive labels and expiry-day DATE round trips. Eight rows must remain afterwards.
