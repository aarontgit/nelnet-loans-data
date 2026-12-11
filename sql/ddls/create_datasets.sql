-- Creates the four datasets. Idempotent: safe to re-run.
SET @@location = 'us-central1';

CREATE SCHEMA IF NOT EXISTS `gcp-cert-practice5568.loans_raw`
  OPTIONS (location = 'us-central1', description = 'Every source file as delivered, all STRING');
CREATE SCHEMA IF NOT EXISTS `gcp-cert-practice5568.loans_stg`
  OPTIONS (location = 'us-central1', description = 'Typed, de-duplicated snapshot of the file being processed');
CREATE SCHEMA IF NOT EXISTS `gcp-cert-practice5568.loans_published`
  OPTIONS (location = 'us-central1', description = 'Loan history (SCD2) and current views for consumers');
CREATE SCHEMA IF NOT EXISTS `gcp-cert-practice5568.loans_audit`
  OPTIONS (location = 'us-central1', description = 'Pipeline audit: load log and rejected rows');
