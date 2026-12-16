SET @@location = 'us-central1';

-- Loan-level data-quality findings: business-rule warnings that do NOT block the load.
-- Re-running a report date replaces its findings.
CREATE TABLE IF NOT EXISTS `gcp-cert-practice5568.loans_audit.dq_findings` (
  report_date  DATE      NOT NULL OPTIONS (description = 'Report date of the file that triggered the finding'),
  source_file  STRING,
  rule_id      STRING    NOT NULL OPTIONS (description = 'Which business rule fired'),
  severity     STRING    NOT NULL OPTIONS (description = 'WARN = needs follow-up with the data owner; INFO = notable but plausible'),
  loan_id      INT64     NOT NULL,
  field_name   STRING,
  old_value    STRING,
  new_value    STRING,
  found_at     TIMESTAMP NOT NULL
)
PARTITION BY report_date
CLUSTER BY rule_id, loan_id
OPTIONS (description = 'Business-rule data-quality findings per loan. Warnings only: the data is loaded as delivered and flagged here.');
