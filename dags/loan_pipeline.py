"""Monthly loan report pipeline: GCS landing -> BigQuery raw (-> staging -> SCD2 history, coming next).

All loading and transformation runs in BigQuery stored procedures; this DAG only orchestrates.
Runs locally for the demo; the same file deploys to Cloud Composer unchanged.
"""
import pendulum
from airflow.sdk import DAG, Param
from airflow.providers.google.cloud.sensors.gcs import GCSObjectExistenceSensor
from airflow.providers.google.cloud.operators.bigquery import BigQueryInsertJobOperator

PROJECT = "gcp-cert-practice5568"
LOCATION = "us-central1"
BUCKET = "loans_bucket"


def call(procedure: str, *args: str) -> dict:
    """BigQuery job config that CALLs a stored procedure."""
    arg_list = ", ".join(f"'{a}'" for a in args)
    return {"query": {"query": f"CALL `{PROJECT}.{procedure}`({arg_list})", "useLegacySql": False}}


with DAG(
    dag_id="loan_pipeline",
    description="Load one monthly loan report file into BigQuery",
    start_date=pendulum.datetime(2026, 12, 1, tz="UTC"),
    schedule=None,          # triggered per file; in production: on file arrival or monthly
    catchup=False,
    params={
        "source_file": Param(
            "loan_report_20181231.csv",
            type="string",
            pattern=r"^loan_report_\d{8}\.csv$",
            description="File name in gs://loans_bucket/landing/",
        )
    },
    tags=["loans", "bigquery"],
) as dag:

    wait_for_file = GCSObjectExistenceSensor(
        task_id="wait_for_file",
        bucket=BUCKET,
        object="landing/{{ params.source_file }}",
        poke_interval=30,
        timeout=600,
        mode="reschedule",   # frees the worker slot between checks
    )

    load_raw = BigQueryInsertJobOperator(
        task_id="load_raw",
        project_id=PROJECT,
        location=LOCATION,
        configuration=call("loans_raw.load_raw_file", BUCKET, "{{ params.source_file }}"),
    )

    wait_for_file >> load_raw
