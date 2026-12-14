from datetime import datetime
from airflow.sdk import dag, task
import lab_common as c


@dag(dag_id="lab4_batch_predict", schedule="@hourly", start_date=datetime(2026, 1, 1), catchup=False,
     max_active_runs=1, tags=["lab"])
def lab4_batch_predict():

    @task
    def pending() -> list[str]:
        out = c.DATA / "predictions"
        todo = [str(f) for f in c.batches() if not (out / f.name).exists()]
        print(len(todo), "new batches")
        return todo

    @task
    def champion_version() -> str:
        import mlflow
        return mlflow.MlflowClient().get_model_version_by_alias(c.MODEL, "champion").version

    @task(max_active_tis_per_dagrun=2)
    def predict(path: str, version: str) -> dict:
        from pathlib import Path
        import mlflow, pandas as pd
        f = Path(path)
        df = pd.read_csv(f)
        model = mlflow.pyfunc.load_model(f"models:/{c.MODEL}/{version}")
        df["prediction"] = model.predict(df[c.FEATURES])
        df["model_version"] = version
        (c.DATA / "predictions").mkdir(exist_ok=True)
        df.to_csv(c.DATA / "predictions" / f.name, index=False)
        acc = float((df["prediction"] == df["target"]).mean())
        mlflow.set_experiment("lab-batch-inference")
        with mlflow.start_run(run_name=f.stem, tags=c.git_tags()):
            mlflow.log_params({"model_version": version, "batch": f.name})
            mlflow.log_metrics({"rows": len(df), "live_accuracy": acc})
        return {"batch": f.name, "rows": len(df), "live_accuracy": acc}

    predict.partial(version=champion_version()).expand(path=pending())


lab4_batch_predict()
