-- Raw layer: every source file exactly as delivered.
-- All columns STRING (no type guessing, never fails on a bad value).
-- Append-only, one partition per file (report date). Idempotent: safe to re-run.
SET @@location = 'us-central1';

CREATE TABLE IF NOT EXISTS `gcp-cert-practice5568.loans_raw.loan_report` (
  -- source columns, in file order
  source_row_num STRING OPTIONS (description = 'Unnamed: 0 in the file: pandas export index, no business meaning'),
  id STRING, loan_amnt STRING, funded_amnt STRING, funded_amnt_inv STRING, term STRING,
  int_rate STRING, installment STRING, grade STRING, sub_grade STRING, emp_title STRING,
  emp_length STRING, home_ownership STRING, annual_inc STRING, verification_status STRING,
  issue_d STRING, loan_status STRING, pymnt_plan STRING, url STRING, `desc` STRING,
  purpose STRING, title STRING, zip_code STRING, addr_state STRING, dti STRING,
  delinq_2yrs STRING, earliest_cr_line STRING, fico_range_low STRING, fico_range_high STRING,
  inq_last_6mths STRING, mths_since_last_delinq STRING, mths_since_last_record STRING,
  open_acc STRING, pub_rec STRING, revol_bal STRING, revol_util STRING, total_acc STRING,
  last_pymnt_d STRING, last_pymnt_amnt STRING, next_pymnt_d STRING, policy_code STRING,
  application_type STRING, annual_inc_joint STRING, dti_joint STRING,
  verification_status_joint STRING, acc_now_delinq STRING, chargeoff_within_12_mths STRING,
  delinq_amnt STRING, disbursement_method STRING, debt_settlement_flag STRING,
  debt_settlement_flag_date STRING, settlement_status STRING, settlement_date STRING,
  settlement_amount STRING, settlement_percentage STRING, settlement_term STRING,
  report_month STRING,

  -- lineage, added by the pipeline
  _source_file STRING    NOT NULL OPTIONS (description = 'File name the row came from'),
  _report_date DATE      NOT NULL OPTIONS (description = 'Report date parsed from the file name (YYYYMMDD)'),
  _loaded_at   TIMESTAMP NOT NULL OPTIONS (description = 'When the row was loaded')
)
PARTITION BY _report_date
OPTIONS (description = 'Append-only copy of every loan report file, all STRING. One partition per file.');
