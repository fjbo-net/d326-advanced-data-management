-- © 2026 FJBO
--
-- Tests the summary table created by `create-summary-table.sql` (see
-- 'Summary Table' under 'Report Tables' in `README.md`):
--
--     report_summary    one row per city and film category
--
-- The script leaves the database unchanged. It has four parts:
--
--     1. Structure       Every field exists with the documented name,
--                        data type, length, precision and scale, and
--                        nullability, and no undocumented field exists.
--     2. Constraints     The primary key on the grain (`city_id`,
--                        `category_id`) and the six check constraints
--                        exist and cover the documented columns.
--     3. Behaviour       Valid rows are accepted and invalid rows
--                        (duplicate city and category, `rental_count` of
--                        `0`, a share above `100`, more distinct customers
--                        than rentals, `NULL` in a field, values longer
--                        than the field) are rejected.
--     4. Compatibility   The aggregation of the real data of the source
--                        tables is inserted into the table, and the
--                        derived measures reconcile with one another.
--
-- Parts 3 and 4 write to the table, so everything runs inside a
-- transaction that ends with `ROLLBACK`: nothing is kept, and any rows
-- the table already held are restored. The only objects created are a
-- helper function and a helper table in the session's temporary schema,
-- which disappear with the rollback.
--
-- Every check reports `PASS` or `FAIL` in the `result` column, so a
-- failure is visible without comparing values by eye.
--
-- Prerequisite: `create-transform-function.sql` and
-- `create-summary-table.sql` have been run (see `scripts\setup-db.bat`).
--
-- Usage:
--     psql -U postgres -d dvdrental -f test-summary-table.sql


BEGIN;


-- ---------------------------------------------------------------------
-- 1. Structure
--
-- Each documented field is compared with `information_schema.columns`.
-- `IS NOT DISTINCT FROM` is used instead of `=` so that two `NULL`
-- lengths (a field without a length) count as equal.
--
-- Precision and scale are only compared where the list states them, on
-- the `numeric(5,2)` share: PostgreSQL also reports a precision of 32
-- for every `integer`, which is a property of the type, not of the
-- table definition.
-- ---------------------------------------------------------------------

SELECT
    e.field AS test_case,
    e.data_type AS expected_type,
    a.data_type AS actual_type,
    e.max_length AS expected_length,
    a.character_maximum_length AS actual_length,
    e.num_precision AS expected_precision,
    CASE WHEN e.num_precision IS NOT NULL THEN a.numeric_precision END AS actual_precision,
    e.num_scale AS expected_scale,
    CASE WHEN e.num_scale IS NOT NULL THEN a.numeric_scale END AS actual_scale,
    e.nullable AS expected_nullable,
    a.is_nullable AS actual_nullable,
    CASE
        WHEN a.column_name IS NOT NULL
            AND a.data_type = e.data_type
            AND a.character_maximum_length IS NOT DISTINCT FROM e.max_length
            AND (e.num_precision IS NULL OR a.numeric_precision = e.num_precision)
            AND (e.num_scale IS NULL OR a.numeric_scale = e.num_scale)
            AND a.is_nullable = e.nullable
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    VALUES
        (1,  'city_id',               'integer',            NULL::integer, NULL::integer, NULL::integer, 'NO'),
        (2,  'city',                  'character varying',  50,            NULL,          NULL,          'NO'),
        (3,  'category_id',           'integer',            NULL,          NULL,          NULL,          'NO'),
        (4,  'category_name',         'character varying',  25,            NULL,          NULL,          'NO'),
        (5,  'rental_count',          'integer',            NULL,          NULL,          NULL,          'NO'),
        (6,  'category_rank',         'integer',            NULL,          NULL,          NULL,          'NO'),
        (7,  'city_rental_total',     'integer',            NULL,          NULL,          NULL,          'NO'),
        (8,  'share_of_city_rentals', 'numeric',            NULL,          5,             2,             'NO'),
        (9,  'distinct_customers',    'integer',            NULL,          NULL,          NULL,          'NO'),
        (10, 'outstanding_rentals',   'integer',            NULL,          NULL,          NULL,          'NO'),
        (11, 'latest_rental_date',    'date',               NULL,          NULL,          NULL,          'NO')
) AS e (position, field, data_type, max_length, num_precision, num_scale, nullable)
    LEFT JOIN information_schema.columns AS a
        ON a.table_schema = 'public'
        AND a.table_name = 'report_summary'
        AND a.column_name = e.field

