SET @@location = 'us-central1';

-- 1) CURRENT: the latest known version of every loan. What most users should query.
-- original_loan_amnt comes from each loan's FIRST version in history, so users always have the
-- amount as first delivered, even if a later file changes loan_amnt (see the Jan 2019 file).
CREATE OR REPLACE VIEW `gcp-cert-practice5568.loans_published.loan_current`
OPTIONS (description = 'Latest known version of every loan (one row per loan). valid_from = report date this version was first seen. original_loan_amnt = loan_amnt in the first file the loan appeared in; loan_amnt changed for ~206k loans in the Jan 2019 file (unexplained, flagged in loans_audit.dq_findings).')
AS
SELECT
  cur.* EXCEPT (valid_to, is_current),
  first_version.loan_amnt AS original_loan_amnt
FROM `gcp-cert-practice5568.loans_published.loan_history` AS cur
JOIN (
  SELECT loan_id, loan_amnt
  FROM `gcp-cert-practice5568.loans_published.loan_history`
  WHERE TRUE
  QUALIFY ROW_NUMBER() OVER (PARTITION BY loan_id ORDER BY valid_from) = 1
) AS first_version USING (loan_id)
WHERE cur.is_current;

-- 2) POINT IN TIME: the loan book exactly as it looked on any date.
--    Usage: SELECT * FROM `gcp-cert-practice5568.loans_published.loan_as_of`(DATE '2018-12-31')
CREATE OR REPLACE TABLE FUNCTION `gcp-cert-practice5568.loans_published.loan_as_of`(as_of DATE)
OPTIONS (description = 'Each loan as it was known on as_of: the version whose validity window contains that date.')
AS
SELECT * EXCEPT (valid_to, is_current)
FROM `gcp-cert-practice5568.loans_published.loan_history`
WHERE valid_from <= as_of AND valid_to > as_of;

-- 3) CHANGE LOG: one row per loan, per report date, per column that changed.
--    Pairs each version with the one it replaced and compares every business column.
CREATE OR REPLACE VIEW `gcp-cert-practice5568.loans_published.loan_change_log`
OPTIONS (description = 'Field-level audit trail: which columns changed for which loan in which report, with old and new values.')
AS
SELECT
  cur.loan_id,
  prev.valid_from AS previous_report_date,
  cur.valid_from  AS change_report_date,
  cur.source_file,
  c.field_name,
  c.old_value,
  c.new_value
FROM `gcp-cert-practice5568.loans_published.loan_history` AS cur
JOIN `gcp-cert-practice5568.loans_published.loan_history` AS prev
  ON prev.loan_id = cur.loan_id
 AND prev.valid_to = cur.valid_from          -- prev is the version cur replaced
