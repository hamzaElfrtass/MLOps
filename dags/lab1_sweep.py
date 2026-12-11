from datetime import datetime
from airflow.sdk import Asset, Param, dag, task
import lab_common as c

CANDIDATES = Asset("iris_lab_candidates")


@dag(dag_id="lab1_sweep", schedule=None, start_date=datetime(2026, 1, 1), catchup=False, tags=["lab"],
     params={"n_estimators": Param([25, 100, 300], type="array"),
             "max_depth": Param([2, 3, 5, 8], type="array")})
def lab1_sweep():

    @task
    def start_parent(**context) -> str:
        import mlflow
        exp = mlflow.set_experiment(c.EXPERIMENT)
        run = mlflow.MlflowClient().create_run(exp.experiment_id, run_name="sweep",
                                               tags={"airflow_run_id": context["run_id"]})
        return run.info.run_id

    @task
    def grid(**context) -> list[dict]:
        p = context["params"]
        return [{"n_estimators": n, "max_depth": d} for n in p["n_estimators"] for d in p["max_depth"]]

    @task(max_active_tis_per_dagrun=4)
    def train(hp: dict, parent_id: str) -> dict:
        return c.train_and_log(hp, run_name=f"rf-n{hp['n_estimators']}-d{hp['max_depth']}",
                               tags={"mlflow.parentRunId": parent_id, "role": "candidate"})

    @task(outlets=[CANDIDATES])
    def summarize(results, parent_id: str) -> dict:
        import mlflow
        cl = mlflow.MlflowClient()
        best = max(results, key=lambda r: r["accuracy"])
        cl.log_metric(parent_id, "best_accuracy", best["accuracy"])
        cl.set_tag(parent_id, "best_run_id", best["run_id"])
        cl.set_terminated(parent_id)
        print("BEST", best)
        return best

    parent = start_parent()
    results = train.partial(parent_id=parent).expand(hp=grid())
    summarize(results, parent)


lab1_sweep()
