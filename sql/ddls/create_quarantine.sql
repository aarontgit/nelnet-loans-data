SET @@location = 'us-central1';

-- Quarantine: rows that pass every structural check but contradict a firm business rule.
-- They are NOT applied to history (the loan keeps its previous version) and are held here with
-- the reason, until the source confirms or corrects them (then the file is re-delivered and re-run).
--
-- Policy:
--   rejected_rows    -> structurally unusable (bad key, duplicate, value doesn't fit its type)
--   quarantined_rows -> structurally valid, but provably contradictory (held back)
--   dq_findings      -> valid but unusual (published, flagged)
CREATE TABLE IF NOT EXISTS `gcp-cert-practice5568.loans_audit.quarantined_rows` (
  report_date           DATE      NOT NULL OPTIONS (description = 'Report date of the file the row came from'),
  source_file           STRING    NOT NULL,
  reason                STRING    NOT NULL OPTIONS (description = 'closed_loan_next_payment | closed_loan_status_reopened'),
  loan_id               INT64     NOT NULL,
  prior_status          STRING             OPTIONS (description = 'Status of the version in history before this file'),
  prior_version_from    DATE               OPTIONS (description = 'valid_from of that prior version'),
  incoming_status       STRING,
  incoming_next_pymnt_d DATE,
  incoming_record       STRING             OPTIONS (description = 'The typed incoming row as JSON (ZIP already masked)'),
  quarantined_at        TIMESTAMP NOT NULL
)
PARTITION BY report_date
CLUSTER BY reason, loan_id
OPTIONS (description = 'Structurally valid rows held back from history because they contradict a business rule (a closed loan receiving payment activity or reopening). Re-running a file replaces its rows.');

ALTER TABLE `gcp-cert-practice5568.loans_audit.load_log`
  ADD COLUMN IF NOT EXISTS rows_quarantined INT64
  OPTIONS (description = 'Rows held back in loans_audit.quarantined_rows');
