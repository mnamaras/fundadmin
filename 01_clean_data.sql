-- Run first before 02_analysis.sql
-- Load the raw files
CREATE OR REPLACE TABLE filingfirm AS
SELECT *
FROM 'filing-firm.csv';

CREATE OR REPLACE TABLE fundfiling AS
SELECT *
FROM read_csv('fund-filing.csv',
    encoding = 'latin-1',
    header = true,
    delim = ',',
    quote = '"',
    escape = '"',
    strict_mode = false,
    all_varchar = true
);

CREATE OR REPLACE TABLE adminfund AS
SELECT *
FROM read_csv('admin-fund.csv',
    encoding = 'latin-1',
    header = true,
    delim = ',',
    quote = '"',
    escape = '"',
    strict_mode = false,
    all_varchar = true
);

SELECT 'filingfirm' AS table_name, COUNT(*) AS n FROM filingfirm
UNION ALL
SELECT 'fundfiling', COUNT(*) FROM fundfiling
UNION ALL
SELECT 'adminfund', COUNT(*) FROM adminfund;

SELECT
    COUNT(*) FILTER (WHERE "DateSubmitted" IS NULL) AS missing_dates,
    COUNT(*) FILTER (WHERE "1E1" IS NULL) AS missing_firm_ids
FROM filingfirm;

-- Keep each firm's last filing per year
CREATE OR REPLACE TABLE firm_year AS
WITH dated AS (
    SELECT
        CAST("FilingID" AS BIGINT) AS filing_id,
        "1E1"           AS firm_id,
        "1A"            AS firm_name,
        "DateSubmitted" AS filed_at
    FROM filingfirm
),
ranked AS (
    SELECT *,
        year(filed_at) AS filing_year,
        ROW_NUMBER() OVER (
            PARTITION BY firm_id, year(filed_at)
            ORDER BY filed_at DESC, filing_id DESC
        ) AS rn
    FROM dated
)
SELECT * EXCLUDE (rn)
FROM ranked
WHERE rn = 1;

SELECT firm_id, filing_year, COUNT(*) AS n
FROM firm_year
GROUP BY firm_id, filing_year
HAVING COUNT(*) > 1;

SELECT filing_year, COUNT(*) AS firms
FROM firm_year
GROUP BY filing_year
ORDER BY filing_year;

-- Export names to clean in KNIME
COPY (
    SELECT "Name of Administrator" AS raw_name, COUNT(*) AS n
    FROM adminfund
    WHERE "Name of Administrator" IS NOT NULL
    GROUP BY raw_name
    ORDER BY n DESC
) TO 'admin_names_raw.csv' (HEADER);

-- Apply the cleaned names
CREATE OR REPLACE TABLE cleannames_v2 AS
SELECT *
FROM read_csv('admin_names_final.csv');

CREATE OR REPLACE TABLE adminfund_clean_v2 AS
SELECT
    t1.*,
    COALESCE(t2.final_name, t1."Name of Administrator") AS Clean_Admin_Name
FROM adminfund AS t1
LEFT JOIN cleannames_v2 AS t2
    ON t1."Name of Administrator" = t2.raw_name;

-- One row per fund, per firm, per year
CREATE OR REPLACE TABLE adminfund_grouped_v2 AS
SELECT
    "FilingID",
    "ReferenceID",
    COUNT(DISTINCT Clean_Admin_Name) AS n_admins,
    string_agg(DISTINCT Clean_Admin_Name, ' | ' ORDER BY Clean_Admin_Name) AS admin_list
FROM adminfund_clean_v2
GROUP BY "FilingID", "ReferenceID";

CREATE OR REPLACE TABLE fund_year_v2 AS
SELECT
    fy.firm_id,
    fy.firm_name,
    fy.filing_year,
    fy.filing_id,
    f."Fund ID",
    f."ReferenceID",
    COALESCE(a.n_admins, 0) AS n_admins,
    a.admin_list
FROM firm_year AS fy
JOIN fundfiling AS f
    ON fy.filing_id = CAST(f."FilingID" AS BIGINT)
