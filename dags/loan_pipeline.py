"""Monthly loan report pipeline: GCS landing -> BigQuery raw -> staging -> SCD2 history -> DQ rules.

Two modes, one DAG:
  * source_file blank (default): process every pending file, oldest first. Each run takes the oldest
    file in gs://loans_bucket/landing/ not yet applied to history, then triggers the next run if more
    are pending. max_active_runs=1 guarantees files are applied strictly one at a time, in date order.
  * source_file set: process only that file.

All loading and transformation runs in BigQuery stored procedures; this DAG only orchestrates.
Files are moved from landing/ to processed/ only after every step succeeds, so landing/ is always the
inbox of unprocessed files. To reprocess a file, copy it back into landing/ and trigger with its name.

Runs locally for the demo; the same file deploys to Cloud Composer unchanged. In production it would
be triggered on file arrival (GCS -> Pub/Sub -> Cloud Run function -> Airflow API, blank source_file).
"""
import os
import re

import pendulum
from airflow.sdk import DAG, Param, task
from airflow.providers.google.cloud.hooks.bigquery import BigQueryHook
from airflow.providers.google.cloud.hooks.gcs import GCSHook
from airflow.providers.google.cloud.operators.bigquery import BigQueryInsertJobOperator
from airflow.providers.google.cloud.sensors.gcs import GCSObjectExistenceSensor
from airflow.providers.google.cloud.transfers.gcs_to_gcs import GCSToGCSOperator
from airflow.providers.standard.operators.trigger_dagrun import TriggerDagRunOperator

try:
    from airflow.sdk.exceptions import AirflowSkipException
except ImportError:  # older Airflow
    from airflow.exceptions import AirflowSkipException

PROJECT = "gcp-cert-practice5568"
LOCATION = "us-central1"
BUCKET = "loans_bucket"
LANDING_PREFIX = "landing/"      # inbox: files waiting to be processed
PROCESSED_PREFIX = "processed/"  # archive: files moved here after every step succeeds
FILE_PATTERN = r"^loan_report_(\d{8})\.csv$"

# The file this run processes, chosen by the choose_file task
FILE = "{{ ti.xcom_pull(task_ids='choose_file') }}"
# Report date from the file name: loan_report_YYYYMMDD.csv -> DATE 'YYYY-MM-DD'
REPORT_DATE_SQL = "PARSE_DATE('%Y%m%d', '{{ ti.xcom_pull(task_ids='choose_file')[12:20] }}')"


def bq_call(sql: str) -> dict:
    """BigQuery job config for one CALL statement."""
    return {"query": {"query": sql, "useLegacySql": False}}


def pending_files() -> list[str]:
    """Files in landing/ whose report date has not been applied to history yet, oldest first."""
    names = [os.path.basename(n) for n in GCSHook().list(BUCKET, prefix=LANDING_PREFIX)]
    landed = {re.match(FILE_PATTERN, n).group(1): n for n in names if re.match(FILE_PATTERN, n)}

    client = BigQueryHook(location=LOCATION).get_client(project_id=PROJECT, location=LOCATION)
    rows = client.query(
        f"""SELECT DISTINCT FORMAT_DATE('%Y%m%d', report_date) AS d
            FROM `{PROJECT}.loans_audit.load_log`
            WHERE stage = 'history' AND status = 'SUCCESS'"""
    ).result()
    applied = {r["d"] for r in rows}

    return [landed[d] for d in sorted(landed) if d not in applied]


with DAG(
    dag_id="loan_pipeline",
    description="Load monthly loan report files into BigQuery (all pending, oldest first, or one named file)",
    start_date=pendulum.datetime(2026, 12, 1, tz="UTC"),
    schedule=None,          # production: triggered on file arrival (or e.g. hourly in pending mode)
    catchup=False,
    max_active_runs=1,      # files must be applied in order, one at a time
    params={
        "source_file": Param(
            None,
            type=["null", "string"],
            pattern=r"^(loan_report_\d{8}\.csv)?$",
            description="Leave blank to process all pending files oldest first, or name one file in gs://loans_bucket/landing/",
        )
    },
    tags=["loans", "bigquery"],
) as dag:

    @task
    def choose_file(params=None) -> str:
        """Use the requested file, or the oldest pending one. Skips the run if nothing is pending."""
        requested = (params or {}).get("source_file") or ""
        if requested:
            print(f"Single-file mode: {requested}")
            return requested
        pending = pending_files()
        print(f"Pending files (oldest first): {pending}")
        if not pending:
            raise AirflowSkipException("No pending files in landing/")
        return pending[0]

    wait_for_file = GCSObjectExistenceSensor(
        task_id="wait_for_file",
        bucket=BUCKET,
        object=f"{LANDING_PREFIX}{FILE}",
        poke_interval=30,
        timeout=600,
        mode="reschedule",   # frees the worker slot between checks
    )

    load_raw = BigQueryInsertJobOperator(
        task_id="load_raw",
        project_id=PROJECT,
        location=LOCATION,
        configuration=bq_call(f"CALL `{PROJECT}.loans_raw.load_raw_file`('{BUCKET}', '{FILE}')"),
    )

    build_staging = BigQueryInsertJobOperator(
        task_id="build_staging",
        project_id=PROJECT,
        location=LOCATION,
        configuration=bq_call(f"CALL `{PROJECT}.loans_stg.build_staging`({REPORT_DATE_SQL})"),
    )

    apply_history = BigQueryInsertJobOperator(
        task_id="apply_history",
        project_id=PROJECT,
        location=LOCATION,
        configuration=bq_call(f"CALL `{PROJECT}.loans_published.apply_history`({REPORT_DATE_SQL})"),
    )

    run_dq_rules = BigQueryInsertJobOperator(
        task_id="run_dq_rules",
        project_id=PROJECT,
        location=LOCATION,
        configuration=bq_call(f"CALL `{PROJECT}.loans_audit.run_dq_rules`({REPORT_DATE_SQL})"),
    )

    archive_file = GCSToGCSOperator(
        task_id="archive_file",
        source_bucket=BUCKET,
        source_object=f"{LANDING_PREFIX}{FILE}",
        destination_bucket=BUCKET,
        destination_object=f"{PROCESSED_PREFIX}{FILE}",
        move_object=True,   # copy to processed/, then delete from landing/ (only after full success)
    )

    @task.short_circuit
    def more_pending(params=None) -> bool:
        """In pending mode, continue to trigger_next only if more files are waiting."""
        if (params or {}).get("source_file"):
            return False  # single-file mode: stop after this file
        remaining = pending_files()
        print(f"Still pending: {remaining}")
        return bool(remaining)

    trigger_next = TriggerDagRunOperator(
        task_id="trigger_next",
        trigger_dag_id="loan_pipeline",
        conf={"source_file": ""},   # next run picks the next-oldest pending file
        wait_for_completion=False,
    )

    (
        choose_file()
        >> wait_for_file
        >> load_raw
        >> build_staging
        >> apply_history
        >> run_dq_rules
        >> archive_file
        >> more_pending()
        >> trigger_next
    )
