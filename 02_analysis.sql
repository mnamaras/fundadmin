-- Run after 01_clean_data.sql
-- Describe each firm in each year (feeders excluded from assets to avoid double counting)
CREATE OR REPLACE TABLE firm_features AS
WITH funds AS (
    SELECT
        fy.firm_id,
        fy.filing_year,
        TRY_CAST(regexp_replace(f."Gross Asset Value", '[$,% ]', '', 'g') AS DOUBLE) AS assets,
        TRY_CAST(regexp_replace(f."Owners", '[$,% ]', '', 'g') AS DOUBLE) AS owners,
        TRY_CAST(regexp_replace(f."%Owned Non-US", '[$,% ]', '', 'g') AS DOUBLE) AS pct_non_us,
        f."Feeder Fund" AS is_feeder,
        f."Fund Type" AS fund_type
    FROM firm_year AS fy
    JOIN fundfiling AS f
        ON fy.filing_id = CAST(f."FilingID" AS BIGINT)
    WHERE f."Administrator" IN ('Y', 'N')
),
admins AS (
    SELECT
        fy.firm_id,
        fy.filing_year,
        COUNT(DISTINCT a.Clean_Admin_Name) AS n_admins
    FROM firm_year AS fy
    JOIN adminfund_clean_v2 AS a
        ON fy.filing_id = TRY_CAST(a."FilingID" AS BIGINT)
    GROUP BY fy.firm_id, fy.filing_year
),
per_firm AS (
    SELECT
        firm_id,
        filing_year,
        SUM(assets) FILTER (WHERE is_feeder IS DISTINCT FROM 'Y') AS total_assets,
        COUNT(*) AS n_funds,
        COUNT(*) FILTER (WHERE is_feeder = 'Y') AS n_feeders,
        SUM(owners) AS total_owners,
        AVG(pct_non_us) AS avg_pct_non_us,
        COUNT(DISTINCT fund_type) AS n_fund_types
    FROM funds
    GROUP BY firm_id, filing_year
)
SELECT p.*, COALESCE(a.n_admins, 0) AS n_admins
FROM per_firm AS p
LEFT JOIN admins AS a
    ON  p.firm_id = a.firm_id
    AND p.filing_year = a.filing_year;

-- Keep funds that could have switched
CREATE OR REPLACE TABLE analysis AS
SELECT
    b.*,
    a.* EXCLUDE (firm_id, filing_year, n_admins),
    a.n_admins AS firm_n_admins
FROM firm_features AS a
JOIN fund_change_v3 AS b
    ON  a.filing_year = b.filing_year
    AND a.firm_id = b.firm_id;

CREATE OR REPLACE TABLE analysis_change AS
SELECT
    *,
    CASE WHEN outcome_final = 'real switch' THEN 1 ELSE 0 END AS switched
FROM analysis
WHERE outcome_final IN ('real switch', 'same', 'added', 'dropped', 'stopped using');

SELECT
    COUNT(*)      AS funds,
    SUM(switched) AS real_switches,
    AVG(switched) AS switch_rate
FROM analysis_change;

-- Switch rate by number of funds
ALTER TABLE analysis_change
ADD COLUMN IF NOT EXISTS fund_grouping VARCHAR;

UPDATE analysis_change
SET fund_grouping =
    CASE
        WHEN n_funds = 1   THEN 'a) 1'
        WHEN n_funds <= 3  THEN 'b) 2-3'
        WHEN n_funds <= 10 THEN 'c) 4-10'
        ELSE 'd) 11+'
    END;

SELECT
    fund_grouping,
    ROUND(100 * AVG(switched), 2) AS switch_rate_pct,
    COUNT(*)                      AS funds,
    COUNT(DISTINCT firm_id)       AS firms
FROM analysis_change
GROUP BY fund_grouping
ORDER BY fund_grouping;

CREATE OR REPLACE TABLE firm_rates AS
SELECT
    firm_id,
    filing_year,
    fund_grouping,
    AVG(switched) AS firm_switch_rate
FROM analysis_change
GROUP BY firm_id, filing_year, fund_grouping;

SELECT
    fund_grouping,
    ROUND(100 * AVG(firm_switch_rate), 2) AS avg_firm_rate_pct,
    COUNT(*)                              AS firm_years,
    COUNT(DISTINCT firm_id)               AS firms