ORDER BY e.position;


-- The table has exactly the documented fields, no more and no fewer.
SELECT
    'Table has exactly 11 fields' AS test_case,
    COUNT(*) AS actual_fields,
    CASE WHEN COUNT(*) = 11 THEN 'PASS' ELSE 'FAIL' END AS result

FROM information_schema.columns
WHERE table_schema = 'public'
    AND table_name = 'report_summary';


-- Every field is `NOT NULL`: a row exists only because at least one
-- rental produced it, so every aggregate has a value.
SELECT
    'No field is nullable' AS test_case,
    COALESCE(STRING_AGG(column_name, ', ' ORDER BY column_name), '(none)') AS nullable_fields,
    CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END AS result

FROM information_schema.columns
WHERE table_schema = 'public'
    AND table_name = 'report_summary'
    AND is_nullable = 'YES';


-- The table carries a business description (visible in `\d+`).
SELECT
    'Table has a COMMENT' AS test_case,
    obj_description(to_regclass('public.report_summary'), 'pg_class') AS description,
    CASE
        WHEN obj_description(to_regclass('public.report_summary'), 'pg_class') IS NOT NULL THEN 'PASS'
        ELSE 'FAIL'
    END AS result;


-- Every field carries a business description (visible in `\d+`).
SELECT
    'Every field has a COMMENT' AS test_case,
    COUNT(*) AS fields_checked,
    COUNT(*) FILTER (WHERE d.description IS NULL) AS failures,
    CASE
        WHEN COUNT(*) = 11 AND COUNT(*) FILTER (WHERE d.description IS NULL) = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM pg_attribute AS a
    LEFT JOIN pg_description AS d
        ON d.objoid = a.attrelid
        AND d.objsubid = a.attnum
WHERE a.attrelid = to_regclass('public.report_summary')
    AND a.attnum > 0
    AND NOT a.attisdropped;


-- ---------------------------------------------------------------------
-- 2. Constraints
-- ---------------------------------------------------------------------

-- The primary key is the grain: `city_id` and `category_id`, in that
-- order. City names are not unique, so `city` must not be part of it.
SELECT
    'Primary key pk_report_summary on (city_id, category_id)' AS test_case,
    k.columns AS actual_columns,
    CASE
        WHEN EXISTS (
                SELECT 1
                FROM information_schema.table_constraints AS t
                WHERE t.table_schema = 'public'
                    AND t.table_name = 'report_summary'
                    AND t.constraint_name = 'pk_report_summary'
                    AND t.constraint_type = 'PRIMARY KEY'
            )
            AND k.columns = 'city_id, category_id'
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    SELECT STRING_AGG(kcu.column_name, ', ' ORDER BY kcu.ordinal_position) AS columns
    FROM information_schema.key_column_usage AS kcu
    WHERE kcu.table_schema = 'public'
        AND kcu.table_name = 'report_summary'
        AND kcu.constraint_name = 'pk_report_summary'
) AS k;


-- Each check constraint of the data dictionary exists and refers to the
-- field whose domain it enforces. The bounds themselves are proven by
-- the rows that part 3 expects to be rejected.
SELECT
    e.constraint_name AS test_case,
    pg_get_constraintdef(c.oid) AS definition,
    CASE
        WHEN c.oid IS NOT NULL
            AND c.contype = 'c'
            AND pg_get_constraintdef(c.oid) LIKE '%' || e.field || '%'
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    VALUES
        (1, 'ck_report_summary_rental_count',          'rental_count'),
        (2, 'ck_report_summary_category_rank',         'category_rank'),
        (3, 'ck_report_summary_city_rental_total',     'city_rental_total'),
        (4, 'ck_report_summary_share_of_city_rentals', 'share_of_city_rentals'),
        (5, 'ck_report_summary_distinct_customers',    'distinct_customers'),
        (6, 'ck_report_summary_outstanding_rentals',   'outstanding_rentals')
) AS e (position, constraint_name, field)
    LEFT JOIN pg_constraint AS c
        ON c.conrelid = to_regclass('public.report_summary')
        AND c.conname = e.constraint_name

