# KAN-53 · Reconcile customer fixtures

[API review](https://github.com/EnterpriseSystems-2026/prescription-management-api/pull/15) · [Source of synthetic cases](https://github.com/EnterpriseSystems-2026/prescription-management-docs/blob/main/05-development-readiness/data/fictional-cases.json) · [Verification design](https://github.com/EnterpriseSystems-2026/prescription-management-docs/blob/main/05-development-readiness/KAN-4-Customer-Verification.md)

Use the [API test instructions](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/7365fca6f2e8a83d388c04d5d4d81d0d0aa7a15f/README.md) on two new disposable MySQL 8.4 schemas. The API owns the migrations, snapshot and [fixture writer](https://github.com/EnterpriseSystems-2026/prescription-management-api/blob/7365fca6f2e8a83d388c04d5d4d81d0d0aa7a15f/tests/PrescriptionManagement.Api.Tests/CustomerPersistenceTests.cs). There is no production seed or second SQL schema here. Never run the disposable fixture writer against pms_dev. Discard both targets after checking the run.

## Order and permissions

1. Begin with the API migration suite. Expect StaffCredentials to have nine tables including migration history. CustomerPersistence brings the count to 15 with three migrations. Reapplying does not add a table. Only disposable target A permits the reversal test.
2. Run the existing session and grant checks. They establish S001, Counter assignment A1 at store A and an independent A2. Revoke fixture write access before the restricted tests. Keep credentials out of commands, evidence and Git.
3. Give runtime SELECT on customers, allergies and customer_conditions, SELECT and INSERT on prescription_requests and verifications, and SELECT, INSERT and UPDATE on session_encounters. Keep the original session grants. Check that updating customers or requests, editing or removing evidence and directly deleting a slot are denied. Cleanup uses the session FK cascade with no tracked child deletes.
4. Run CustomerPersistenceRoundTrip once per target. The isolated migration identity creates the four source rows. The existing runtime identity reads them. The test clock starts at 2027-01-15 09:12:43 UTC.

| ID | Check |
| --- | --- |
| C001 | Alex Example, 2000-01-15. Only this customer has Example A and Example B. |
| C002 | Alex Example, 1995-03-21. Same name, independent ID and unknown reviews. |
| C003 | Inactive and retained. Refusing a match belongs to KAN-51. |
| C004 | Reviewed empty. Non-identity changes leave version 1, name and birth date change together to 2, restoration gives 3. A rolled-back deactivation leaves 3. |
| C999 | Absent. A draft referencing this ID violates the customer FK. |

## Reconcile before cleanup

Expect four customer rows, one test request R101, one verification V53 and no session_encounters or live sessions. R101 and V53 are constructed by the test to exercise relationships. They are not evidence of a successful identity match through HTTP. Neither the rolled-back draft nor a mismatched binding may survive. Check that both schemas and all four temporary principals are gone even after a failed run.

## Local development baseline

[Local installation and permission evidence](https://github.com/EnterpriseSystems-2026/prescription-management-api/wiki/KAN-53-Customer-Persistence) covers the separate pms_dev setup. The four synthetic customers start at version 1. C001 has one allergy and one condition. C999 is absent. No request, verification or encounter was seeded. The version changes and R101/V53 examples in the disposable test do not belong in this baseline.
