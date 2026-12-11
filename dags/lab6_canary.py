from datetime import datetime
from airflow.sdk import Asset, dag, task
import lab_common as c

CHAMPION = Asset("iris_lab_champion")
ENDPOINT = "http://iris-serve:5001/invocations"


@dag(dag_id="lab6_canary", schedule=[CHAMPION], start_date=datetime(2026, 1, 1), catchup=False, tags=["lab"])
def lab6_canary():

    @task(retries=3, retry_delay=30)
    def canary():
        import json, urllib.request
        import mlflow
        X = c.dataset()[c.FEATURES].sample(50, random_state=0)
        body = json.dumps({"dataframe_split": X.to_dict(orient="split", index=False)}).encode()
        req = urllib.request.Request(ENDPOINT, body, {"Content-Type": "application/json"})
        served = json.load(urllib.request.urlopen(req, timeout=10))["predictions"]
        local = mlflow.pyfunc.load_model(f"models:/{c.MODEL}@champion").predict(X).tolist()
        diff = sum(a != b for a, b in zip(served, local))
        print(f"{diff}/{len(local)} predictions differ from champion")
        if diff:
            raise ValueError("endpoint serves an older model: podman restart iris-serve")

    canary()


lab6_canary()