ORDER BY e.position;


-- No foreign keys: the table is a denormalized snapshot of the sources.
SELECT
    'No foreign keys to the source tables' AS test_case,
    COUNT(*) AS foreign_keys,
    CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END AS result

FROM pg_constraint
WHERE conrelid = to_regclass('public.report_summary')
    AND contype = 'f';


-- ---------------------------------------------------------------------
-- 3. Behaviour
--
-- `try_insert` inserts one row, given as JSON, and returns `OK` or the
-- SQLSTATE of the error. The error is caught so a rejected row is
-- reported instead of aborting the script, and only that insert is
-- undone. Rows with negative `city_id` and `category_id` cannot collide
-- with real data.
--
--     23505  unique_violation
--     23502  not_null_violation
--     23514  check_violation
--     22001  string_data_right_truncation
--     22003  numeric_value_out_of_range
--
-- The table is emptied first (and restored by the final `ROLLBACK`) so
-- the counts below only see the rows of this script.
-- ---------------------------------------------------------------------

CREATE FUNCTION pg_temp.try_insert(p_row jsonb)
RETURNS text
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO report_summary
    SELECT * FROM jsonb_populate_record(NULL::report_summary, p_row);

    RETURN 'OK';
EXCEPTION
    WHEN OTHERS THEN
        RETURN SQLSTATE;
END;
$$;

DELETE FROM report_summary;


-- A valid row, used as the base of every case.
CREATE TEMPORARY TABLE base_row ON COMMIT DROP AS
SELECT
    jsonb_build_object(
        'city_id',               -1,
        'city',                  'Lethbridge',
        'category_id',           -1,
        'category_name',         'Action',
        'rental_count',          42,
        'category_rank',         1,
        'city_rental_total',     181,
        'share_of_city_rentals', 23.20,
        'distinct_customers',    19,
        'outstanding_rentals',   3,
        'latest_rental_date',    '2005-08-23'
    ) AS r;


-- Valid rows are accepted. `LATERAL` runs each insert once, so the
-- reported `actual` is the outcome that `result` judges.
SELECT
    t.test_case,
    'OK' AS expected,
    x.actual,
    CASE WHEN x.actual = 'OK' THEN 'PASS' ELSE 'FAIL' END AS result

FROM (
    SELECT 'Valid row' AS test_case, 1 AS n, r AS new_row
    FROM base_row

    UNION ALL
    SELECT 'Same city, different category', 2,
        r || '{"category_id": -2, "category_name": "Comedy", "category_rank": 2}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Different city_id sharing the city name', 3,
        r || '{"city_id": -2}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Lower bounds: a single rental holding 100.00 of its city', 4,
        r || '{"city_id": -3, "rental_count": 1, "city_rental_total": 1, "share_of_city_rentals": 100.00, "distinct_customers": 1, "outstanding_rentals": 0}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Every rental outstanding (outstanding_rentals = rental_count)', 5,
        r || '{"city_id": -4, "outstanding_rentals": 42}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Share of 0.00', 6,
        r || '{"city_id": -5, "share_of_city_rentals": 0.00}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Maximum length values', 7,
        r || jsonb_build_object(
            'city_id', -6,
            'city', REPEAT('c', 50),
            'category_name', REPEAT('k', 25)
        )
    FROM base_row

    UNION ALL
    SELECT 'Share with three decimals (rounded on insert)', 8,
        r || '{"city_id": -7, "share_of_city_rentals": 33.333}'::jsonb
    FROM base_row
) AS t
    CROSS JOIN LATERAL (SELECT pg_temp.try_insert(t.new_row) AS actual) AS x

ORDER BY t.n;


