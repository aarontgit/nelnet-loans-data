SET @@location = 'us-central1';

-- run_dq_rules
-- Checks one report month against our business rules after it has been applied to history.
-- Nothing here changes loan data: every problem found is written to loans_audit.dq_findings
-- (one row per loan per rule) and summarised in loans_audit.load_log.
--
-- Usage:
--   CALL `gcp-cert-practice5568.loans_audit.run_dq_rules`(DATE '2019-01-31');

CREATE OR REPLACE PROCEDURE `gcp-cert-practice5568.loans_audit.run_dq_rules`(p_report_date DATE)
BEGIN
  DECLARE v_source_file STRING;
  DECLARE v_total INT64;
  DECLARE v_summary STRING;

  -- Don't run the rules until this month has been applied to history and is still in staging.
  -- Several rules read the change log and staging, so running early would quietly report nothing.

  IF NOT EXISTS (
    SELECT 1
    FROM `gcp-cert-practice5568.loans_audit.load_log`
    WHERE stage = 'history'
      AND status = 'SUCCESS'
      AND report_date = p_report_date
  ) THEN
    RAISE USING MESSAGE = FORMAT('History has not been applied for %t yet. Run apply_history first.', p_report_date);
  END IF;

  SET v_source_file = (
    SELECT ANY_VALUE(source_file)
    FROM `gcp-cert-practice5568.loans_stg.loan_report`
    WHERE report_month = p_report_date
  );

  IF v_source_file IS NULL THEN
    RAISE USING MESSAGE = FORMAT('Staging does not contain %t. Run build_staging for that file first.', p_report_date);
  END IF;


  -- Re-running a month replaces its findings rather than adding duplicates.
  DELETE FROM `gcp-cert-practice5568.loans_audit.dq_findings`
  WHERE report_date = p_report_date;


  INSERT INTO `gcp-cert-practice5568.loans_audit.dq_findings`
    (report_date, source_file, rule_id, severity, loan_id, field_name, old_value, new_value, found_at)

  -- Loan amount changed.
  -- The data dictionary allows this when the credit department reduces a loan,
  -- so it's a warning to confirm with the data owner, not an error.
  SELECT
    p_report_date, v_source_file, 'loan_amnt_changed', 'WARN',
    loan_id, field_name, old_value, new_value, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_published.loan_change_log`
  WHERE change_report_date = p_report_date
    AND field_name = 'loan_amnt'

  UNION ALL

  -- Terms that are set when the loan is issued changed afterwards.
  SELECT
    p_report_date, v_source_file, 'origination_field_changed', 'WARN',
    loan_id, field_name, old_value, new_value, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_published.loan_change_log`
  WHERE change_report_date = p_report_date
    AND field_name IN ('funded_amnt', 'funded_amnt_inv', 'term_months', 'int_rate',
                       'installment', 'grade', 'sub_grade', 'issue_d')

  UNION ALL

  -- A closed loan (Fully Paid or Charged Off) came back with a different status.
  -- build_staging already held these rows back, so they're read from the quarantine table.
  SELECT
    p_report_date, v_source_file, 'final_status_changed', 'QUARANTINE',
    loan_id, 'loan_status', prior_status, incoming_status, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_audit.quarantined_rows`
  WHERE report_date = p_report_date
    AND reason = 'closed_loan_status_reopened'

  UNION ALL

  -- A closed loan was given a next payment date. Also held back in quarantine.
  SELECT
    p_report_date, v_source_file, 'closed_loan_activity', 'QUARANTINE',
    loan_id, 'loan_status / next_pymnt_d', prior_status, CAST(incoming_next_pymnt_d AS STRING), CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_audit.quarantined_rows`
  WHERE report_date = p_report_date
    AND reason = 'closed_loan_next_payment'

  UNION ALL

  -- Status we don't recognise (for example 'Other' in the January 2019 file).
  SELECT
    p_report_date, v_source_file, 'unknown_loan_status', 'WARN',
    loan_id, 'loan_status', NULL, loan_status, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_stg.loan_report`
  WHERE loan_status IS NOT NULL
    AND loan_status NOT IN ('Current', 'Fully Paid', 'Charged Off', 'In Grace Period',
                            'Late (16-30 days)', 'Late (31-120 days)', 'Default')
    AND NOT STARTS_WITH(loan_status, 'Does not meet the credit policy')

  UNION ALL

  -- Last payment is dated after the report date, which shouldn't be possible in a month-end snapshot.
  SELECT
    p_report_date, v_source_file, 'payment_after_report_date', 'WARN',
    loan_id, 'last_pymnt_d', NULL, CAST(last_pymnt_d AS STRING), CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_stg.loan_report`
  WHERE last_pymnt_d > p_report_date

  UNION ALL

  -- ZIP code arrived with all 5 digits instead of the first 3.
  -- Staging masks it, so we check raw. The full ZIP is deliberately not copied into the finding.
  SELECT
    p_report_date, v_source_file, 'unmasked_zip_code', 'WARN',
    loans_stg.to_int(r.id), 'zip_code', NULL, 'full ZIP received (redacted)', CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_raw.loan_report` AS r
  WHERE r._report_date = p_report_date
    AND REGEXP_CONTAINS(TRIM(r.zip_code), r'^\d{5}(-\d{4})?$')

  UNION ALL

  -- Borrower's ZIP or state changed. People do move, so this is informational,
  -- but a large number in one month is worth a look.
  SELECT
    p_report_date, v_source_file, 'borrower_location_changed', 'INFO',
    loan_id, field_name, old_value, new_value, CURRENT_TIMESTAMP()
  FROM `gcp-cert-practice5568.loans_published.loan_change_log`
  WHERE change_report_date = p_report_date
    AND field_name IN ('zip_code', 'addr_state');


  -- Write one summary line to the load log, e.g. "loan_amnt_changed=128031; unmasked_zip_code=54929".
  -- WARN here is informational: the pipeline carries on either way.
  SET (v_total, v_summary) = (
    SELECT AS STRUCT
      IFNULL(SUM(findings), 0),
      STRING_AGG(FORMAT('%s=%d', rule_id, findings), '; ' ORDER BY rule_id)
    FROM (
      SELECT rule_id, COUNT(*) AS findings
      FROM `gcp-cert-practice5568.loans_audit.dq_findings`
      WHERE report_date = p_report_date
      GROUP BY rule_id
    )
  );

  INSERT INTO `gcp-cert-practice5568.loans_audit.load_log`
    (run_at, report_date, source_file, stage, status, rows_out, notes)
  VALUES (
    CURRENT_TIMESTAMP(),
    p_report_date,
    v_source_file,
    'dq',
    IF(v_total > 0, 'WARN', 'SUCCESS'),
    v_total,
    IFNULL(v_summary, 'No findings')
  );


  -- Show what was found when the procedure is called by hand.
  SELECT
    rule_id,
    severity,
    COUNT(*) AS findings,
    COUNT(DISTINCT loan_id) AS loans
  FROM `gcp-cert-practice5568.loans_audit.dq_findings`
  WHERE report_date = p_report_date
  GROUP BY rule_id, severity
  ORDER BY findings DESC;
END;
