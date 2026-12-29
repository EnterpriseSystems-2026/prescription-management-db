# Prescription Management System | Database

**COMP70047 Enterprise Systems** · MSc group project

This repository holds MySQL 8.4 setup and fixture guidance for the prototype.

The API repository owns EF Core Code First migrations and the model snapshot. Keep schema changes there so the team has one migration history.

[KAN-53 · Disposable customer fixtures, access and reconciliation](KAN-53-Customer-Fixtures.md)

[KAN-61 · Medication history fixtures and isolation](KAN-61-Medication-Fixtures.md)

[Project documentation and diagrams](https://github.com/EnterpriseSystems-2026/prescription-management-docs/tree/dev) · [Backend API](https://github.com/EnterpriseSystems-2026/prescription-management-api) · [Organisation overview](https://github.com/EnterpriseSystems-2026)

## Local development baseline

[Local installation and permission evidence](https://github.com/EnterpriseSystems-2026/prescription-management-api/wiki/KAN-53-Customer-Persistence) covers the separate pms_dev setup. The four synthetic customers start at version 1. C001 has one allergy and one condition. C999 is absent. No request, verification or encounter was seeded. The version changes and R101/V53 examples in the disposable test do not belong in this baseline.
