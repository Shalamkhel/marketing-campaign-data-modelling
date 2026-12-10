-- ============================================================================
-- DATA SCHOOL NEW YORK | DSNY14 | FRIDAY PROJECT
-- Client: Chin & Beards Suds Co. (CBSC)
-- Authors: Tanvi Chettiyar and Hewad Khan Shalamkhel
-- Purpose: Prepare marketing data for campaigns associated with Coconut products
-- Database: CBSC | Schema: CHIN_AND_BEARDS | Dialect: Snowflake SQL
-- ============================================================================
-- Execution guide:
--   Sections 1-3: Read-only source exploration and data quality investigation.
--   Section 4:    Create and refresh the two project tables in order.
--   Section 5:    Validate the resulting model after each refresh.
--   Section 6:    Optional descriptive analysis (stretch goal).
--   Section 7:    Access the final table for client handover.
-- WARNING: Section 4 truncates the two project tables before reloading them.
-- It does not modify the original source tables. Run with appropriate permissions.
-- A failed insert after truncation can leave a table empty; check refresh results.
-- ============================================================================

USE DATABASE CBSC;
USE SCHEMA CHIN_AND_BEARDS;

-- ============================================================================
-- 1. SOURCE TABLE EXPLORATION
-- ============================================================================

SHOW TABLES;

-- Inspect the five potentially relevant source tables.
SELECT * FROM MARKETING;
SELECT * FROM MARKETING_FACT_TABLE;
SELECT * FROM PROMOTIONS;
SELECT * FROM RECURRING_PROMOTIONS;
SELECT * FROM PRODUCT_DIMENSION;

-- Inspect column definitions and the source Marketing table DDL.
DESCRIBE TABLE MARKETING;
DESCRIBE TABLE PROMOTIONS;
DESCRIBE TABLE RECURRING_PROMOTIONS;
DESCRIBE TABLE PRODUCT_DIMENSION;

SELECT GET_DDL('TABLE', 'MARKETING');

-- ============================================================================
-- 2. GRAIN AND CARDINALITY
-- ============================================================================
-- Compare total rows, non-null keys and distinct keys to investigate uniqueness.
-- These checks alone do not establish referential integrity between tables.

-- 2.1 Marketing: investigate post-level grain.
SELECT
    COUNT(*) AS total_rows,
    COUNT(post_id) AS non_null_ids,
    COUNT(DISTINCT post_id) AS unique_ids
FROM MARKETING;

-- 2.2 Marketing and Promotions: investigate campaign ID uniqueness.
-- Added the Marketing campaign ID check to match the Promotions check.
SELECT
    COUNT(*) AS total_rows,
    COUNT(marketing_campaign_id) AS non_null_ids,
    COUNT(DISTINCT marketing_campaign_id) AS unique_ids
FROM MARKETING;

SELECT
    COUNT(*) AS total_rows,
    COUNT(marketing_campaign_id) AS non_null_ids,
    COUNT(DISTINCT marketing_campaign_id) AS unique_ids
FROM PROMOTIONS;

-- 2.3 Promotions and Product Dimension: investigate product ID uniqueness.
SELECT
    COUNT(*) AS total_rows,
    COUNT(product_id) AS non_null_ids,
    COUNT(DISTINCT product_id) AS unique_ids
FROM PROMOTIONS;

SELECT
    COUNT(*) AS total_rows,
    COUNT(product_id) AS non_null_ids,
    COUNT(DISTINCT product_id) AS unique_ids
FROM PRODUCT_DIMENSION;

-- 2.4 Recurring Promotions: investigate recurring campaign ID uniqueness.
SELECT
    COUNT(*) AS total_rows,
    COUNT(recurring_campaign_id) AS non_null_ids,
    COUNT(DISTINCT recurring_campaign_id) AS unique_ids
FROM RECURRING_PROMOTIONS;

-- ============================================================================
-- 3. PRODUCT, CAMPAIGN AND DATE EXPLORATION
-- ============================================================================

-- 3.1 Identify Coconut products.
SELECT *
FROM PRODUCT_DIMENSION
WHERE fragrance = 'Coconut';

-- 3.2 Inspect the reporting year derived from the source post date.
SELECT
    TO_DATE(date_time, 'DD/MM/YYYY') AS post_date,
    YEAR(TO_DATE(date_time, 'DD/MM/YYYY')) AS reporting_year
FROM MARKETING;

-- 3.3 Investigate a sample marketing campaign and its promotions.
-- Campaign 48 and the Coconut product ID range were used for exploration only.
-- These hardcoded IDs are not used in the final model.
SELECT
    TO_DATE(date_time, 'DD/MM/YYYY') AS post_date,
    *
FROM MARKETING
WHERE marketing_campaign_id = 48;

SELECT
    TO_DATE(end_date, 'DD/MM/YYYY') AS end_date_parsed,
    TO_DATE(start_date, 'DD/MM/YYYY') AS start_date_parsed,
    *
