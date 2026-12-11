"""Shared helpers for the use-case labs. Heavy imports stay inside functions."""
from pathlib import Path

EXPERIMENT = "lab-iris"
MODEL = "iris-lab"
DATA = Path("/opt/airflow/data")
TRUSTED = ["sklearn.tree._tree.Tree"]          # skops: needed for tree models
FEATURES = ["sepal length (cm)", "sepal width (cm)", "petal length (cm)", "petal width (cm)"]


def reference():
    """Training baseline: iris, written once to DATA/reference.csv."""
    import pandas as pd
    from sklearn.datasets import load_iris
    f = DATA / "reference.csv"
    if not f.exists():
        DATA.mkdir(parents=True, exist_ok=True)
        load_iris(as_frame=True).frame.to_csv(f, index=False)
    return pd.read_csv(f)


def make_batch(n=60, shift=0.0, seed=None):
    """Simulate a new labelled batch. shift (cm) moves petal features = drift."""
    from datetime import datetime
    import numpy as np
    b = reference().sample(n=n, replace=True, random_state=seed).reset_index(drop=True)
    b[FEATURES] += np.random.default_rng(seed).normal(0, 0.1, (n, len(FEATURES)))
    b[["petal length (cm)", "petal width (cm)"]] += shift
    (DATA / "incoming").mkdir(parents=True, exist_ok=True)
    f = DATA / "incoming" / f"batch_{datetime.now():%Y%m%d_%H%M%S_%f}.csv"
    b.round(2).to_csv(f, index=False)
    return str(f)


def batches():
    return sorted((DATA / "incoming").glob("batch_*.csv"))


def dataset():
    """Reference + every incoming batch (labels included)."""
    import pandas as pd
    return pd.concat([reference(), *[pd.read_csv(f) for f in batches()]], ignore_index=True)


def split():
    from sklearn.model_selection import train_test_split
    df = dataset()
    return train_test_split(df[FEATURES], df["target"], test_size=0.25,
                            random_state=42, stratify=df["target"])


def train_and_log(params, run_name, tags=None):
    """Train a random forest on current data, log everything, return a small dict."""
    import mlflow, mlflow.sklearn
    from sklearn.ensemble import RandomForestClassifier
    from sklearn.metrics import accuracy_score, f1_score
    mlflow.set_experiment(EXPERIMENT)
    X_tr, X_te, y_tr, y_te = split()
    with mlflow.start_run(run_name=run_name, tags=tags or {}) as run:
        model = RandomForestClassifier(random_state=42, **params).fit(X_tr, y_tr)
        pred = model.predict(X_te)
        acc = float(accuracy_score(y_te, pred))
        mlflow.log_params(params)
        mlflow.log_metrics({"accuracy": acc, "f1_macro": f1_score(y_te, pred, average="macro"),
                            "n_train": len(X_tr)})
        info = mlflow.sklearn.log_model(model, name="model", input_example=X_te.head(3),
                                        skops_trusted_types=TRUSTED)
        mlflow.set_tag("model_uri", info.model_uri)
        return {"run_id": run.info.run_id, "model_uri": info.model_uri, "accuracy": acc}


def evaluate(model_uri):
    """Accuracy of any model URI on today's holdout (same split for everyone)."""
    import mlflow
    from sklearn.metrics import accuracy_score
    _, X_te, _, y_te = split()
    return float(accuracy_score(y_te, mlflow.pyfunc.load_model(model_uri).predict(X_te)))