-- A share is stored at the declared scale of two decimal places.
SELECT
    'Share 33.333 stored as 33.33' AS test_case,
    share_of_city_rentals AS stored_share,
    CASE WHEN share_of_city_rentals = 33.33 THEN 'PASS' ELSE 'FAIL' END AS result

FROM report_summary
WHERE city_id = -7
    AND category_id = -1;


-- Invalid rows are rejected with the expected error. Each case gets its
-- own `city_id`, so only the field under test can cause the rejection.
SELECT
    t.test_case,
    t.expected,
    x.actual,
    CASE WHEN x.actual = t.expected THEN 'PASS' ELSE 'FAIL' END AS result

FROM (
    SELECT 'Duplicate city and category' AS test_case, 1 AS n, '23505' AS expected,
        r AS new_row
    FROM base_row

    -- A row with no rentals cannot have customers either, so the
    -- counters that depend on `rental_count` are lowered with it.
    UNION ALL
    SELECT 'rental_count of 0', 2, '23514',
        r || '{"city_id": -101, "rental_count": 0, "distinct_customers": 0, "outstanding_rentals": 0}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'category_rank of 0', 3, '23514',
        r || '{"city_id": -102, "category_rank": 0}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'city_rental_total below rental_count', 4, '23514',
        r || '{"city_id": -103, "city_rental_total": 41}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Share above 100 (100.01)', 5, '23514',
        r || '{"city_id": -104, "share_of_city_rentals": 100.01}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Negative share (-0.01)', 6, '23514',
        r || '{"city_id": -105, "share_of_city_rentals": -0.01}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Share beyond numeric(5,2) (1000)', 7, '22003',
        r || '{"city_id": -106, "share_of_city_rentals": 1000}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'distinct_customers of 0', 8, '23514',
        r || '{"city_id": -107, "distinct_customers": 0}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'More distinct customers than rentals', 9, '23514',
        r || '{"city_id": -108, "distinct_customers": 43}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'Negative outstanding_rentals', 10, '23514',
        r || '{"city_id": -109, "outstanding_rentals": -1}'::jsonb
    FROM base_row

    UNION ALL
    SELECT 'More outstanding rentals than rentals', 11, '23514',
        r || '{"city_id": -110, "outstanding_rentals": 43}'::jsonb
    FROM base_row

    -- The `NULL` is applied last, so it also replaces the `city_id` of
    -- the case when `city_id` is the field under test.
    UNION ALL
    SELECT 'NULL ' || f.field, 20 + f.position, '23502',
        (r || jsonb_build_object('city_id', -200 - f.position))
            || jsonb_build_object(f.field, NULL::text)
    FROM base_row
        CROSS JOIN (
            VALUES
                (1,  'city_id'),
                (2,  'city'),
                (3,  'category_id'),
                (4,  'category_name'),
                (5,  'rental_count'),
                (6,  'category_rank'),
                (7,  'city_rental_total'),
                (8,  'share_of_city_rentals'),
                (9,  'distinct_customers'),
                (10, 'outstanding_rentals'),
                (11, 'latest_rental_date')
        ) AS f (position, field)

    UNION ALL
    SELECT 'city longer than 50', 40, '22001',
        r || jsonb_build_object('city_id', -300, 'city', REPEAT('c', 51))
    FROM base_row

    UNION ALL
    SELECT 'category_name longer than 25', 41, '22001',
        r || jsonb_build_object('city_id', -301, 'category_name', REPEAT('k', 26))
    FROM base_row
) AS t
    CROSS JOIN LATERAL (SELECT pg_temp.try_insert(t.new_row) AS actual) AS x

ORDER BY t.n;


-- Only the eight valid rows were kept, so every rejected row left no
-- trace behind.
SELECT
    'Rejected rows were not stored' AS test_case,
    COUNT(*) AS rows_in_table,
    CASE WHEN COUNT(*) = 8 THEN 'PASS' ELSE 'FAIL' END AS result

FROM report_summary;


