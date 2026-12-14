-- © 2026 FJBO
--
-- Tests the extraction query `extract-raw-data.sql` (see 'Data
-- Extraction' in `README.md`), which fills the detailed table
-- `report_detailed` with one row per rental event.
--
-- The script leaves the database unchanged. It has six parts:
--
--     1. Source assumptions   The six joins of the query that follow a
--                             foreign key join on a `NOT NULL` column
--                             that has that foreign key, and every
--                             rented film has exactly one category.
--     2. Extraction           `extract-raw-data.sql` is run with `\ir`
--                             into the emptied table, and its duration is
--                             reported with `\timing`.
--     3. Completeness         One row per rental: no rental is missing
--                             and no row is extra.
--     4. Accuracy             Every field read as is matches its source
--                             column, looked up by `rental_id`.
--     5. Transformations      `rental_status` and `customer_name` agree
--                             with `fn_rental_status` and
--                             `fn_customer_name` applied to the source
--                             columns.
--     6. Report readiness     The rentals counted per `city_id`, per
--                             `category_id` and per pair reconcile with
--                             the source tables, and the answer to the
--                             business question is previewed.
--
-- Everything runs inside a transaction that ends with `ROLLBACK`: the
-- extracted rows are not kept, and any rows the table already held are
-- restored. A last check, after the rollback, compares the table with a
-- checksum taken before the test.
--
-- Every check reports `PASS` or `FAIL` in the `result` column, so a
-- failure is visible without comparing values by eye.
--
-- If the extraction fails, PostgreSQL aborts the transaction: the checks
-- after it report an error instead of a result, and the `ROLLBACK`
-- still leaves the database unchanged.
--
-- Prerequisite: `create-transform-function.sql` and
-- `create-detailed-table.sql` have been run (see `scripts\setup-db.bat`).
--
-- `\ir` finds `extract-raw-data.sql` relative to the directory of this
-- script, so the test can be run from any directory.
--
-- Usage:
--     psql -U postgres -d dvdrental -f test-raw-data-extraction.sql


-- The row count and a checksum of the table before the test, kept in
-- the psql variables `rows_before` and `checksum_before` for the last
-- check.
SELECT
    COUNT(*) AS rows_before,
    md5(COALESCE(STRING_AGG(d::text, ',' ORDER BY d.rental_id), '')) AS checksum_before

FROM report_detailed AS d
\gset


BEGIN;


-- ---------------------------------------------------------------------
-- 1. Source assumptions
--
-- An `INNER JOIN` drops a row with no match and repeats a row with
-- several, so the query returns one row per rental only if each rental
-- finds exactly one match in every joined table (see 'Why the
-- `INNER JOIN`s Lose No Rentals' in `README.md`).
-- ---------------------------------------------------------------------

-- Six of the joins follow a foreign key. A `NOT NULL` column always has
-- a value to look up, and its foreign key guarantees the row it refers
-- to exists and is the only one with that key.
SELECT
    e.table_name || '.' || e.column_name || ' -> ' || e.ref_table AS test_case,
    col.is_nullable,
    fk.definition,
    CASE
        WHEN col.is_nullable = 'NO' AND fk.definition IS NOT NULL THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    VALUES
        (1, 'rental',        'inventory_id', 'inventory', 'inventory_id'),
        (2, 'inventory',     'film_id',      'film',      'film_id'),
        (3, 'film_category', 'category_id',  'category',  'category_id'),
        (4, 'rental',        'customer_id',  'customer',  'customer_id'),
        (5, 'customer',      'address_id',   'address',   'address_id'),
        (6, 'address',       'city_id',      'city',      'city_id')
) AS e (position, table_name, column_name, ref_table, ref_column)
    LEFT JOIN information_schema.columns AS col
        ON col.table_schema = 'public'
        AND col.table_name = e.table_name
        AND col.column_name = e.column_name
    LEFT JOIN LATERAL (
        SELECT pg_get_constraintdef(c.oid) AS definition
        FROM pg_constraint AS c
        WHERE c.conrelid = to_regclass('public.' || e.table_name)
            AND c.contype = 'f'
            AND pg_get_constraintdef(c.oid) LIKE
                'FOREIGN KEY (' || e.column_name || ') REFERENCES '
                || e.ref_table || '(' || e.ref_column || ')%'
        LIMIT 1
    ) AS fk
        ON TRUE

ORDER BY e.position;


-- The join from `inventory` to `film_category` is the one that relies
-- on the data instead of the schema: the primary key of `film_category`
-- allows a film with no category or with several. A film with no
-- category would drop its rentals and a film with several would repeat
-- them, so every film that has been rented must have exactly one.
SELECT
    'Every rented film has exactly one category' AS test_case,
    COUNT(*) AS films_checked,
    COUNT(*) FILTER (WHERE f.categories = 0) AS without_category,
    COUNT(*) FILTER (WHERE f.categories > 1) AS with_several_categories,
    CASE
        WHEN COUNT(*) > 0 AND COUNT(*) FILTER (WHERE f.categories <> 1) = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    SELECT
        rented.film_id,
        COUNT(fc.category_id) AS categories

    FROM (
        SELECT DISTINCT i.film_id
        FROM rental AS r
            INNER JOIN inventory AS i
                ON i.inventory_id = r.inventory_id
    ) AS rented
        LEFT JOIN film_category AS fc
            ON fc.film_id = rented.film_id

    GROUP BY rented.film_id
) AS f;


