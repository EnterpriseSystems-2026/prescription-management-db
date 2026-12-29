# Prescription Management System | Database

**COMP70047 Enterprise Systems** · MSc group project

This repository holds MySQL 8.4 setup and fixture guidance for the prototype.

The API repository owns EF Core Code First migrations and the model snapshot. Keep schema changes there so the team has one migration history.

[KAN-53 · Disposable customer fixtures, access and reconciliation](KAN-53-Customer-Fixtures.md)

[KAN-57 · Disposable stock batch fixtures and reconciliation](KAN-57-Stock-Fixtures.md)

[KAN-61 · Medication history fixtures and isolation](KAN-61-Medication-Fixtures.md)

[Project documentation and diagrams](https://github.com/EnterpriseSystems-2026/prescription-management-docs/tree/dev) · [Backend API](https://github.com/EnterpriseSystems-2026/prescription-management-api) · [Organisation overview](https://github.com/EnterpriseSystems-2026)

## Local development baseline

[Local installation and permission evidence](https://github.com/EnterpriseSystems-2026/prescription-management-api/wiki/KAN-53-Customer-Persistence) covers the separate pms_dev setup. The four synthetic customers start at version 1. C001 has one allergy and one condition. C999 is absent. No request, verification or encounter was seeded during KAN-53. The version changes and R101/V53 examples in the disposable test do not belong in this baseline.

## Local pms_dev baseline · 29 December 2026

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

Three existing drafts, six verification events and 115 audit events were preserved. No live sessions or bound encounters remained. The local server returned to its previous stopped state. This is a database check only. KAN-59 and frontend work remain unstarted.
