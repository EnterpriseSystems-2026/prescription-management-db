# Prescription Management System | Database

**COMP70047 Enterprise Systems** · MSc group project

This repository holds MySQL 8.4 setup and fixture guidance for the prototype.

The API repository owns EF Core Code First migrations and the model snapshot. Keep schema changes there so the team has one migration history.

## Disposable synthetic setup

### Windows PowerShell

From this checkout with the API and docs alongside it, use PowerShell 7.4+, Node 24, the API's pinned .NET SDK and MySQL Community Server 8.4 binaries. No installed service is needed. Run one of the following commands.

```powershell
./scripts/setup.ps1 counter
./scripts/setup.ps1 reporting
```

The [Windows runner](scripts/setup.ps1) looks under `$env:LOCALAPPDATA\Programs\EnterpriseSystems-2026\mysql84\bin`. Pass `-MySqlBin` for another binaries directory. It creates a new temporary data directory, selects a free loopback port and verifies its own server UUID and TLS CA. It uses the same [grant template](scripts/grants.sql.in) and seed as CI. It checks all 21 table checksums on replay and counts receipts and audit events. Add `-VerifyOnly` to tear down immediately after these checks. Otherwise keep the terminal open until finished, then press Enter.

### Linux and CI

Use Linux with Docker Engine (host networking, loopback port 13306 free), Bash, MySQL 8 client, OpenSSL, Python 3, Node 24 and the .NET SDK from the API global.json. Check out the API and docs as sibling repositories. From this repository run one command per disposable profile.

```bash
bash scripts/setup.sh counter
# After cleanup, for the independent report cases
bash scripts/setup.sh reporting
```

Supply a throwaway password of 16+ characters at the hidden prompt or through PMS_TEST_PASSWORD. The [Linux runner](scripts/ci/validate-db-fixtures.sh) creates its own TLS MySQL 8.4 container, migrates through the API, runs the [generator](scripts/seed.mjs) twice and checks counts, table checksums, ten SQL queries and grants. It prints restricted client file paths for use in another terminal. Keep those files private. Enter ends the session and verifies schema and account removal. No external database option is supported. Avoid logging generated SQL or copying it to another instance.

### Using either runner

Use a synthetic password of 16 or more characters at the prompt or set PMS_TEST_PASSWORD only for this process. In another terminal use `mysql --defaults-file="<runtime.cnf path>" <database>`. Use audit.cnf only for audit review. To connect the API, use the runtime client settings in process-only ConnectionStrings__Pms with VerifyCA and the supplied CA file. Set Audit__ReaderPassword separately from audit.cnf. Never commit, print or share those settings. Each run starts fresh.

