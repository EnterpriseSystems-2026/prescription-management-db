# KAN-61 · Disposable medication history fixtures

Use only generated, isolated MySQL 8.4 targets. These partial supplies lack KAN-69 stock movements. Never import them into pms_dev. The API owns the EF migrations. This repository contains fixture expectations only.

## Preparation

Follow the API README through CustomerHttpRoundTrip on each fresh schema. The fourth migration, MedicationHistory, adds four tables. Expect 19 InnoDB tables at migration four or 20 with KAN-57, including migration history, and binary collation on all ten new identifiers or source references. Use the temporary migration identity as the disposable fixture writer. Give the runtime identity SELECT only on each new table. With that identity check that even zero-row INSERT, UPDATE and DELETE attempts fail for all four tables.

Run `dotnet test --no-build --filter FullyQualifiedName~MedicationPersistenceRoundTrip` from the API repository. Run once per target after the earlier filters. The test checks the target UUID, schema and account before writing.

| Fixture | Expected database evidence |
| --- | --- |
| H01 and H02 | C001 prior records, independent of the current medicine catalogue. H02 is newer. An undated H03 is read inside a transaction and rolled back. |
| M101 and M102 | Only M101 requires a DOB check. A catalogue rename preserves the earlier M101 name on supplied lines. |
| R61A and R61B | One completed M101 line each at stores A and B for C001. Keep both item IDs. The frozen balance of zero is valid. |
| R61C | Same-name C002 has a separate completion. Its line is absent from the C001 join. |
| R61D, R61E and R61F | Draft, refused and cancelled respectively. Each has an unsupplied line, no snapshots and no completion. |

Expect two priors, two medicines, six request items and three completions. The C001 reconciliation yields H01, H02, IR61A and IR61B. Do not use raw batch joins or group by display name. Check the duplicate source, completion, receipt and medicine keys, missing parents, nonpositive quantities and inconsistent snapshot pairs. Verify that no active session or bound encounter remains. Clean up only the owned targets and temporary accounts after validating ownership.

These are persistence checks. KAN-59 owns the HTTP read and ordering. KAN-69 owns atomic supply and replay.
