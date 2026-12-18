SET @@location = 'us-central1';

-- Business-rule checks on one applied report date. Findings are WARNINGS: this step makes questionable changes visible down to the loan.
-- Usage: CALL `gcp-cert-practice5568.loans_audit.run_dq_rules`(DATE '2019-01-31');
CREATE OR REPLACE PROCEDURE `gcp-cert-practice5568.loans_audit.run_dq_rules`(p_report_date DATE)
BEGIN
  DECLARE v_source_file STRING;
  DECLARE v_total INT64;
  DECLARE v_summary STRING;

  -- 0) Preconditions: history applied for this date, staging still holds this date
  ASSERT EXISTS (
    SELECT 1 FROM `gcp-cert-practice5568.loans_audit.load_log`
    WHERE stage = 'history' AND status = 'SUCCESS' AND report_date = p_report_date)
    AS 'History has not been applied for this report date: run apply_history first';
  ASSERT (SELECT LOGICAL_AND(report_month = p_report_date) FROM `gcp-cert-practice5568.loans_stg.loan_report`)
    AS 'Staging does not hold this report date';
  SET v_source_file = (SELECT ANY_VALUE(source_file) FROM `gcp-cert-practice5568.loans_stg.loan_report`);

  -- 1) Idempotent: replace this date's findings
  DELETE FROM `gcp-cert-practice5568.loans_audit.dq_findings` WHERE report_date = p_report_date;

  INSERT INTO `gcp-cert-practice5568.loans_audit.dq_findings`
    (report_date, source_file, rule_id, severity, loan_id, field_name, old_value, new_value, found_at)

  -- R1: loan_amnt changed. The dictionary allows credit-department reductions, so this is a warning,
  --     not an error; large-scale or fractional changes need confirming with the data owner.
  SELECT p_report_date, v_source_file, 'loan_amnt_changed', 'WARN',
         loan_id, field_name, old_value, new_value, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_published.loan_change_log`
  WHERE change_report_date = p_report_date AND field_name = 'loan_amnt'

  UNION ALL
  -- R2: terms fixed at origination changed (rate, term, grade, payment, funding, issue date)
  SELECT p_report_date, v_source_file, 'origination_field_changed', 'WARN',
         loan_id, field_name, old_value, new_value, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_published.loan_change_log`
  WHERE change_report_date = p_report_date
    AND field_name IN ('funded_amnt', 'funded_amnt_inv', 'term_months', 'int_rate',
                       'installment', 'grade', 'sub_grade', 'issue_d')

  UNION ALL
  -- R3: a closed loan's status changed (reopened). Enforced by QUARANTINE in build_staging,
  --     so these rows are not in history; findings come from the quarantine table.
  SELECT p_report_date, v_source_file, 'final_status_changed', 'QUARANTINE',
         loan_id, 'loan_status', prior_status, incoming_status, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_audit.quarantined_rows`
  WHERE report_date = p_report_date AND reason = 'closed_loan_status_reopened'

  UNION ALL
  -- R4: status not in the known Lending Club list
  SELECT p_report_date, v_source_file, 'unknown_loan_status', 'WARN',
         loan_id, 'loan_status', NULL, loan_status, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_stg.loan_report`
  WHERE loan_status IS NOT NULL
    AND loan_status NOT IN ('Current', 'Fully Paid', 'Charged Off', 'In Grace Period',
                            'Late (16-30 days)', 'Late (31-120 days)', 'Default')
    AND NOT STARTS_WITH(loan_status, 'Does not meet the credit policy')

  UNION ALL
  -- R5: last payment month after the report date (file not a true point-in-time snapshot)
  SELECT p_report_date, v_source_file, 'payment_after_report_date', 'WARN',
         loan_id, 'last_pymnt_d', NULL, CAST(last_pymnt_d AS STRING), CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_stg.loan_report`
  WHERE last_pymnt_d > p_report_date

  UNION ALL
  -- R6: a closed loan (Fully Paid / Charged Off) received a scheduled next payment. Enforced by
  --     QUARANTINE in build_staging; findings come from the quarantine table.
  SELECT p_report_date, v_source_file, 'closed_loan_activity', 'QUARANTINE',
         loan_id, 'loan_status / next_pymnt_d', prior_status, CAST(incoming_next_pymnt_d AS STRING), CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_audit.quarantined_rows`
  WHERE report_date = p_report_date AND reason = 'closed_loan_next_payment'

  UNION ALL
  -- R7: ZIP code delivered unmasked (full 5 digits). The contract/dictionary specifies the first 3 digits
  --     only. Staging masks it back to 3 digits, so this reads RAW to detect it. The full value is
  --     deliberately NOT copied here: the finding must not re-expose the data it reports.
  SELECT p_report_date, v_source_file, 'unmasked_zip_code', 'WARN',
         loans_stg.to_int(r.id), 'zip_code', NULL, 'full ZIP received (redacted)', CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_raw.loan_report` AS r
  WHERE r._report_date = p_report_date
    AND REGEXP_CONTAINS(TRIM(r.zip_code), r'^\d{5}(-\d{4})?$')

  UNION ALL
  -- R8: borrower location changed. Plausible (people move), so INFO, but watch the volume.
  SELECT p_report_date, v_source_file, 'borrower_location_changed', 'INFO',
         loan_id, field_name, old_value, new_value, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_published.loan_change_log`
  WHERE change_report_date = p_report_date AND field_name IN ('zip_code', 'addr_state');

  -- 2) Summarise into the load log
  SET (v_total, v_summary) = (
    SELECT AS STRUCT
      IFNULL(SUM(n), 0),
      STRING_AGG(FORMAT('%s=%d', rule_id, n), '; ' ORDER BY rule_id)
    FROM (
      SELECT rule_id, COUNT(*) AS n
      FROM `gcp-cert-practice5568.loans_audit.dq_findings`
      WHERE report_date = p_report_date
      GROUP BY rule_id));

  INSERT INTO `gcp-cert-practice5568.loans_audit.load_log`
    (run_at, report_date, source_file, stage, status, rows_out, notes)
  VALUES (CURRENT_TIMESTAMP(), p_report_date, v_source_file, 'dq',
          IF(v_total > 0, 'WARN', 'SUCCESS'), v_total, IFNULL(v_summary, 'No findings'));

  SELECT rule_id, severity, COUNT(*) AS findings, COUNT(DISTINCT loan_id) AS loans
  FROM `gcp-cert-practice5568.loans_audit.dq_findings`
  WHERE report_date = p_report_date
  GROUP BY rule_id, severity
  ORDER BY findings DESC;
END;