The [v1 cases](https://github.com/EnterpriseSystems-2026/prescription-management-docs/blob/bdb90ca449646558ab1c98732b962ca2ec53f825/05-development-readiness/Synthetic-test-data.md) use London dates. Use 15 January 2027 for counter comparisons and 17 January for reports. The runner does not change the API clock. Grants start in 2025 and clinical reviews use 5 December 2026. Repeating the seed preserves existing keys, hashes and balances. Start fresh to reset or change credentials.

- **Counter** uses S001–S011 as usernames, the W2 multi-role override for S005, disabled S008, organisation administrator S009 and unassigned S010. C001 has two prior medicines. A/M101 has 15 physical and 10 usable units, B has 24. This variant sets A/M102 to nine and adds one M103 unit expiring on the reference day.
- **Reporting** enables S003, S006 and S009 only. P01–P03 contribute six units across three dedicated consumed lots. P04 has failed evidence and no receipt or movement.
- Runtime has audit INSERT only. The independent runtime-name-plus-`_audit` account can read nine audit columns excluding `target_ref`. Keep migration credentials separate.

## Historical fixture evidence

[KAN-53 · Disposable customer fixtures, access and reconciliation](KAN-53-Customer-Fixtures.md)

[KAN-57 · Disposable stock batch fixtures and reconciliation](KAN-57-Stock-Fixtures.md)

[KAN-61 · Medication history fixtures and isolation](KAN-61-Medication-Fixtures.md)

[KAN-69 · Disposable atomic supply fixtures and movement reconciliation](KAN-69-Supply-Fixtures.md)

[KAN-73 · Disposable audit ordering and restricted access fixtures](KAN-73-Audit-Fixtures.md)

[KAN-77 · Disposable low-stock warning and receipt snapshot fixtures](KAN-77-Warning-Fixtures.md)

[KAN-81 · Disposable prescription report grain and boundary fixtures](KAN-81-Report-Fixtures.md)

[Project documentation and diagrams](https://github.com/EnterpriseSystems-2026/prescription-management-docs/tree/dev) · [Backend API](https://github.com/EnterpriseSystems-2026/prescription-management-api) · [Organisation overview](https://github.com/EnterpriseSystems-2026)

## Local development baseline

[Local installation and permission evidence](https://github.com/EnterpriseSystems-2026/prescription-management-api/wiki/KAN-53-Customer-Persistence) covers the separate pms_dev setup. The four synthetic customers start at version 1. C001 has one allergy and one condition. C999 is absent. No request, verification or encounter was seeded during KAN-53. The version changes and R101/V53 examples in the disposable test do not belong in this baseline.

## Earlier KAN-61 baseline · 29 December 2026

The [merged migration](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/0c67391c6e82b8315fd1f518a03d3342033a7254/src/PrescriptionManagement.Api/Migrations/20261229003039_MedicationHistory.cs) is installed on local MySQL 8.4.13. The Release script from CustomerPersistence to MedicationHistory matched the reviewed SQL byte for byte. The separate migration identity applied 20261229003039_MedicationHistory. The database now has four EF migrations, 19 InnoDB tables including migration history, ten new binary-collated columns and five new restrictive foreign keys.

**Recovery evidence.** Before the change we saved a restricted logical dump of all 15 existing tables, a SHA-256 digest, the runtime grants and application table checksums outside Git. We checked the table count and dump completion. No restore rehearsal was performed. Checksums of all 14 pre-existing application tables matched after installation. Do not run the reverse migration on populated data.

**Access.** The only runtime grant changes were table-level SELECT on medicines, prior_medications, request_items and completions. The runtime identity read all four over verified-CA TLS 1.3. MySQL returned 1142 for each zero-row INSERT, UPDATE and DELETE probe on each table. All 12 writes were denied.

**Synthetic data.** The migration identity inserted the following [fictional cases](https://github.com/EnterpriseSystems-2026/prescription-management-docs/blob/main/05-development-readiness/data/fictional-cases.json) in a single transaction. The identifiers and external source references for the two priors are H01 and H02.

| Record | Verified local result |
| --- | --- |
| Catalogue | M101 through M105 use their Sample item names. Only M101 requires the extra DOB check. M999 is absent. |
| C001 · H02 | Sample item M102, 4 December 2026 |
| C001 · H01 | Sample item M103, 21 October 2026 |
| C002, C003, C004 | No prior rows. Existing registration and review dates preserved. |
| Request items and completions | Both empty. Partial supplies without movements remain disposable only. |

Three existing drafts, six verification events and 115 audit events were preserved. No live sessions or bound encounters remained. The local server returned to its previous stopped state. This is a database check only. These figures predate the KAN-59 live API checks.

## Installed on local pms_dev · 29 December 2026

The separate migration account applied [20261229093848_StockBatches](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/c6c38323f6b58c2fac50444b2622ee1c8eacfd60/src/PrescriptionManagement.Api/Migrations/20261229093848_StockBatches.cs) to MySQL 8.4.13 using the reviewed Release script from MedicationHistory. The database has five EF migrations and 20 InnoDB tables including migration history. Both parent foreign keys restrict deletion. The table has four binary-collated text columns, two checks and a unique lot key within each store and medicine.

**Recovery and preservation.** Before migration, a restricted local backup captured the 19 original tables, runtime grants and application table checksums outside Git. The dump table count, completion marker and SHA-256 digest were checked. No restore rehearsal was performed. All 18 previous application table checksums matched afterwards, preserving three drafts, ten verification events, two prior medications and 157 audit events. No live sessions or bound encounters remained.

**Permissions.** The only runtime grant added was SELECT on stock_batches. The restricted runtime account read all eight rows over CA-verified TLS 1.3. MySQL denied zero-row INSERT, UPDATE and DELETE probes with error 1142. EXPLAIN selected the store, medicine, expiry and batch index for A/M101.

### Opening balances at the synthetic business date

The migration account inserted [eight synthetic batches](https://github.com/EnterpriseSystems-2026/prescription-management-docs/blob/a3efd58a98cf3f44d41aabc94829997786aa123e/05-development-readiness/data/fictional-cases.json) in one transaction after checking that stock_batches was empty. The restricted reader matched all 48 stored values to the source. The independent SQL check used **15 January 2027**, including expiry day. On the installation date the January expiries were still in the future. Use the fixed fixture date when reproducing these results.

| Store | Medicine | Batches | Physical | Eligible |
| --- | --- | --- | ---: | ---: |
| A | M101 | A0, A1, A2 | 15 | 10 |
| A | M102 | A3 | 12 | 12 |
| A | M104 | A4 | 3 | 0 |
| A | M105 | A5 | 0 | 0 |
| B | M101 | B1 | 24 | 24 |
| B | M102 | B2 | 14 | 14 |
| **Total** | | **8** | **68** | **60** |

M103 remains in the catalogue without a batch. M999 remains absent. These totals are reconciliation results only. No live quantity, warning or expiry flag was persisted. The local server returned to its original stopped state. Do not rerun the initial inserts against a populated database or import the disposable completion fixtures.