FROM PROMOTIONS
WHERE product_id BETWEEN 101091 AND 101120
    AND marketing_campaign_id = 48;

-- 3.4 Explore recurring promotions and their connection to promotions.
SELECT *
FROM RECURRING_PROMOTIONS
WHERE product_id BETWEEN 101091 AND 101120;

SELECT *
FROM PROMOTIONS AS p
LEFT JOIN RECURRING_PROMOTIONS AS rp
    ON rp.promotion_id = p.promotion_id
WHERE p.product_id BETWEEN 101091 AND 101120;

SELECT *
FROM PROMOTIONS
WHERE product_id BETWEEN 101091 AND 101120
    AND marketing_campaign_id IS NOT NULL;

-- ============================================================================
-- 4. BUILD AND REFRESH THE DATA MODEL
-- ============================================================================
-- The bridge has one row per qualifying marketing campaign.
-- The final table is intended to have one row per marketing post.
-- This avoids joining two many-side tables directly on campaign ID.
-- Reporting cutoff: 2109-12-31 (synthetic dataset; review for future periods).
-- The date filter is a lower bound, not an explicit end-of-year filter.

-- 4.1 Create destination tables if they do not already exist.
CREATE TABLE IF NOT EXISTS DSNY14_MARKETING_BRIDGE_TH (
    MARKETING_CAMPAIGN_ID VARCHAR(16777216) PRIMARY KEY,
    IS_RECURRING_PROMOTION BOOLEAN NOT NULL
);

CREATE TABLE IF NOT EXISTS DSNY14_MARKETING_JOINED_TH (
    DATE_TIME DATE,
    PAID_PROMOTION BOOLEAN,
    IS_RECURRING_PROMOTION BOOLEAN,
    PLATFORM VARCHAR(16777216),
    POST_ID VARCHAR(16777216),
    YEAR NUMBER(38,0),
    COMMENTS NUMBER(38,0),
    FOLLOWERS_GAINED NUMBER(38,0),
    LIKES NUMBER(38,0),
    MARKETING_CAMPAIGN_ID VARCHAR(16777216),
    MARKETING_COST NUMBER(38,1),
    PROMOTION_LENGTH NUMBER(38,0),
    ROW_COUNT NUMBER(38,0),
    SHARES NUMBER(38,0),
    TOTAL_ENGAGEMENT NUMBER(38,0)
);

-- 4.2 Refresh the campaign bridge.
-- Keep campaigns associated with eligible Coconut products.
-- BOOLOR_AGG flags campaigns with at least one qualifying recurring promotion.
-- Grouping by campaign ID preserves a single row per campaign.
TRUNCATE TABLE DSNY14_MARKETING_BRIDGE_TH;

INSERT INTO DSNY14_MARKETING_BRIDGE_TH (
    MARKETING_CAMPAIGN_ID,
    IS_RECURRING_PROMOTION
)
SELECT
    TO_VARCHAR(p.marketing_campaign_id) AS marketing_campaign_id,
    BOOLOR_AGG(p.recurring_campaign_id IS NOT NULL) AS is_recurring_promotion
FROM PROMOTIONS AS p
LEFT JOIN PRODUCT_DIMENSION AS pd
    ON p.product_id = pd.product_id
WHERE pd.fragrance = 'Coconut'
    AND p.marketing_campaign_id IS NOT NULL
    AND (
        TO_DATE(pd.discontinued, 'DD/MM/YYYY') > DATE '2109-12-31'
        OR pd.discontinued IS NULL
    )
GROUP BY p.marketing_campaign_id;

-- 4.3 Refresh the final marketing table.
-- The INNER JOIN retains posts associated with qualifying campaigns.
-- Derive YEAR from DATE_TIME, as agreed during requirements gathering.
-- This replaces M.YEAR in the original draft; validate after running.
-- Explicit target columns protect against accidental positional mismatches.
TRUNCATE TABLE DSNY14_MARKETING_JOINED_TH;

INSERT INTO DSNY14_MARKETING_JOINED_TH (
    DATE_TIME,
    PAID_PROMOTION,
    IS_RECURRING_PROMOTION,
    PLATFORM,
    POST_ID,
    YEAR,
    COMMENTS,
    FOLLOWERS_GAINED,
    LIKES,
    MARKETING_CAMPAIGN_ID,
    MARKETING_COST,
    PROMOTION_LENGTH,
    ROW_COUNT,
    SHARES,
    TOTAL_ENGAGEMENT
)
SELECT
    TO_DATE(m.date_time, 'DD/MM/YYYY') AS date_time,
    m.paid_promotion,
    b.is_recurring_promotion,
    m.platform,
    TO_VARCHAR(m.post_id) AS post_id,
    YEAR(TO_DATE(m.date_time, 'DD/MM/YYYY')) AS year,
    m.comments,
    m.followers_gained,
    m.likes,
    TO_VARCHAR(m.marketing_campaign_id) AS marketing_campaign_id,
    m.marketing_cost,
    m.promotion_length,
    m.row_count,
    m.shares,
    m.total_engagement
