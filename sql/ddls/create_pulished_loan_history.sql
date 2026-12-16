SET @@location = 'us-central1';

CREATE TABLE IF NOT EXISTS `gcp-cert-practice5568.loans_published.loan_history`
PARTITION BY DATE_TRUNC(valid_from, MONTH)
CLUSTER BY loan_id, is_current
OPTIONS (description = 'SCD Type 2 loan history: one row per loan per version. valid_from = report date the version was first seen; valid_to = report date it was replaced (exclusive), 9999-12-31 while current.')
AS
SELECT
  s.* EXCEPT (report_month, source_file, row_hash),
  s.row_hash,
  s.report_month       AS valid_from,
  DATE '9999-12-31'    AS valid_to,
  TRUE                 AS is_current,
  s.source_file,
  CURRENT_TIMESTAMP()  AS loaded_at
FROM `gcp-cert-practice5568.loans_stg.loan_report` AS s
LIMIT 0;
