SET @@location = 'us-central1';

-- Builds loans_stg.loan_report from one file in raw: typed, validated, de-duplicated, quarantined, fingerprinted.
-- Usage: CALL `gcp-cert-practice5568.loans_stg.build_staging`(DATE '2018-12-31');
CREATE OR REPLACE PROCEDURE `gcp-cert-practice5568.loans_stg.build_staging`(p_report_date DATE)
BEGIN
  DECLARE v_source_file STRING;
  DECLARE raw_rows, invalid_ids, type_mismatches, duplicate_rows, quarantined_n, staged_rows, pymnt_after_report INT64;

  -- 0) The file must already be in raw
  SET (v_source_file, raw_rows) = (
    SELECT AS STRUCT ANY_VALUE(_source_file), COUNT(*)
    FROM `gcp-cert-practice5568.loans_raw.loan_report`
    WHERE _report_date = p_report_date);
  ASSERT raw_rows > 0 AS 'No raw rows for this report date: run load_raw_file first';

  -- 1) Type every column. This is the ONE place types and renames are defined.
  --    Business attributes go in a STRUCT so the fingerprint covers exactly them.
  CREATE OR REPLACE TEMP TABLE typed AS
  SELECT
    loans_stg.to_int(r.id) AS loan_id,
    STRUCT(
      loans_stg.to_num(r.loan_amnt)                    AS loan_amnt,
      loans_stg.to_num(r.funded_amnt)                  AS funded_amnt,
      loans_stg.to_num(r.funded_amnt_inv)              AS funded_amnt_inv,
      SAFE_CAST(REGEXP_EXTRACT(r.term, r'(\d+)') AS INT64) AS term_months,
      loans_stg.to_num(r.int_rate)                     AS int_rate,
      loans_stg.to_num(r.installment)                  AS installment,
      loans_stg.to_text(r.grade)                       AS grade,
      loans_stg.to_text(r.sub_grade)                   AS sub_grade,
      loans_stg.to_text(r.emp_title)                   AS emp_title,
      loans_stg.to_text(r.emp_length)                  AS emp_length,
      loans_stg.to_text(r.home_ownership)              AS home_ownership,
      loans_stg.to_num(r.annual_inc)                   AS annual_inc,
      loans_stg.to_text(r.verification_status)         AS verification_status,
      loans_stg.to_month(r.issue_d)                    AS issue_d,
      loans_stg.to_text(r.loan_status)                 AS loan_status,
      loans_stg.to_bool(r.pymnt_plan)                  AS pymnt_plan,
      loans_stg.to_text(r.url)                         AS url,
      loans_stg.to_text(r.`desc`)                      AS loan_description,
      loans_stg.to_text(r.purpose)                     AS purpose,
      loans_stg.to_text(r.title)                       AS title,
      loans_stg.mask_zip(r.zip_code)                   AS zip_code,
      loans_stg.to_text(r.addr_state)                  AS addr_state,
      loans_stg.to_num(r.dti)                          AS dti,
      loans_stg.to_int(r.delinq_2yrs)                  AS delinq_2yrs,
      loans_stg.to_month(r.earliest_cr_line)           AS earliest_cr_line,
      loans_stg.to_int(r.fico_range_low)               AS fico_range_low,
      loans_stg.to_int(r.fico_range_high)              AS fico_range_high,
      loans_stg.to_int(r.inq_last_6mths)               AS inq_last_6mths,
      loans_stg.to_int(r.mths_since_last_delinq)       AS mths_since_last_delinq,
      loans_stg.to_int(r.mths_since_last_record)       AS mths_since_last_record,
      loans_stg.to_int(r.open_acc)                     AS open_acc,
      loans_stg.to_int(r.pub_rec)                      AS pub_rec,
      loans_stg.to_num(r.revol_bal)                    AS revol_bal,
      loans_stg.to_num(r.revol_util)                   AS revol_util,
      loans_stg.to_int(r.total_acc)                    AS total_acc,
      loans_stg.to_date_flex(r.last_pymnt_d)           AS last_pymnt_d,
      loans_stg.to_num(r.last_pymnt_amnt)              AS last_pymnt_amnt,
      loans_stg.to_date_flex(r.next_pymnt_d)           AS next_pymnt_d,
      loans_stg.to_int(r.policy_code)                  AS policy_code,
      loans_stg.to_text(r.application_type)            AS application_type,
      loans_stg.to_num(r.annual_inc_joint)             AS annual_inc_joint,
      loans_stg.to_num(r.dti_joint)                    AS dti_joint,
      loans_stg.to_text(r.verification_status_joint)   AS verification_status_joint,
      loans_stg.to_int(r.acc_now_delinq)               AS acc_now_delinq,
      loans_stg.to_int(r.chargeoff_within_12_mths)     AS chargeoff_within_12_mths,
      loans_stg.to_num(r.delinq_amnt)                  AS delinq_amnt,
      loans_stg.to_text(r.disbursement_method)         AS disbursement_method,
      loans_stg.to_bool(r.debt_settlement_flag)        AS debt_settlement_flag,
      loans_stg.to_month(r.debt_settlement_flag_date)  AS debt_settlement_flag_date,
      loans_stg.to_text(r.settlement_status)           AS settlement_status,
      loans_stg.to_month(r.settlement_date)            AS settlement_date,
      loans_stg.to_num(r.settlement_amount)            AS settlement_amount,
      loans_stg.to_num(r.settlement_percentage)        AS settlement_percentage,
      loans_stg.to_int(r.settlement_term)              AS settlement_term
    ) AS attrs,
    SAFE.PARSE_DATE('%Y-%m-%d', TRIM(r.report_month)) AS report_month,
    r._source_file AS source_file,
    r.id AS raw_id,
    TO_JSON_STRING(r) AS raw_record
  FROM `gcp-cert-practice5568.loans_raw.loan_report` AS r
  WHERE r._report_date = p_report_date;

  ASSERT (SELECT LOGICAL_AND(report_month = p_report_date) FROM typed)
    AS 'report_month in the data does not match the report date';

  -- 2) Reject what the model cannot accept. Re-runs replace this file's rejects.
  --    type_mismatch = more NULLs after typing than blanks in the raw row,
  --    i.e. a value was present but did not parse (it would otherwise silently become NULL).
  DELETE FROM `gcp-cert-practice5568.loans_audit.rejected_rows`
  WHERE report_date = p_report_date AND stage = 'staging';

  INSERT INTO `gcp-cert-practice5568.loans_audit.rejected_rows`
    (report_date, source_file, stage, reason, loan_id, raw_record, rejected_at)
  SELECT p_report_date, source_file, 'staging', reason, raw_id, raw_record, CURRENT_TIMESTAMP()
  FROM (
    SELECT *,
      CASE
        WHEN loan_id IS NULL THEN 'invalid_id'
        WHEN ARRAY_LENGTH(REGEXP_EXTRACT_ALL(TO_JSON_STRING(attrs), r'":null[,}]'))
           > ARRAY_LENGTH(REGEXP_EXTRACT_ALL(raw_record, r'":(?:null|"\s*")[,}]')) THEN 'type_mismatch'
        WHEN ROW_NUMBER() OVER (PARTITION BY loan_id ORDER BY raw_record) > 1 THEN 'duplicate_id'
      END AS reason
    FROM typed)
  WHERE reason IS NOT NULL;

  SET (invalid_ids, type_mismatches, duplicate_rows) = (
    SELECT AS STRUCT COUNTIF(reason = 'invalid_id'), COUNTIF(reason = 'type_mismatch'), COUNTIF(reason = 'duplicate_id')
    FROM `gcp-cert-practice5568.loans_audit.rejected_rows`
    WHERE report_date = p_report_date AND stage = 'staging');

  -- Fail loudly rather than load wrong data: fix the type rule, then re-run.
  ASSERT type_mismatches = 0
    AS 'Values do not fit their types: see loans_audit.rejected_rows where reason = type_mismatch';

  -- 3) Quarantine: a loan that was CLOSED (Fully Paid / Charged Off) in its previous version
  --    and now either schedules a next payment or changes status contradicts its own closure.
  --    Recoveries and settlements are not affected: they keep the status and never schedule a
  --    next payment (0 of 15,418 settled charged-off loans in Dec 2018 had one).
  --    "Previous version" = the version valid just before this report date, which also works on re-runs.
  DELETE FROM `gcp-cert-practice5568.loans_audit.quarantined_rows` WHERE report_date = p_report_date;

  INSERT INTO `gcp-cert-practice5568.loans_audit.quarantined_rows`
    (report_date, source_file, reason, loan_id, prior_status, prior_version_from,
     incoming_status, incoming_next_pymnt_d, incoming_record, quarantined_at)
  SELECT
    p_report_date,
    t.source_file,
    IF(IFNULL(t.attrs.loan_status, '(none)') != prior.loan_status,
       'closed_loan_status_reopened', 'closed_loan_next_payment'),
    t.loan_id,
    prior.loan_status,
    prior.valid_from,
    t.attrs.loan_status,
    t.attrs.next_pymnt_d,
    TO_JSON_STRING(t.attrs),          -- typed + masked: never re-exposes a full ZIP
    CURRENT_TIMESTAMP()
  FROM (
    SELECT * FROM typed
    WHERE loan_id IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY loan_id ORDER BY raw_record) = 1
  ) AS t
  JOIN `gcp-cert-practice5568.loans_published.loan_history` AS prior
    ON prior.loan_id = t.loan_id
   AND prior.valid_from < p_report_date
   AND prior.valid_to >= p_report_date
  WHERE prior.loan_status IN ('Fully Paid', 'Charged Off')
    AND (t.attrs.next_pymnt_d IS NOT NULL
         OR IFNULL(t.attrs.loan_status, '(none)') != prior.loan_status);

  SET quarantined_n = (
    SELECT COUNT(*) FROM `gcp-cert-practice5568.loans_audit.quarantined_rows`
    WHERE report_date = p_report_date);

  -- 4) Staging table: one typed row per loan, minus quarantined loans, plus a fingerprint.
  --    The fingerprint excludes loan_id (the key), report_month and source_row_num (change every file).
  CREATE OR REPLACE TABLE `gcp-cert-practice5568.loans_stg.loan_report`
  OPTIONS (description = 'Typed, validated, de-duplicated snapshot of one report file, excluding quarantined rows. Rebuilt on every run.')
  AS
  SELECT
    loan_id,
    attrs.*,
    report_month,
    source_file,
    TO_HEX(SHA256(TO_JSON_STRING(attrs))) AS row_hash
  FROM typed
  WHERE loan_id IS NOT NULL
    AND loan_id NOT IN (
      SELECT loan_id FROM `gcp-cert-practice5568.loans_audit.quarantined_rows`
      WHERE report_date = p_report_date)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY loan_id ORDER BY raw_record) = 1;

  -- 5) Reconcile and log: every raw row is staged, rejected or quarantined
  SET staged_rows = (SELECT COUNT(*) FROM `gcp-cert-practice5568.loans_stg.loan_report`);
  ASSERT staged_rows = raw_rows - invalid_ids - duplicate_rows - quarantined_n
    AS 'Staging row count does not reconcile with raw minus rejects minus quarantine';

  SET pymnt_after_report = (
    SELECT COUNTIF(last_pymnt_d > p_report_date) FROM `gcp-cert-practice5568.loans_stg.loan_report`);

  INSERT INTO `gcp-cert-practice5568.loans_audit.load_log`
    (run_at, report_date, source_file, stage, status, rows_in, rows_out, rows_rejected, rows_quarantined, notes)
  VALUES (CURRENT_TIMESTAMP(), p_report_date, v_source_file, 'staging', 'SUCCESS',
          raw_rows, staged_rows, invalid_ids + duplicate_rows, quarantined_n,
          FORMAT('DQ warning: %d rows have last_pymnt_d after the report date', pymnt_after_report));

  SELECT p_report_date AS report_date, raw_rows, invalid_ids, duplicate_rows, quarantined_n AS quarantined,
         staged_rows, pymnt_after_report;
END;