CROSS JOIN UNNEST([
  STRUCT('loan_amnt' AS field_name, CAST(prev.loan_amnt AS STRING) AS old_value, CAST(cur.loan_amnt AS STRING) AS new_value),
  ('funded_amnt', CAST(prev.funded_amnt AS STRING), CAST(cur.funded_amnt AS STRING)),
  ('funded_amnt_inv', CAST(prev.funded_amnt_inv AS STRING), CAST(cur.funded_amnt_inv AS STRING)),
  ('term_months', CAST(prev.term_months AS STRING), CAST(cur.term_months AS STRING)),
  ('int_rate', CAST(prev.int_rate AS STRING), CAST(cur.int_rate AS STRING)),
  ('installment', CAST(prev.installment AS STRING), CAST(cur.installment AS STRING)),
  ('grade', prev.grade, cur.grade),
  ('sub_grade', prev.sub_grade, cur.sub_grade),
  ('emp_title', prev.emp_title, cur.emp_title),
  ('emp_length', prev.emp_length, cur.emp_length),
  ('home_ownership', prev.home_ownership, cur.home_ownership),
  ('annual_inc', CAST(prev.annual_inc AS STRING), CAST(cur.annual_inc AS STRING)),
  ('verification_status', prev.verification_status, cur.verification_status),
  ('issue_d', CAST(prev.issue_d AS STRING), CAST(cur.issue_d AS STRING)),
  ('loan_status', prev.loan_status, cur.loan_status),
  ('pymnt_plan', CAST(prev.pymnt_plan AS STRING), CAST(cur.pymnt_plan AS STRING)),
  ('url', prev.url, cur.url),
  ('loan_description', prev.loan_description, cur.loan_description),
  ('purpose', prev.purpose, cur.purpose),
  ('title', prev.title, cur.title),
  ('zip_code', prev.zip_code, cur.zip_code),
  ('addr_state', prev.addr_state, cur.addr_state),
  ('dti', CAST(prev.dti AS STRING), CAST(cur.dti AS STRING)),
  ('delinq_2yrs', CAST(prev.delinq_2yrs AS STRING), CAST(cur.delinq_2yrs AS STRING)),
  ('earliest_cr_line', CAST(prev.earliest_cr_line AS STRING), CAST(cur.earliest_cr_line AS STRING)),
  ('fico_range_low', CAST(prev.fico_range_low AS STRING), CAST(cur.fico_range_low AS STRING)),
  ('fico_range_high', CAST(prev.fico_range_high AS STRING), CAST(cur.fico_range_high AS STRING)),
  ('inq_last_6mths', CAST(prev.inq_last_6mths AS STRING), CAST(cur.inq_last_6mths AS STRING)),
  ('mths_since_last_delinq', CAST(prev.mths_since_last_delinq AS STRING), CAST(cur.mths_since_last_delinq AS STRING)),
  ('mths_since_last_record', CAST(prev.mths_since_last_record AS STRING), CAST(cur.mths_since_last_record AS STRING)),
  ('open_acc', CAST(prev.open_acc AS STRING), CAST(cur.open_acc AS STRING)),
  ('pub_rec', CAST(prev.pub_rec AS STRING), CAST(cur.pub_rec AS STRING)),
  ('revol_bal', CAST(prev.revol_bal AS STRING), CAST(cur.revol_bal AS STRING)),
  ('revol_util', CAST(prev.revol_util AS STRING), CAST(cur.revol_util AS STRING)),
  ('total_acc', CAST(prev.total_acc AS STRING), CAST(cur.total_acc AS STRING)),
  ('last_pymnt_d', CAST(prev.last_pymnt_d AS STRING), CAST(cur.last_pymnt_d AS STRING)),
  ('last_pymnt_amnt', CAST(prev.last_pymnt_amnt AS STRING), CAST(cur.last_pymnt_amnt AS STRING)),
  ('next_pymnt_d', CAST(prev.next_pymnt_d AS STRING), CAST(cur.next_pymnt_d AS STRING)),
  ('policy_code', CAST(prev.policy_code AS STRING), CAST(cur.policy_code AS STRING)),
  ('application_type', prev.application_type, cur.application_type),
  ('annual_inc_joint', CAST(prev.annual_inc_joint AS STRING), CAST(cur.annual_inc_joint AS STRING)),
  ('dti_joint', CAST(prev.dti_joint AS STRING), CAST(cur.dti_joint AS STRING)),
  ('verification_status_joint', prev.verification_status_joint, cur.verification_status_joint),
  ('acc_now_delinq', CAST(prev.acc_now_delinq AS STRING), CAST(cur.acc_now_delinq AS STRING)),
  ('chargeoff_within_12_mths', CAST(prev.chargeoff_within_12_mths AS STRING), CAST(cur.chargeoff_within_12_mths AS STRING)),
  ('delinq_amnt', CAST(prev.delinq_amnt AS STRING), CAST(cur.delinq_amnt AS STRING)),
  ('disbursement_method', prev.disbursement_method, cur.disbursement_method),
  ('debt_settlement_flag', CAST(prev.debt_settlement_flag AS STRING), CAST(cur.debt_settlement_flag AS STRING)),
  ('debt_settlement_flag_date', CAST(prev.debt_settlement_flag_date AS STRING), CAST(cur.debt_settlement_flag_date AS STRING)),
  ('settlement_status', prev.settlement_status, cur.settlement_status),
  ('settlement_date', CAST(prev.settlement_date AS STRING), CAST(cur.settlement_date AS STRING)),
  ('settlement_amount', CAST(prev.settlement_amount AS STRING), CAST(cur.settlement_amount AS STRING)),
  ('settlement_percentage', CAST(prev.settlement_percentage AS STRING), CAST(cur.settlement_percentage AS STRING)),
  ('settlement_term', CAST(prev.settlement_term AS STRING), CAST(cur.settlement_term AS STRING))
]) AS c
WHERE c.old_value IS DISTINCT FROM c.new_value;
