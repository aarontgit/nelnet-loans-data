SET @@location = 'us-central1';

-- Kimball star schema for analytics, built as VIEWS on top of loans_published.loan_history.
-- History stays the system of record (audit, change tracking, DQ); the star is an additive
-- analytics layer: nothing is reloaded and nothing existing changes.
--
--   fct_loan_monthly_snapshot  (grain: one row per loan per report month)
--      ├── dim_loan    (SCD Type 2: one row per loan version -> loan terms + borrower at application)
--      ├── dim_status  (loan_status with business groupings defined once)
--      └── dim_date    (report months)
--
-- No borrower ID exists in the files (member_id is empty), so borrower attributes live on dim_loan.

CREATE SCHEMA IF NOT EXISTS `gcp-cert-practice5568.loans_mart`
  OPTIONS (location = 'us-central1', description = 'Star schema views for analytics, built on loans_published.loan_history');


-- dim_loan: SCD Type 2. Surrogate key per loan VERSION, so a fact row points at the
-- version that was true in that report month.
CREATE OR REPLACE VIEW `gcp-cert-practice5568.loans_mart.dim_loan`
OPTIONS (description = 'Loan dimension, SCD Type 2: one row per loan version. loan_version_key = surrogate key.')
AS
SELECT
  FARM_FINGERPRINT(FORMAT('%d|%t', loan_id, valid_from)) AS loan_version_key,
  loan_id,
  valid_from,
  valid_to,
  is_current,
  -- loan terms
  issue_d, term_months, int_rate, installment, grade, sub_grade,
  purpose, title, application_type, funded_amnt, funded_amnt_inv,
  disbursement_method, policy_code,
  -- borrower at application
  emp_title, emp_length, home_ownership, annual_inc, verification_status,
  addr_state, zip_code, dti, fico_range_low, fico_range_high, earliest_cr_line
FROM `gcp-cert-practice5568.loans_published.loan_history`;


-- dim_status: business meaning of each status, defined once instead of in every report.
CREATE OR REPLACE VIEW `gcp-cert-practice5568.loans_mart.dim_status`
OPTIONS (description = 'Loan status dimension with business groupings. Unknown = not in the Lending Club status list (e.g. Other in the Jan 2019 file).')
AS
SELECT
  FARM_FINGERPRINT(loan_status) AS status_key,
  loan_status,
  CASE
    WHEN loan_status = 'Current' THEN 'Performing'
    WHEN loan_status IN ('In Grace Period', 'Late (16-30 days)', 'Late (31-120 days)') THEN 'Delinquent'
    WHEN loan_status IN ('Default', 'Charged Off') THEN 'Defaulted'
    WHEN loan_status = 'Fully Paid' THEN 'Paid off'
    WHEN STARTS_WITH(loan_status, 'Does not meet the credit policy') THEN 'Policy exception'
    ELSE 'Unknown'
  END AS status_group,
  loan_status IN ('Fully Paid', 'Charged Off') AS is_final,
  loan_status IN ('Current', 'In Grace Period', 'Late (16-30 days)', 'Late (31-120 days)', 'Default') AS is_active
FROM (
  SELECT DISTINCT IFNULL(loan_status, 'Unknown') AS loan_status
  FROM `gcp-cert-practice5568.loans_published.loan_history`
);


-- dim_date: one row per report month that has been applied to history.
CREATE OR REPLACE VIEW `gcp-cert-practice5568.loans_mart.dim_date`
OPTIONS (description = 'Report-month dimension: every report date applied to history.')
AS
SELECT
  report_date,
  EXTRACT(YEAR FROM report_date)     AS year,
  EXTRACT(QUARTER FROM report_date)  AS quarter,
  EXTRACT(MONTH FROM report_date)    AS month,
  FORMAT_DATE('%B', report_date)     AS month_name,
  FORMAT_DATE('%Y-%m', report_date)  AS year_month,
  report_date = MAX(report_date) OVER () AS is_latest_report
FROM (
  SELECT DISTINCT report_date
  FROM `gcp-cert-practice5568.loans_audit.load_log`
  WHERE stage = 'history' AND status = 'SUCCESS'
);


-- fct_loan_monthly_snapshot: periodic snapshot fact. Grain = one row per loan per report month,
-- using the loan version that was valid on that report date (so every loan appears every month,
-- whether or not that month's file mentioned it).
CREATE OR REPLACE VIEW `gcp-cert-practice5568.loans_mart.fct_loan_monthly_snapshot`
OPTIONS (description = 'Periodic snapshot fact: one row per loan per report month. Joins to dim_loan (loan_version_key), dim_status (status_key), dim_date (report_date).')
AS
SELECT
  d.report_date,                                                             -- FK dim_date
  FARM_FINGERPRINT(FORMAT('%d|%t', h.loan_id, h.valid_from)) AS loan_version_key, -- FK dim_loan
  FARM_FINGERPRINT(IFNULL(h.loan_status, 'Unknown'))         AS status_key,       -- FK dim_status
  h.loan_id,                                                                 -- degenerate dimension
  -- measures
  h.loan_amnt         AS loan_amnt_reported,
  h.last_pymnt_amnt,
  h.last_pymnt_d,
  h.next_pymnt_d,
  h.delinq_amnt,
  -- flags
  h.valid_from = d.report_date AS version_started_this_report,
  IFNULL(q.warn_findings, 0)   AS dq_warn_findings
FROM `gcp-cert-practice5568.loans_mart.dim_date` AS d
JOIN `gcp-cert-practice5568.loans_published.loan_history` AS h
  ON h.valid_from <= d.report_date AND h.valid_to > d.report_date
LEFT JOIN (
  SELECT report_date, loan_id, COUNT(*) AS warn_findings
  FROM `gcp-cert-practice5568.loans_audit.dq_findings`
  WHERE severity = 'WARN'
  GROUP BY report_date, loan_id
) AS q
  ON q.report_date = d.report_date AND q.loan_id = h.loan_id;