FROM MARKETING AS m
INNER JOIN DSNY14_MARKETING_BRIDGE_TH AS b
    ON TO_VARCHAR(m.marketing_campaign_id) = b.marketing_campaign_id
WHERE TO_DATE(m.date_time, 'DD/MM/YYYY') > DATE '2109-12-31';

-- ============================================================================
-- 5. DATA MODEL VALIDATION
-- ============================================================================

-- 5.1 Inspect the newly populated tables.
SELECT * FROM DSNY14_MARKETING_BRIDGE_TH;
SELECT * FROM DSNY14_MARKETING_JOINED_TH;

-- 5.2 Verify bridge grain (added validation check).
-- All three counts should match; standard Snowflake PKs are not enforced.
SELECT
    COUNT(*) AS total_rows,
    COUNT(marketing_campaign_id) AS non_null_ids,
    COUNT(DISTINCT marketing_campaign_id) AS unique_ids
FROM DSNY14_MARKETING_BRIDGE_TH;

-- 5.3 Verify final post-level grain.
-- Project's previously observed result: 95 rows, 95 non-null, 95 distinct IDs.
SELECT
    COUNT(*) AS total_rows,
    COUNT(post_id) AS non_null_ids,
    COUNT(DISTINCT post_id) AS unique_ids
FROM DSNY14_MARKETING_JOINED_TH;

-- 5.4 Check reporting year consistency (added validation check).
-- Expected: zero discrepancies after the YEAR correction.
SELECT COUNT(*) AS year_discrepancies
FROM DSNY14_MARKETING_JOINED_TH
WHERE year IS DISTINCT FROM YEAR(date_time);

-- 5.5 Inspect repeated follower values within campaigns and platforms.
-- Follower measure grain is not yet confirmed. Repeated values may be valid
-- or may represent a campaign-level measure repeated across multiple posts.
SELECT
    post_id,
    marketing_campaign_id,
    platform,
    followers_gained,
    total_engagement
FROM DSNY14_MARKETING_JOINED_TH
ORDER BY marketing_campaign_id, platform, post_id;

-- ============================================================================
-- 6. OPTIONAL ANALYSIS (STRETCH GOAL)
-- ============================================================================
-- Results are descriptive, not causal. SUM(followers_gained) is provisional
-- until the measure is confirmed to be additive at post level.
-- The recurring flag applies to the qualifying campaign, not individual posts.

-- 6.1 Count posts by platform.
SELECT
    platform,
    COUNT(post_id) AS post_number
FROM DSNY14_MARKETING_JOINED_TH
GROUP BY platform
ORDER BY platform;

-- 6.2 Compare average engagement and cost: paid versus organic.
SELECT
    paid_promotion,
    AVG(total_engagement) AS avg_engagement,
    AVG(marketing_cost) AS avg_cost
FROM DSNY14_MARKETING_JOINED_TH
GROUP BY paid_promotion
ORDER BY paid_promotion;

-- 6.3 Compare marketing performance by platform and promotion type.
SELECT
    platform,
    paid_promotion,
    COUNT(*) AS total_posts,
    ROUND(AVG(total_engagement), 2) AS avg_engagement,
    ROUND(AVG(marketing_cost), 2) AS avg_cost,
    ROUND(AVG(followers_gained), 2) AS avg_followers
FROM DSNY14_MARKETING_JOINED_TH
GROUP BY platform, paid_promotion
ORDER BY platform, paid_promotion;

-- 6.4 Compare recorded follower gains within each campaign.
-- Interpret totals only after confirming the follower measure grain.
SELECT
    marketing_campaign_id,
    paid_promotion,
    COUNT(*) AS total_posts,
    SUM(followers_gained) AS total_followers,
    AVG(followers_gained) AS avg_followers
FROM DSNY14_MARKETING_JOINED_TH
GROUP BY marketing_campaign_id, paid_promotion
ORDER BY marketing_campaign_id, paid_promotion;

-- 6.5 Compare total recorded follower gains by promotion type.
-- Preserve unknown promotion status instead of treating NULL as organic.
SELECT
    CASE
        WHEN paid_promotion = TRUE THEN 'Paid'
        WHEN paid_promotion = FALSE THEN 'Organic'
        ELSE 'Unknown'
    END AS promotion_type,
    SUM(followers_gained) AS total_followers_gained
FROM DSNY14_MARKETING_JOINED_TH
GROUP BY promotion_type
ORDER BY promotion_type;

-- ============================================================================
-- 7. CLIENT HANDOVER
-- ============================================================================
-- Connect Tableau or another analytical tool directly to the final table.
-- Scope: campaigns associated with eligible Coconut products; not exclusive
-- product-level attribution. Revisit the cutoff and follower measure grain
-- before extending the model or reporting total follower growth.

SELECT *
FROM CBSC.CHIN_AND_BEARDS.DSNY14_MARKETING_JOINED_TH;
