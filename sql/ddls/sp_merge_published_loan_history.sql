SET @@location = 'us-central1';

-- Applies the staged file to the SCD2 history in one transaction.
-- The initial load is just this procedure run against an empty table.
-- Usage: CALL `gcp-cert-practice5568.loans_published.apply_history`(DATE '2018-12-31');
CREATE OR REPLACE PROCEDURE `gcp-cert-practice5568.loans_published.apply_history`(p_report_date DATE)
BEGIN
  DECLARE latest_applied DATE;
  DECLARE is_rerun BOOL;
  DECLARE v_source_file STRING;
  DECLARE v_notes STRING DEFAULT '';
  DECLARE prior_current, rows_staged, new_loans, changed_loans, unchanged_loans INT64;

  -- 0) Staging must hold exactly this report date
  ASSERT (SELECT LOGICAL_AND(report_month = p_report_date) FROM `gcp-cert-practice5568.loans_stg.loan_report`)
    AS 'Staging does not hold this report date: run build_staging first';
  SET v_source_file = (SELECT ANY_VALUE(source_file) FROM `gcp-cert-practice5568.loans_stg.loan_report`);

  -- 1) Ordering guard: files must be applied oldest to newest. Re-running the latest date is allowed.
  SET latest_applied = (
    SELECT MAX(report_date) FROM `gcp-cert-practice5568.loans_audit.load_log`
    WHERE stage = 'history' AND status = 'SUCCESS');
  ASSERT latest_applied IS NULL OR p_report_date >= latest_applied
    AS 'Out-of-order file: an older report date cannot be applied after a newer one';
  SET is_rerun = IFNULL(p_report_date = latest_applied, FALSE);
  IF latest_applied IS NOT NULL AND p_report_date > LAST_DAY(DATE_ADD(latest_applied, INTERVAL 1 MONTH)) THEN
    SET v_notes = FORMAT('Gap warning: previous report date was %t. ', latest_applied);
  END IF;

  BEGIN
    BEGIN TRANSACTION;

    -- 2) Re-run safety: undo what an earlier run of THIS date did
    IF is_rerun THEN
      DELETE FROM `gcp-cert-practice5568.loans_published.loan_history` WHERE valid_from = p_report_date;
      UPDATE `gcp-cert-practice5568.loans_published.loan_history`
      SET valid_to = DATE '9999-12-31', is_current = TRUE
      WHERE valid_to = p_report_date;
    END IF;

    -- 3) Classify every staged loan against its current version
    SET prior_current = (SELECT COUNT(*) FROM `gcp-cert-practice5568.loans_published.loan_history` WHERE is_current);
    SET (rows_staged, new_loans, changed_loans, unchanged_loans) = (
      SELECT AS STRUCT
        COUNT(*),
        COUNTIF(h.loan_id IS NULL),
        COUNTIF(h.row_hash != s.row_hash),
        COUNTIF(h.row_hash = s.row_hash)
      FROM `gcp-cert-practice5568.loans_stg.loan_report` AS s
      LEFT JOIN `gcp-cert-practice5568.loans_published.loan_history` AS h
        ON h.loan_id = s.loan_id AND h.is_current);

    -- 4) Close the current version of loans whose attributes changed
    UPDATE `gcp-cert-practice5568.loans_published.loan_history` AS h
    SET valid_to = p_report_date, is_current = FALSE
    FROM `gcp-cert-practice5568.loans_stg.loan_report` AS s
    WHERE h.loan_id = s.loan_id AND h.is_current AND h.row_hash != s.row_hash;

    -- 5) Open a new current version for changed loans (just closed) and brand-new loans.
    --    Unchanged loans still have a matching current row, so they are skipped.
    INSERT INTO `gcp-cert-practice5568.loans_published.loan_history`
    SELECT
      s.* EXCEPT (report_month, source_file, row_hash),
      s.row_hash, p_report_date, DATE '9999-12-31', TRUE, s.source_file, CURRENT_TIMESTAMP()
    FROM `gcp-cert-practice5568.loans_stg.loan_report` AS s
    LEFT JOIN `gcp-cert-practice5568.loans_published.loan_history` AS h
      ON h.loan_id = s.loan_id AND h.is_current
    WHERE h.loan_id IS NULL;

    -- 6) Data-quality gates: any failure rolls back the whole file
    ASSERT NOT EXISTS (
      SELECT loan_id FROM `gcp-cert-practice5568.loans_published.loan_history`
      WHERE is_current GROUP BY loan_id HAVING COUNT(*) > 1)
      AS 'DQ: a loan has more than one current version';
    ASSERT (SELECT COUNT(*) FROM `gcp-cert-practice5568.loans_published.loan_history` WHERE is_current)
           = prior_current + new_loans
      AS 'DQ: current loans != previous current + new loans';
    ASSERT rows_staged = new_loans + changed_loans + unchanged_loans
      AS 'DQ: not every staged loan was classified';
    ASSERT NOT EXISTS (
      SELECT 1 FROM `gcp-cert-practice5568.loans_stg.loan_report` AS s
      LEFT JOIN `gcp-cert-practice5568.loans_published.loan_history` AS h
        ON h.loan_id = s.loan_id AND h.is_current AND h.row_hash = s.row_hash
      WHERE h.loan_id IS NULL)
      AS 'DQ: a staged loan does not match its current version';
    ASSERT NOT EXISTS (
      SELECT 1 FROM `gcp-cert-practice5568.loans_published.loan_history` WHERE valid_to <= valid_from)
      AS 'DQ: a version has an empty or negative validity window';

    -- 7) Log inside the transaction, so the log and the data always agree
    INSERT INTO `gcp-cert-practice5568.loans_audit.load_log`
      (run_at, report_date, source_file, stage, status, rows_in, rows_out, rows_rejected,
       new_loans, changed_loans, unchanged_loans, notes)
    VALUES (CURRENT_TIMESTAMP(), p_report_date, v_source_file, 'history', 'SUCCESS',
            rows_staged, new_loans + changed_loans, 0, new_loans, changed_loans, unchanged_loans,
            NULLIF(CONCAT(IF(is_rerun, 'Re-run: replaced the earlier application of this date. ', ''), v_notes), ''));

    COMMIT TRANSACTION;
  EXCEPTION WHEN ERROR THEN
    ROLLBACK TRANSACTION;
    RAISE USING MESSAGE = @@error.message;
  END;

  SELECT p_report_date AS report_date, rows_staged, new_loans, changed_loans, unchanged_loans, is_rerun;
END;