-- ---------------------------------------------------------------------
-- 2. Extraction
--
-- The query expects an empty table, so the table is emptied first; the
-- final `ROLLBACK` restores whatever it held. `extract-raw-data.sql` is
-- then run as is, with `\ir`, so the delivered script is what is tested
-- rather than a copy of it. psql reports `INSERT 0` followed by the
-- number of rows inserted, and `\timing` reports the duration of the
-- extraction on the `Time:` line after it.
-- ---------------------------------------------------------------------

DELETE FROM report_detailed;

\timing on
\ir ../extract-raw-data.sql
\timing off


-- A sample of the extracted rows, outstanding rentals first so both
-- statuses appear.
SELECT *
FROM report_detailed
ORDER BY (return_date IS NOT NULL), rental_id
LIMIT 10;


-- ---------------------------------------------------------------------
-- 3. Completeness
--
-- Every rental is extracted, and nothing else is.
-- ---------------------------------------------------------------------

-- The table holds as many rows as there are rentals.
SELECT
    'One row per rental' AS test_case,
    (SELECT COUNT(*) FROM rental) AS rentals,
    COUNT(*) AS rows_extracted,
    CASE
        WHEN COUNT(*) > 0 AND COUNT(*) = (SELECT COUNT(*) FROM rental) THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_detailed;


-- No rental is missing: every `rental_id` of `rental` is in the table.
SELECT
    'No rental missing' AS test_case,
    COUNT(*) AS missing_rentals,
    CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END AS result

FROM rental AS r
WHERE NOT EXISTS (
    SELECT 1
    FROM report_detailed AS d
    WHERE d.rental_id = r.rental_id
);


-- No row is extra: every `rental_id` of the table is a rental.
SELECT
    'No extra row' AS test_case,
    COUNT(*) AS extra_rows,
    CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END AS result

FROM report_detailed AS d
WHERE NOT EXISTS (
    SELECT 1
    FROM rental AS r
    WHERE r.rental_id = d.rental_id
);


-- ---------------------------------------------------------------------
-- 4. Accuracy
--
-- Each extracted row is looked up in the source tables by its
-- `rental_id`, and each field read as is is compared with the column it
-- was read from (see 'Field Sources' in `README.md`). `LEFT JOIN` makes
-- a row with no source count as a failure instead of being skipped.
-- `IS DISTINCT FROM` treats two `NULL` values as equal, so an
-- outstanding rental passes only if its `return_date` is `NULL` on both
-- sides.
-- ---------------------------------------------------------------------

