# Banking Management System

A simplified, enterprise-style banking platform. Users can open accounts, deposit, withdraw, and transfer money; admins manage users and accounts; every action is recorded in an append-only ledger.

## Repo structure

```
backend/         API + business logic (auth, accounts, transactions, admin)
frontend/        Web UI for customers and admins
database/        Schema, stored procedures, seed data, migrations
python-reports/  Reporting / analytics scripts (statements, audits, dashboards)
README.md
```

## Components

### `database/`
MySQL 8.0+ schema with three core tables (`users`, `accounts`, `transactions`) and stored procedures (`sp_deposit`, `sp_withdraw`, `sp_transfer`) that wrap all money movement in row-locked transactions. Transfers lock accounts in ascending id order to avoid deadlocks.

See [database/schema.sql](database/schema.sql).

### `backend/`
Exposes a REST API over the stored procedures. Handles authentication, authorization (CUSTOMER vs ADMIN roles), input validation, and request logging. Application code never updates balances directly — it calls the stored procedures so the ledger and balance can't drift apart.

### `frontend/`
Customer-facing web app for account management, transfers, and statements. Includes an admin console for managing users and accounts.

### `python-reports/`
Standalone Python scripts that read the database to produce account statements, transaction audits, daily volume reports, and other analytics. Read-only — does not mutate banking data.

## Status

- [x] Part 1 — Database schema + stored procedures
- [ ] Part 2 — Backend API
- [ ] Part 3 — Frontend
- [ ] Part 4 — Python reports
