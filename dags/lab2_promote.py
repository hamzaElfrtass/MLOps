from datetime import datetime
from airflow.sdk import Asset, Param, dag, task
import lab_common as c

CANDIDATES = Asset("iris_lab_candidates")
CHAMPION = Asset("iris_lab_champion")


@dag(dag_id="lab2_promote", schedule=[CANDIDATES], start_date=datetime(2026, 1, 1), catchup=False,
     tags=["lab"], params={"min_gain": Param(0.0, type="number")})
def lab2_promote():

    @task.short_circuit
    def best_candidate():
        import mlflow
        cl = mlflow.MlflowClient()
        runs = mlflow.search_runs(experiment_names=[c.EXPERIMENT], output_format="list",
                                  filter_string="tags.role = 'candidate' and attributes.status = 'FINISHED'")
        best = None
        for r in runs:
            acc = c.evaluate(r.data.tags["model_uri"])
            cl.log_metric(r.info.run_id, "eval_accuracy", acc)
            cl.set_tag(r.info.run_id, "role", "reviewed")
            if best is None or acc > best["accuracy"]:
                best = {"run_id": r.info.run_id, "model_uri": r.data.tags["model_uri"], "accuracy": acc}
        print(f"{len(runs)} candidates, best:", best)
        return best                      # None -> skip everything downstream

    @task
    def register(best: dict) -> dict:
        import mlflow
        cl = mlflow.MlflowClient()
        mv = mlflow.register_model(best["model_uri"], c.MODEL,
                                   tags={"src_run_id": best["run_id"], "eval_accuracy": str(best["accuracy"])})
        cl.set_registered_model_alias(c.MODEL, "challenger", mv.version)
        return {"version": mv.version, "accuracy": best["accuracy"]}

    @task.short_circuit
    def beats_champion(new: dict, **context) -> bool:
        import mlflow
        try:
            mlflow.MlflowClient().get_model_version_by_alias(c.MODEL, "champion")
        except Exception:
            print("no champion yet -> promote")
            return True
        champ = c.evaluate(f"models:/{c.MODEL}@champion")
        print(f"challenger v{new['version']}={new['accuracy']:.4f}  champion={champ:.4f}")
        return new["accuracy"] >= champ + context["params"]["min_gain"]

    @task(outlets=[CHAMPION])
    def promote(new: dict):
        import mlflow
        cl = mlflow.MlflowClient()
        try:
            old = cl.get_model_version_by_alias(c.MODEL, "champion").version
            cl.set_registered_model_alias(c.MODEL, "previous", old)
        except Exception:
            old = None
        cl.set_registered_model_alias(c.MODEL, "champion", new["version"])
        print(f"champion: v{old} -> v{new['version']}")

    new = register(best_candidate())
    beats_champion(new) >> promote(new)


lab2_promote()