SELECT
    v.field AS test_case,
    v.source_column,
    COUNT(*) AS rows_checked,
    COUNT(*) FILTER (WHERE v.mismatch) AS failures,
    CASE
        WHEN COUNT(*) > 0 AND COUNT(*) FILTER (WHERE v.mismatch) = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_detailed AS d
    LEFT JOIN rental AS r
        ON r.rental_id = d.rental_id
    LEFT JOIN inventory AS i
        ON i.inventory_id = r.inventory_id
    LEFT JOIN film AS f
        ON f.film_id = i.film_id
    LEFT JOIN film_category AS fc
        ON fc.film_id = i.film_id
    LEFT JOIN category AS cat
        ON cat.category_id = fc.category_id
    LEFT JOIN customer AS c
        ON c.customer_id = r.customer_id
    LEFT JOIN address AS a
        ON a.address_id = c.address_id
    LEFT JOIN city AS ci
        ON ci.city_id = a.city_id
    CROSS JOIN LATERAL (
        VALUES
            (1,  'rental_id',     'rental.rental_id',     r.rental_id IS NULL),
            (2,  'rental_date',   'rental.rental_date',   d.rental_date IS DISTINCT FROM r.rental_date),
            (3,  'return_date',   'rental.return_date',   d.return_date IS DISTINCT FROM r.return_date),
            (5,  'city_id',       'city.city_id',         d.city_id IS DISTINCT FROM ci.city_id),
            (6,  'city',          'city.city',            d.city IS DISTINCT FROM ci.city),
            (7,  'category_id',   'category.category_id', d.category_id IS DISTINCT FROM cat.category_id),
            (8,  'category_name', 'category.name',        d.category_name IS DISTINCT FROM cat.name),
            (9,  'film_title',    'film.title',           d.film_title IS DISTINCT FROM f.title),
            (10, 'customer_id',   'rental.customer_id',   d.customer_id IS DISTINCT FROM r.customer_id),
            (12, 'store_id',      'inventory.store_id',   d.store_id IS DISTINCT FROM i.store_id)
    ) AS v (position, field, source_column, mismatch)

GROUP BY v.position, v.field, v.source_column
ORDER BY v.position;


-- ---------------------------------------------------------------------
-- 5. Transformations
--
-- The two transformed fields are compared with the transformation
-- functions applied to the source columns of the same rental. A row
-- with no source rental counts as a failure.
-- ---------------------------------------------------------------------

SELECT
    v.field AS test_case,
    v.transformation,
    COUNT(*) AS rows_checked,
    COUNT(*) FILTER (WHERE v.mismatch) AS failures,
    CASE
        WHEN COUNT(*) > 0 AND COUNT(*) FILTER (WHERE v.mismatch) = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_detailed AS d
    LEFT JOIN rental AS r
        ON r.rental_id = d.rental_id
    LEFT JOIN customer AS c
        ON c.customer_id = r.customer_id
    CROSS JOIN LATERAL (
        VALUES
            (4,  'rental_status', 'fn_rental_status(rental.return_date)',
                r.rental_id IS NULL
                    OR d.rental_status IS DISTINCT FROM fn_rental_status(r.return_date)),
            (11, 'customer_name', 'fn_customer_name(customer.first_name, customer.last_name)',
                c.customer_id IS NULL
                    OR d.customer_name IS DISTINCT FROM fn_customer_name(c.first_name, c.last_name))
    ) AS v (position, field, transformation, mismatch)

GROUP BY v.position, v.field, v.transformation
ORDER BY v.position;


-- Both statuses are extracted, as many times as they occur in the
-- source: a rental is `Outstanding` exactly when its copy has not been
-- returned. Both counts must be above zero, so both branches of
-- `fn_rental_status` are exercised by real data.
SELECT
    'Statuses reconcile with rental.return_date' AS test_case,
    d.outstanding_rows,
    s.unreturned_rentals,
    d.returned_rows,
    s.returned_rentals,
    CASE
        WHEN d.outstanding_rows = s.unreturned_rentals
            AND d.returned_rows = s.returned_rentals
            AND s.unreturned_rentals > 0
            AND s.returned_rentals > 0
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    SELECT
        COUNT(*) FILTER (WHERE rental_status = 'Outstanding') AS outstanding_rows,
        COUNT(*) FILTER (WHERE rental_status = 'Returned') AS returned_rows
    FROM report_detailed
) AS d
    CROSS JOIN (
        SELECT
            COUNT(*) FILTER (WHERE return_date IS NULL) AS unreturned_rentals,
            COUNT(*) FILTER (WHERE return_date IS NOT NULL) AS returned_rentals
        FROM rental
    ) AS s;


