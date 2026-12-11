from datetime import datetime
from airflow.sdk import Asset, dag, task
import lab_common as c

CANDIDATES = Asset("iris_lab_candidates")


@dag(dag_id="lab3_retrain", schedule="0 2 * * *", start_date=datetime(2026, 1, 1), catchup=False,
     max_active_runs=1, tags=["lab"])
def lab3_retrain():

    @task
    def champion_params() -> dict:
        import mlflow
        cl = mlflow.MlflowClient()
        try:
            mv = cl.get_model_version_by_alias(c.MODEL, "champion")
        except Exception:
            return {"n_estimators": 100, "max_depth": 3}
        p = cl.get_run(mv.tags["src_run_id"]).data.params
        print(f"reusing params of champion v{mv.version}: {p}")
        return {"n_estimators": int(p["n_estimators"]), "max_depth": int(p["max_depth"])}

    @task(outlets=[CANDIDATES])
    def retrain(hp: dict, **context) -> dict:
        return c.train_and_log(hp, run_name="retrain",
                               tags={"role": "candidate", "source": "lab3_retrain",
                                     "airflow_run_id": context["run_id"],
                                     "n_batches": str(len(c.batches()))})

    retrain(champion_params())


lab3_retrain()
