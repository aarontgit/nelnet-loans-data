SET @@location = 'us-central1';

CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.to_text`(x STRING) RETURNS STRING
OPTIONS (description = 'Trim whitespace; empty -> NULL')
AS (NULLIF(TRIM(x), ''));

CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.to_num`(x STRING) RETURNS NUMERIC
OPTIONS (description = 'Text -> NUMERIC (exact decimal, right for money and rates); invalid -> NULL')
AS (SAFE_CAST(NULLIF(TRIM(x), '') AS NUMERIC));

CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.to_int`(x STRING) RETURNS INT64
OPTIONS (description = 'Whole numbers written as floats by pandas (720.0) -> 720; non-whole or invalid -> NULL')
AS (
  IF(SAFE_CAST(NULLIF(TRIM(x), '') AS NUMERIC) = TRUNC(SAFE_CAST(NULLIF(TRIM(x), '') AS NUMERIC)),
     SAFE_CAST(SAFE_CAST(NULLIF(TRIM(x), '') AS NUMERIC) AS INT64),
     NULL)
);

CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.to_month`(x STRING) RETURNS DATE
OPTIONS (description = 'Mon-YYYY (Aug-2017) -> first day of that month')
AS (SAFE.PARSE_DATE('%b-%Y', NULLIF(TRIM(x), '')));

CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.to_bool`(x STRING) RETURNS BOOL
OPTIONS (description = 'true/false (also y/n) -> BOOL')
AS (CASE LOWER(NULLIF(TRIM(x), '')) WHEN 'true' THEN TRUE WHEN 'y' THEN TRUE
                                   WHEN 'false' THEN FALSE WHEN 'n' THEN FALSE END);

CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.to_date_flex`(x STRING) RETURNS DATE
OPTIONS (description = 'Payment dates at MONTH grain (data dictionary: "Last month payment was received"). Accepts Mon-YYYY (Dec 2018 file) and YYYY-MM-DD[ HH:MM:SS] (part of Jan 2019 file); day-level values are truncated to the 1st of the month so precision is consistent across deliveries.')
AS (
  DATE_TRUNC(
    COALESCE(
      SAFE.PARSE_DATE('%b-%Y', NULLIF(TRIM(x), '')),
      DATE(SAFE.PARSE_TIMESTAMP('%Y-%m-%d %H:%M:%S', NULLIF(TRIM(x), ''))),
      SAFE.PARSE_DATE('%Y-%m-%d', NULLIF(TRIM(x), ''))
    ),
    MONTH)
);
