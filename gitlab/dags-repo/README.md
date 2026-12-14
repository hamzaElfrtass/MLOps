# DAGs du lab MLOps

Ce dépôt est **la source des DAGs d'Airflow**. Airflow le lit avec un `GitDagBundle`
(branche `main`, dossier `dags/`) et vérifie toutes les 30 s s'il y a un nouveau commit.

- Un commit sur `main` apparaît dans Airflow en moins d'une minute.
- Chaque exécution de DAG est liée à la version (le commit) avec laquelle elle a démarré.
- Les runs MLflow lancés par ces DAGs portent le commit (`mlflow.source.git.commit`)
  et un lien vers ce commit dans GitLab (tag `gitlab.commit_url`).

Flux conseillé : branche → merge request → pipeline `dags-lint` vert → merge dans `main`.