LEFT JOIN adminfund_grouped_v2 AS a
    ON  f."FilingID" = a."FilingID"
    AND f."ReferenceID" = a."ReferenceID";

SELECT
    f."Administrator",
    CASE WHEN fy.n_admins = 0 THEN 'none found' ELSE 'found' END AS join_result,
    COUNT(*) AS funds
FROM fund_year_v2 AS fy
JOIN fundfiling AS f
    ON  fy.filing_id = CAST(f."FilingID" AS BIGINT)
    AND fy."ReferenceID" = f."ReferenceID"
GROUP BY 1, 2
ORDER BY 1, 2;

WITH pairs AS (
    SELECT
        "Fund ID",
        filing_year,
        COUNT(*) AS n_rows,
        COUNT(DISTINCT firm_id) AS n_firms,
        COUNT(DISTINCT COALESCE(admin_list, 'NONE')) AS n_lists
    FROM fund_year_v2
    WHERE "Fund ID" IS NOT NULL
    GROUP BY "Fund ID", filing_year
)
SELECT
    COUNT(*) AS fund_years,
    COUNT(*) FILTER (WHERE n_rows > 1) AS duplicated,
    COUNT(*) FILTER (WHERE n_rows > 1 AND n_firms = 1) AS same_firm_twice,
    COUNT(*) FILTER (WHERE n_rows > 1 AND n_lists > 1) AS admins_disagree
FROM pairs;

-- Compare each fund's administrator with the next year
CREATE OR REPLACE TABLE fund_change_v2 AS
WITH next_up AS (
    SELECT *,
        LEAD(filing_year) OVER w AS next_year,
        LEAD(admin_list)  OVER w AS next_admins,
        LEAD(n_admins)    OVER w AS next_n
    FROM fund_year_v2
    WHERE "Fund ID" IS NOT NULL
    WINDOW w AS (PARTITION BY firm_id, "Fund ID" ORDER BY filing_year)
)
SELECT *,
    CASE
        WHEN filing_year = (SELECT MAX(filing_year) FROM fund_year_v2) THEN 'final year'
        WHEN next_year IS NULL           THEN 'disappeared'
        WHEN next_year > filing_year + 1 THEN 'gap'
        WHEN n_admins = 0 AND next_n = 0 THEN 'still none'
        WHEN n_admins = 0                THEN 'hired'
        WHEN next_n = 0                  THEN 'stopped using'
        WHEN admin_list = next_admins    THEN 'same'
        WHEN list_has_all(string_split(next_admins, ' | '),
                          string_split(admin_list, ' | ')) THEN 'added'
        WHEN list_has_all(string_split(admin_list, ' | '),
                          string_split(next_admins, ' | ')) THEN 'dropped'
        ELSE 'switched'
    END AS outcome
FROM next_up;

SELECT admin_list, next_admins,
       COUNT(*) AS funds,
       COUNT(DISTINCT firm_id) AS firms
FROM fund_change_v2
WHERE outcome = 'switched'
GROUP BY ALL
ORDER BY firms DESC;

-- Separate mergers from real switches
CREATE OR REPLACE TABLE mergers AS
SELECT *
FROM read_csv('admin_mergers.csv', header = true);

CREATE OR REPLACE TABLE fund_change_v3 AS
SELECT
    c.*,
    CASE
        WHEN c.outcome = 'switched' AND m.old_name IS NOT NULL THEN 'merger'
        WHEN c.outcome = 'switched' THEN 'real switch'
        ELSE c.outcome
    END AS outcome_final
FROM fund_change_v2 AS c
LEFT JOIN mergers AS m
    ON  c.admin_list  = m.old_name
    AND c.next_admins = m.new_name
    AND m.category = 'confirmed merger'
    AND (m.deal_year IS NULL OR c.next_year >= m.deal_year);

SELECT outcome_final, COUNT(*) AS n
FROM fund_change_v3
GROUP BY outcome_final
ORDER BY n DESC;