from datetime import datetime
from airflow.sdk import dag, task


@dag(dag_id="train_iris_mlflow", schedule=None, start_date=datetime(2026, 1, 1), catchup=False, tags=["lab"])
def train_iris_mlflow():

    @task
    def train(n_estimators: int = 100, max_depth: int = 3) -> str:
        import mlflow, mlflow.sklearn
        from sklearn.datasets import load_iris
        from sklearn.ensemble import RandomForestClassifier
        from sklearn.metrics import accuracy_score
        from sklearn.model_selection import train_test_split

        mlflow.set_experiment("airflow-iris")   # URI + credentials come from the container env
        X, y = load_iris(return_X_y=True, as_frame=True)
        X_tr, X_te, y_tr, y_te = train_test_split(X, y, test_size=0.2, random_state=42, stratify=y)
        params = {"n_estimators": n_estimators, "max_depth": max_depth, "random_state": 42}

        from lab_common import git_tags         # commit GitLab du DAG -> tags MLflow
        with mlflow.start_run(run_name="rf-from-airflow", tags=git_tags()) as run:
            model = RandomForestClassifier(**params).fit(X_tr, y_tr)
            mlflow.log_params(params)
            mlflow.log_metric("accuracy", accuracy_score(y_te, model.predict(X_te)))
            mlflow.sklearn.log_model(
                model, name="model", input_example=X_te.head(3),
                registered_model_name="iris-rf",
                skops_trusted_types=["sklearn.tree._tree.Tree"],
            )
            return run.info.run_id

    train()


train_iris_mlflow()
