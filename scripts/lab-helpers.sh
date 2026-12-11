# shellcheck shell=bash
# Shell helpers for the use-case labs. Load them in each new root shell:
#   source ./scripts/lab-helpers.sh
_LAB_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
set -a; . "$_LAB_REPO/.env"; set +a
DAGS="$_LAB_REPO/dags"

# python inside the airflow container, with lab_common importable and MLflow creds set
lab()   { podman exec -i -w /opt/airflow/dags airflow python -c "import lab_common as c, mlflow; cl = mlflow.MlflowClient(); $*"; }
labpy() { podman exec -i -w /opt/airflow/dags airflow python -; }
# unpause + trigger a DAG (optional JSON conf as 2nd arg)
afrun() { podman exec airflow airflow dags unpause "$1" >/dev/null; podman exec airflow airflow dags trigger "$1" ${2:+--conf "$2"} >/dev/null && echo "triggered $1"; }
# wait for the newest run of a DAG to finish
afwait() { for i in $(seq 60); do
  s=$(podman exec airflow airflow dags list-runs "$1" -o json 2>/dev/null | podman exec -i airflow python -c 'import sys,json; t=sys.stdin.read(); r=json.loads(t[t.index("["):]) if "[" in t else []; r.sort(key=lambda x: str(x.get("start_date") or "~")); print(r[-1]["state"] if r else "none")')
  echo "$1: $s"; case $s in success|failed) return;; esac; sleep 10; done; }
# last log of a task (works for mapped tasks too)
aflog() { podman exec airflow bash -c "tail -n ${3:-40} \$(ls -t \$(find /opt/airflow/logs/dag_id=$1 -path '*task_id=$2/*' -name 'attempt=*.log') | head -1)"; }
# keycloak admin CLI
kc() { podman exec -i keycloak /opt/keycloak/bin/kcadm.sh "$@"; }
echo "lab helpers loaded: lab, labpy, afrun, afwait, aflog, kc"