FROM firm_rates
GROUP BY fund_grouping
ORDER BY fund_grouping;

-- Switch rate by firm size
CREATE OR REPLACE TABLE firm_size AS
SELECT
    r.firm_id,
    r.filing_year,
    r.firm_switch_rate,
    s.total_assets
FROM firm_rates AS r
JOIN firm_features AS s
    ON  r.firm_id = s.firm_id
    AND r.filing_year = s.filing_year
WHERE s.total_assets IS NOT NULL;

CREATE OR REPLACE TABLE firm_size_groups AS
SELECT
    *,
    NTILE(5) OVER (
        PARTITION BY filing_year
        ORDER BY total_assets
    ) AS size_group
FROM firm_size;

SELECT
    size_group,
    ROUND(100 * AVG(firm_switch_rate), 2)      AS avg_firm_rate_pct,
    COUNT(*)                                   AS firm_years,
    COUNT(DISTINCT firm_id)                    AS firms,
    ROUND(MEDIAN(total_assets) / 1000000, 1)   AS median_assets_millions
FROM firm_size_groups
GROUP BY size_group
ORDER BY size_group;

-- Switch rate by growth
CREATE OR REPLACE TABLE firm_growth AS
SELECT
    firm_id,
    filing_year,
    n_funds,
    LAG(n_funds)     OVER (PARTITION BY firm_id ORDER BY filing_year) AS last_n_funds,
    LAG(filing_year) OVER (PARTITION BY firm_id ORDER BY filing_year) AS last_year
FROM firm_features;

CREATE OR REPLACE TABLE firm_growth_groups AS
SELECT
    *,
    n_funds - last_n_funds AS funds_added,
    CASE
        WHEN n_funds < last_n_funds      THEN 'a) shrank'
        WHEN n_funds = last_n_funds      THEN 'b) stayed the same'
        WHEN n_funds - last_n_funds <= 2 THEN 'c) added 1-2'
        ELSE 'd) added 3+'
    END AS growth_group
FROM firm_growth
WHERE last_year = filing_year - 1;

SELECT
    g.growth_group,
    ROUND(100 * AVG(r.firm_switch_rate), 2) AS avg_firm_rate_pct,
    COUNT(*)                                AS firm_years,
    COUNT(DISTINCT r.firm_id)               AS firms
FROM firm_rates AS r
JOIN firm_growth_groups AS g
    ON  r.firm_id = g.firm_id
    AND r.filing_year = g.filing_year
GROUP BY g.growth_group
ORDER BY g.growth_group;

-- Switch rate by growth and size
SELECT
    CASE WHEN s.size_group <= 3 THEN 'smaller' ELSE 'bigger' END         AS firm_size,
    CASE WHEN g.funds_added > 0 THEN 'added funds' ELSE 'did not add' END AS growth,
    ROUND(100 * AVG(s.firm_switch_rate), 2) AS avg_firm_rate_pct,
    COUNT(*)                                AS firm_years,
    COUNT(DISTINCT s.firm_id)               AS firms
FROM firm_size_groups AS s
JOIN firm_growth_groups AS g
    ON  s.firm_id = g.firm_id
    AND s.filing_year = g.filing_year
GROUP BY ALL
ORDER BY firm_size DESC, growth;

-- Export for model.py
CREATE OR REPLACE TABLE firm_model AS
SELECT
    s.firm_id,
    s.filing_year,
    s.firm_switch_rate,
    f.total_assets,
    f.n_funds,
    f.total_owners,
    f.n_feeders,
    f.n_fund_types,
    f.avg_pct_non_us,
    f.n_admins AS firm_n_admins,
    CASE WHEN g.funds_added > 0 THEN 1 ELSE 0 END AS grew,
    CASE WHEN g.funds_added < 0 THEN 1 ELSE 0 END AS shrank
FROM firm_size_groups AS s
JOIN firm_growth_groups AS g
    ON  s.firm_id = g.firm_id
    AND s.filing_year = g.filing_year
JOIN firm_features AS f
    ON  s.firm_id = f.firm_id
    AND s.filing_year = f.filing_year;

COPY firm_model TO 'firm_model.csv' (HEADER);