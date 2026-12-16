SET @@location = 'us-central1';

CREATE TABLE IF NOT EXISTS `gcp-cert-practice5568.loans_audit.rejected_rows` (
  report_date  DATE      NOT NULL OPTIONS (description = 'Report date of the file the row came from'),
  source_file  STRING    NOT NULL,
  stage        STRING    NOT NULL OPTIONS (description = 'Pipeline step that rejected the row'),
  reason       STRING    NOT NULL OPTIONS (description = 'invalid_id | duplicate_id | type_mismatch'),
  loan_id      STRING             OPTIONS (description = 'id exactly as it appeared in the file'),
  raw_record   STRING             OPTIONS (description = 'The full raw row as JSON'),
  rejected_at  TIMESTAMP NOT NULL
)
PARTITION BY report_date
OPTIONS (description = 'Rows the pipeline refused, with the reason. Re-running a file replaces its rows.');

CREATE TABLE IF NOT EXISTS `gcp-cert-practice5568.loans_audit.load_log` (
  run_at          TIMESTAMP NOT NULL,
  report_date     DATE      NOT NULL,
  source_file     STRING,
  stage           STRING    NOT NULL OPTIONS (description = 'staging | history'),
  status          STRING    NOT NULL,
  rows_in         INT64,
  rows_out        INT64,
  rows_rejected   INT64,
  new_loans       INT64,
  changed_loans   INT64,
  unchanged_loans INT64,
  notes           STRING    OPTIONS (description = 'Data-quality warnings that did not stop the load')
)
PARTITION BY report_date
OPTIONS (description = 'One row per pipeline step per file: what came in, what went out, what was rejected.');
