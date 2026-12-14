-- © 2026 FJBO
--
-- Extracts the raw data of the detailed section of the business report
-- (see 'Data Extraction' in `README.md`): one row per rental event, read
-- from the DVD Rental source tables and inserted into `report_detailed`.
--
--     * All 12 fields of `report_detailed` are filled, including the
--       identifiers `city_id` and `category_id`.
--     * The rows are read through the full JOIN path of the source
--       tables (see 'Full JOIN Path' in `README.md`).
--     * `rental_status` and `customer_name` are transformed as they are
--       extracted, by calling `fn_rental_status` and `fn_customer_name`
--       (see `create-transform-function.sql`) from the `SELECT` list.
--     * Every join is an `INNER JOIN` and loses no rental: each one
--       follows a `NOT NULL` foreign key, except the join to
--       `film_category`, where every film of the sample database has
--       exactly one category.
--
-- Prerequisite: `create-transform-function.sql` and
-- `create-detailed-table.sql` have been run (see `scripts\setup-db.bat`),
-- and `report_detailed` is empty.
--
-- The script is a single statement with no `BEGIN` or `COMMIT`, so the
-- stored procedure of the report and the tests can run it inside their
-- own transaction. Run on its own, `psql` commits it as soon as it
-- succeeds.
--
-- Not safe to run twice in a row: the rows are added to those the table
-- already holds, so a second run is rejected by the primary key on
-- `rental_id` and inserts nothing. Empty the table first, with
-- `TRUNCATE report_detailed;` or by running `create-detailed-table.sql`
-- again.
--
-- Usage:
--     psql -U postgres -d dvdrental -f extract-raw-data.sql


INSERT INTO report_detailed (
    rental_id,
    rental_date,
    return_date,
    rental_status,
    city_id,
    city,
    category_id,
    category_name,
    film_title,
    customer_id,
    customer_name,
    store_id
)
SELECT
    r.rental_id,
    r.rental_date,
    r.return_date,
    fn_rental_status(r.return_date) AS rental_status,
    ci.city_id,
    ci.city,
    cat.category_id,
    cat.name AS category_name,
    f.title AS film_title,
    r.customer_id,
    fn_customer_name(c.first_name, c.last_name) AS customer_name,
    i.store_id

FROM rental AS r
    INNER JOIN inventory AS i
        ON i.inventory_id = r.inventory_id
    INNER JOIN film AS f
        ON f.film_id = i.film_id
    INNER JOIN film_category AS fc
        ON fc.film_id = i.film_id
    INNER JOIN category AS cat
        ON cat.category_id = fc.category_id
    INNER JOIN customer AS c
        ON c.customer_id = r.customer_id
    INNER JOIN address AS a
        ON a.address_id = c.address_id
    INNER JOIN city AS ci
        ON ci.city_id = a.city_id;