-- ---------------------------------------------------------------------
-- 6. Report readiness
--
-- The summary table counts the extracted rows per `city_id` and
-- `category_id`. Those counts are compared with the same counts taken
-- straight from the source tables, along a shorter path that skips
-- `film`, `city` and `category`, which only supply names. A `FULL JOIN`
-- makes a group found on one side only count as a mismatch. Two cities
-- that share a name are compared separately, by `city_id`.
-- ---------------------------------------------------------------------

WITH extracted AS (
    SELECT
        city_id,
        category_id,
        COUNT(*) AS rentals

    FROM report_detailed

    GROUP BY city_id, category_id
),

expected AS (
    SELECT
        a.city_id::integer AS city_id,
        fc.category_id::integer AS category_id,
        COUNT(*) AS rentals

    FROM rental AS r
        INNER JOIN inventory AS i
            ON i.inventory_id = r.inventory_id
        INNER JOIN film_category AS fc
            ON fc.film_id = i.film_id
        INNER JOIN customer AS c
            ON c.customer_id = r.customer_id
        INNER JOIN address AS a
            ON a.address_id = c.address_id

    GROUP BY a.city_id, fc.category_id
),

pair AS (
    SELECT
        COALESCE(e.city_id, x.city_id) AS city_id,
        COALESCE(e.category_id, x.category_id) AS category_id,
        COALESCE(e.rentals, 0) AS extracted_rentals,
        COALESCE(x.rentals, 0) AS expected_rentals

    FROM extracted AS e
        FULL JOIN expected AS x
            ON x.city_id = e.city_id
            AND x.category_id = e.category_id
),

grouping_check AS (
    SELECT
        1 AS n,
        'Rentals per city_id reconcile' AS test_case,
        COUNT(*) AS groups_checked,
        COUNT(*) FILTER (WHERE g.extracted_rentals <> g.expected_rentals) AS mismatches
    FROM (
        SELECT
            city_id,
            SUM(extracted_rentals) AS extracted_rentals,
            SUM(expected_rentals) AS expected_rentals
        FROM pair
        GROUP BY city_id
    ) AS g

    UNION ALL
    SELECT
        2,
        'Rentals per category_id reconcile',
        COUNT(*),
        COUNT(*) FILTER (WHERE g.extracted_rentals <> g.expected_rentals)
    FROM (
        SELECT
            category_id,
            SUM(extracted_rentals) AS extracted_rentals,
            SUM(expected_rentals) AS expected_rentals
        FROM pair
        GROUP BY category_id
    ) AS g

    UNION ALL
    SELECT
        3,
        'Rentals per city_id and category_id reconcile',
        COUNT(*),
        COUNT(*) FILTER (WHERE extracted_rentals <> expected_rentals)
    FROM pair
)

SELECT
    test_case,
    groups_checked,
    mismatches,
    CASE WHEN groups_checked > 0 AND mismatches = 0 THEN 'PASS' ELSE 'FAIL' END AS result

FROM grouping_check

ORDER BY n;


-- A preview of the answer to the business question, computed from the
-- extracted rows alone: the leading category of the ten busiest cities.
SELECT
    city_id,
    city,
    category_id,
    category_name,
    rental_count,
    city_rental_total

FROM (
    SELECT
        city_id,
        city,
        category_id,
        category_name,
        COUNT(*) AS rental_count,
        SUM(COUNT(*)) OVER (PARTITION BY city_id) AS city_rental_total,
        DENSE_RANK() OVER (PARTITION BY city_id ORDER BY COUNT(*) DESC) AS category_rank

    FROM report_detailed

    GROUP BY city_id, city, category_id, category_name
) AS s

WHERE category_rank = 1

ORDER BY city_rental_total DESC, city_id, category_id

LIMIT 10;


-- Undo everything: the extracted rows and the original rows of the
-- table.
ROLLBACK;


-- The table is exactly as it was before the test. This also proves that
-- `extract-raw-data.sql` has no `COMMIT` of its own, which would have
-- kept the extracted rows past the `ROLLBACK`.
SELECT
    'Database left unchanged' AS test_case,
    :rows_before AS rows_before,
    COUNT(*) AS rows_after,
    CASE
        WHEN md5(COALESCE(STRING_AGG(d::text, ',' ORDER BY d.rental_id), '')) = :'checksum_before'
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_detailed AS d;