-- ---------------------------------------------------------------------
-- 4. Compatibility
--
-- Inserts the aggregation of the real data, grouped by city and
-- category through the full JOIN path of the source tables, as the
-- report does. The source tables are read instead of `report_detailed`
-- because the grain needs `city_id` and `category_id`, which the
-- detailed table does not carry.
--
-- The aggregates are `bigint` in PostgreSQL, so each one is narrowed to
-- `integer` explicitly. The share is computed with the `numeric` literal
-- `100.0` so the division is not truncated to an integer.
--
-- The insert fails (and aborts the script) if any real value breaks a
-- type, `NOT NULL`, primary key or check constraint rule.
-- ---------------------------------------------------------------------

DELETE FROM report_summary;

WITH pair AS (
    SELECT
        ci.city_id,
        ci.city,
        cat.category_id,
        cat.name AS category_name,
        COUNT(r.rental_id) AS rental_count,
        COUNT(DISTINCT r.customer_id) AS distinct_customers,
        COUNT(*) FILTER (WHERE fn_rental_status(r.return_date) = 'Outstanding') AS outstanding_rentals,
        MAX(r.rental_date)::date AS latest_rental_date

    FROM rental AS r
        INNER JOIN inventory AS i
            ON i.inventory_id = r.inventory_id
        INNER JOIN film AS f
            ON f.film_id = i.film_id
        INNER JOIN film_category AS fc
            ON fc.film_id = f.film_id
        INNER JOIN category AS cat
            ON cat.category_id = fc.category_id
        INNER JOIN customer AS c
            ON c.customer_id = r.customer_id
        INNER JOIN address AS a
            ON a.address_id = c.address_id
        INNER JOIN city AS ci
            ON ci.city_id = a.city_id

    GROUP BY
        ci.city_id,
        ci.city,
        cat.category_id,
        cat.name
)
INSERT INTO report_summary (
    city_id,
    city,
    category_id,
    category_name,
    rental_count,
    category_rank,
    city_rental_total,
    share_of_city_rentals,
    distinct_customers,
    outstanding_rentals,
    latest_rental_date
)
SELECT
    p.city_id,
    p.city,
    p.category_id,
    p.category_name,
    p.rental_count::integer,
    (DENSE_RANK() OVER (PARTITION BY p.city_id ORDER BY p.rental_count DESC))::integer,
    (SUM(p.rental_count) OVER (PARTITION BY p.city_id))::integer,
    ROUND(100.0 * p.rental_count / SUM(p.rental_count) OVER (PARTITION BY p.city_id), 2),
    p.distinct_customers::integer,
    p.outstanding_rentals::integer,
    p.latest_rental_date

FROM pair AS p;


-- One row per city and category pair that has at least one rental.
SELECT
    'One row per city and category with rentals' AS test_case,
    (
        SELECT COUNT(*)
        FROM (
            SELECT DISTINCT a.city_id, fc.category_id
            FROM rental AS r
                INNER JOIN inventory AS i
                    ON i.inventory_id = r.inventory_id
                INNER JOIN film_category AS fc
                    ON fc.film_id = i.film_id
                INNER JOIN customer AS c
                    ON c.customer_id = r.customer_id
                INNER JOIN address AS a
                    ON a.address_id = c.address_id
        ) AS s
    ) AS expected_rows,
    COUNT(*) AS rows_inserted,
    CASE
        WHEN COUNT(*) > 0
            AND COUNT(*) = (
                SELECT COUNT(*)
                FROM (
                    SELECT DISTINCT a.city_id, fc.category_id
                    FROM rental AS r
                        INNER JOIN inventory AS i
                            ON i.inventory_id = r.inventory_id
                        INNER JOIN film_category AS fc
                            ON fc.film_id = i.film_id
                        INNER JOIN customer AS c
                            ON c.customer_id = r.customer_id
                        INNER JOIN address AS a
                            ON a.address_id = c.address_id
                ) AS s
            )
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_summary;


-- The grain is unique: no city and category pair appears twice.
SELECT
    'Grain (city_id, category_id) is unique' AS test_case,
    COUNT(*) AS rows_checked,
    COUNT(DISTINCT (city_id, category_id)) AS distinct_pairs,
    CASE
        WHEN COUNT(*) > 0 AND COUNT(*) = COUNT(DISTINCT (city_id, category_id)) THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_summary;


