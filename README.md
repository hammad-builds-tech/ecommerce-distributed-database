# E-Commerce Database: Distribution, Concurrency, Security, NoSQL and Data Warehousing

### ADBMS CCP - Assignment 3 (CSC-470, Bahria University)

**Author:** Hammad Nazir (02-134232-011, BSCS-7B)

E-commerce database covering distribution, concurrency control, security and integrity, a MongoDB document model and a data warehouse with analytical queries.

## Stack

- PostgreSQL 19 + pgAdmin 4
- MongoDB 8.2 + MongoDB Compass

## Folders

| Folder | Contents |
|---|---|
| `sql/` | PostgreSQL scripts 01-08 (schema and data, transactions and concurrency, security and integrity, integrated prototype, warehouse ETL, analytical queries, demo views) |
| `mongodb/` | `05_mongodb_reviews.js` - reviews collection, validator, CRUD and aggregation |
| `screenshots/` | Screenshots from pgAdmin 4 and MongoDB Compass |
| `docs/` | Architecture and star schema diagrams |
| `report/` | Final report (PDF and DOCX) |
| `logs/` | Output of a full clean run of every script |

## How to run

```bash
createdb ecommerce_ccp
psql -d ecommerce_ccp -f sql/01_schema_and_data.sql
psql -d ecommerce_ccp -f sql/02_transactions_concurrency.sql
psql -d ecommerce_ccp -f sql/03_security_integrity.sql
psql -d ecommerce_ccp -f sql/04_integrated_prototype.sql
psql -d ecommerce_ccp -f sql/06_warehouse_etl.sql
psql -d ecommerce_ccp -f sql/07_analytics_queries.sql
psql -d ecommerce_ccp -f sql/08_demo_views.sql
mongosh --file mongodb/05_mongodb_reviews.js
```

Files 02-04 contain intentional demo errors (lock conflicts, permission checks, constraint violations and a simulated node failure), so run them without stopping on errors.
Running file 01 again resets the whole database; run the rest again in the same order afterwards.
