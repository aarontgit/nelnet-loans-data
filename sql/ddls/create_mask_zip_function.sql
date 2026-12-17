SET @@location = 'us-central1';

-- Privacy: the data dictionary specifies zip_code as "the first 3 numbers of the zip code" (e.g. 070xx).
-- The Jan 2019 file delivered 54,929 full 5-digit ZIP codes. Staging enforces the documented masking,
-- so full ZIP codes never reach staging, history, views or the mart. (Raw keeps the file as delivered;
-- in production, raw access is restricted and the column protected with policy tags / dynamic masking.)
CREATE OR REPLACE FUNCTION `gcp-cert-practice5568.loans_stg.mask_zip`(x STRING) RETURNS STRING
OPTIONS (description = 'Enforce 3-digit ZIP masking: 80202 or 80202-1234 -> 802xx; already-masked values (070xx) pass through; empty -> NULL')
AS (
  CASE
    WHEN REGEXP_CONTAINS(TRIM(x), r'^\d{5}(-\d{4})?$') THEN CONCAT(SUBSTR(TRIM(x), 1, 3), 'xx')
    ELSE NULLIF(TRIM(x), '')
  END
);