-- Every rental is counted once: none was lost or duplicated by a join.
SELECT
    'rental_count adds up to the number of rentals' AS test_case,
    (SELECT COUNT(*) FROM rental) AS rentals,
    SUM(rental_count) AS rentals_counted,
    CASE
        WHEN SUM(rental_count) > 0 AND SUM(rental_count) = (SELECT COUNT(*) FROM rental) THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_summary;


-- Every outstanding rental is counted once.
SELECT
    'outstanding_rentals adds up to the unreturned rentals' AS test_case,
    (SELECT COUNT(*) FROM rental WHERE return_date IS NULL) AS unreturned_rentals,
    SUM(outstanding_rentals) AS outstanding_counted,
    CASE
        WHEN SUM(outstanding_rentals) > 0
            AND SUM(outstanding_rentals) = (SELECT COUNT(*) FROM rental WHERE return_date IS NULL)
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_summary;


-- Cities sharing a name keep separate rows: there are as many cities in
-- the table as cities with rentals, both by identifier and by name.
SELECT
    'Cities sharing a name are not merged' AS test_case,
    COUNT(DISTINCT s.city_id) AS city_ids,
    COUNT(DISTINCT s.city) AS city_names,
    CASE
        WHEN COUNT(DISTINCT s.city_id) = src.city_ids
            AND COUNT(DISTINCT s.city) = src.city_names
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM report_summary AS s
    CROSS JOIN (
        SELECT
            COUNT(DISTINCT ci.city_id) AS city_ids,
            COUNT(DISTINCT ci.city) AS city_names
        FROM rental AS r
            INNER JOIN customer AS c
                ON c.customer_id = r.customer_id
            INNER JOIN address AS a
                ON a.address_id = c.address_id
            INNER JOIN city AS ci
                ON ci.city_id = a.city_id
    ) AS src

GROUP BY src.city_ids, src.city_names;


-- The per-city measures reconcile with `rental_count`: every row of a
-- city carries the same `city_rental_total`, it equals the sum of the
-- city's rental counts, and the city has a category ranked `1`.
SELECT
    'City totals and ranks reconcile with rental_count' AS test_case,
    COUNT(*) AS cities_checked,
    COUNT(*) FILTER (
        WHERE min_total <> max_total
            OR max_total <> sum_count
            OR top_rank <> 1
    ) AS failures,
    CASE
        WHEN COUNT(*) > 0
            AND COUNT(*) FILTER (
                WHERE min_total <> max_total
                    OR max_total <> sum_count
                    OR top_rank <> 1
            ) = 0
            THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    SELECT
        city_id,
        MIN(city_rental_total) AS min_total,
        MAX(city_rental_total) AS max_total,
        SUM(rental_count) AS sum_count,
        MIN(category_rank) AS top_rank
    FROM report_summary
    GROUP BY city_id
) AS c;


-- The shares of each city add up to approximately `100.00`. Each share
-- is rounded to two decimals, so it can be off by up to `0.005`; with at
-- most 16 categories in a city, the total can be off by up to `0.08`.
SELECT
    'Shares of each city add up to 100.00 (+/- 0.10)' AS test_case,
    COUNT(*) AS cities_checked,
    MAX(ABS(share_total - 100)) AS largest_deviation,
    CASE
        WHEN COUNT(*) > 0 AND MAX(ABS(share_total - 100)) <= 0.10 THEN 'PASS'
        ELSE 'FAIL'
    END AS result

FROM (
    SELECT city_id, SUM(share_of_city_rentals) AS share_total
    FROM report_summary
    GROUP BY city_id
) AS c;


-- A sample of the answer to the business question: the leading category
-- of the ten busiest cities.
SELECT *
FROM report_summary
WHERE category_rank = 1
ORDER BY city_rental_total DESC, city_id, category_id
LIMIT 10;


-- Undo everything: the inserted rows, the original rows of the table and
-- the helper objects.
ROLLBACK;
