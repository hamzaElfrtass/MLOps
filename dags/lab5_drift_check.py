from datetime import datetime
from airflow.sdk import Param, dag, task
from airflow.providers.standard.operators.empty import EmptyOperator
from airflow.providers.standard.operators.trigger_dagrun import TriggerDagRunOperator
import lab_common as c


@dag(dag_id="lab5_drift_check", schedule="@hourly", start_date=datetime(2026, 1, 1), catchup=False,
     max_active_runs=1, tags=["lab"], params={"p_threshold": Param(0.01, type="number")})
def lab5_drift_check():

    @task
    def check(**context) -> dict:
        import mlflow, pandas as pd
        from scipy.stats import ks_2samp
        files = c.batches()
        if not files:
            return {"drift": False, "batch": None}
        latest, ref = pd.read_csv(files[-1]), c.reference()
        thr = context["params"]["p_threshold"]
        rows = []
        for f in c.FEATURES:
            ks, p = ks_2samp(ref[f], latest[f])
            rows.append({"feature": f, "ks": float(ks), "p_value": float(p), "drift": bool(p < thr)})
        report = pd.DataFrame(rows)
        drift = bool(report["drift"].any())
        print(report.to_string(index=False))
        mlflow.set_experiment("lab-drift")
        with mlflow.start_run(run_name=files[-1].stem, tags=c.git_tags()):
            mlflow.log_params({"batch": files[-1].name, "p_threshold": thr})
            for r in rows:
                key = r["feature"].split(" (")[0].replace(" ", "_")   # metric names: no parentheses
                mlflow.log_metrics({f"ks_{key}": r["ks"], f"p_{key}": r["p_value"]})
            mlflow.log_metric("drift", int(drift))
            mlflow.log_table(report, artifact_file="drift_report.json")
        return {"drift": drift, "batch": files[-1].name}

    @task.branch
    def decide(result: dict) -> str:
        return "retrain" if result["drift"] else "no_drift"

    retrain = TriggerDagRunOperator(task_id="retrain", trigger_dag_id="lab3_retrain")
    no_drift = EmptyOperator(task_id="no_drift")
    decide(check()) >> [retrain, no_drift]


lab5_drift_check()
