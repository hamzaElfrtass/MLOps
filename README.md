# Lab MLOps : MLflow + Airflow + Keycloak + GitLab (Podman)

Configuration prête à déployer du lab **MLflow 3.18.0 + Airflow 3.4.0 + Keycloak 26.8.1**, avec connexion SSO Keycloak sur les interfaces. En option, **GitLab CE 19.6** s'ajoute au lab, avec SSO Keycloak lui aussi (section 7). Le lab est livré **sans DAG** et **sans lien** entre GitLab, Airflow et MLflow : c'est à vous de les construire. Tout tourne dans Podman (mode root) sur une VM Linux, et se pilote avec quelques scripts.

| Service | Port par défaut | Connexion |
|---|---|---|
| MLflow | `5000` | Keycloak : `labadmin` |
| Airflow | `8080` | Keycloak : `labadmin` |
| Keycloak (console admin) | `8180` → `/admin` | `admin` / `KC_ADMIN_PASSWORD` |
| Modèle servi (optionnel, `serve.sh`) | `5001` | aucune |
| GitLab (optionnel) | `8929` | Keycloak : `labadmin` (admin GitLab), ou `root` / `GITLAB_ROOT_PASSWORD` |

```
.
├── .env.example          # modèle de configuration (IP, ports, versions, secrets)
├── containers/           # Containerfiles : mlflow (OIDC), airflow (+mlflow, sklearn, keycloak), serve
├── dags/                 # vide : vos DAGs (monté dans Airflow sur /opt/airflow/dags)
└── scripts/
    ├── bootstrap-vm.sh   # installe Podman & co sur une VM neuve
    ├── gen-env.sh        # crée .env avec des secrets aléatoires
    ├── up.sh             # démarre / termine le démarrage (relançable)
    ├── set-bot-token.sh  # enregistre le jeton MLflow du compte de service
    ├── airflow-roles.sh  # rôles Airflow dans Keycloak (corrige les 403)
    ├── mlflow-admin.sh   # rend labadmin admin MLflow (corrige « You do not have permission »)
    ├── gitlab-up.sh      # ajoute GitLab CE (SSO Keycloak, labadmin admin GitLab)
    ├── gitlab-runner.sh  # runner GitLab CI (exécuteur docker via le socket Podman)
    ├── status.sh  down.sh  reset.sh  open-firewall.sh  serve.sh
    └── lab-helpers.sh    # raccourcis shell (labpy, afrun, afwait, aflog, kc)
```

---

## 0. Prérequis de la VM

- **OS** : Ubuntu 24.04, Debian 12, ou Rocky/Alma/RHEL 9 (il faut Podman ≥ 4 ; Ubuntu 22.04 est trop ancien).
- **Ressources** : 4 vCPU, 8 Go de RAM et 30 Go de disque au minimum. **Avec GitLab : 12 Go de RAM et 50 Go de disque** (GitLab CE seul consomme ~3-4 Go).
- **Accès sortant** vers `docker.io`, `ghcr.io`, `quay.io` et `pypi.org` (images et paquets pip). Derrière un proxy, configurez `HTTP(S)_PROXY` pour Podman avant de commencer.
- Un accès **SSH** à la VM.

## 1. Cloner le dépôt sur la VM

```bash
ssh user@IP_DE_LA_VM
sudo -i                                  # le lab tourne en root
git clone https://github.com/hamzaElfrtass/MLOps.git
cd MLOps
```

## 2. Préparer la VM (une seule fois)

```bash
./scripts/bootstrap-vm.sh
```

Le script installe `podman`, `netavark`/`aardvark-dns` (pour le DNS entre conteneurs), `git`, `curl` et `openssl`. Il active aussi `podman-restart.service`, qui relance les conteneurs au redémarrage, puis teste un conteneur.

## 3. Configurer (`.env`)

Choisissez **comment votre navigateur va joindre le lab** :

| Mode | Quand l'utiliser | Commande |
|---|---|---|
| **A. Accès direct** | Votre PC voit l'IP de la VM (LAN, VPN, ZeroTier…) | `./scripts/gen-env.sh` (IP détectée automatiquement) ou `./scripts/gen-env.sh --ip 10.x.x.x` |
| **B. Tunnel SSH uniquement** | Vous n'avez que SSH (éventuellement via un bastion). Rien n'est exposé sur le réseau. | `./scripts/gen-env.sh --tunnel` |

Le script crée `.env` (en `chmod 600`, et ignoré par git), génère tous les secrets et affiche les mots de passe à garder :
- `KC_ADMIN_PASSWORD` : compte `admin` de la console Keycloak ;
- `LAB_USER_PASSWORD` : comptes SSO `labadmin` (vous) et `mlflow-bot` (compte de service pour Airflow).

Vous pouvez ensuite modifier `.env` à la main (ports, versions…). Les deux variables importantes sont :
- `LAB_IP` : l'IP de la VM sur laquelle les ports sont publiés (`127.0.0.1` en mode tunnel) ;
- `LAB_HOST` : le nom ou l'IP **que le navigateur utilise**. Toutes les redirections OIDC sont construites avec cette valeur. Elle doit donc correspondre exactement à l'URL que vous tapez.

**Changer de mode après un premier démarrage** (par exemple passer du tunnel à l'accès direct) : ne relancez pas `gen-env.sh --force`, car il régénère les secrets. Modifiez seulement les deux lignes dans `.env`, puis recréez les conteneurs (les données sont conservées) :

```bash
sed -i -e 's/^LAB_IP=.*/LAB_IP=192.168.1.50/' -e 's/^LAB_HOST=.*/LAB_HOST=192.168.1.50/' .env
./scripts/open-firewall.sh        # avant up.sh : un reload firewalld casse les règles des conteneurs
./scripts/down.sh && ./scripts/up.sh
```

> ⚠️ Ne committez jamais `.env`. Seul `.env.example` (sans vrais secrets) est versionné.

## 4. Démarrer

```bash
./scripts/up.sh
```

Le premier lancement prend 5 à 10 minutes (téléchargement des images, puis build). Il démarre Keycloak, configure le realm `mlops` (groupes, clients OIDC, utilisateurs) puis démarre MLflow. Il **s'arrête ensuite volontairement** et affiche une étape manuelle :

1. Ouvrez une fenêtre de **navigation privée** sur
   `http://LAB_HOST:5000/oidc/ui/users/mlflow-bot@lab.local/tokens`
   (voir la section 5 pour joindre cette URL depuis votre PC).
2. Connectez-vous avec `mlflow-bot` / `LAB_USER_PASSWORD`.
3. Cliquez sur **Create token**, puis copiez le jeton.
4. Sur la VM :
   ```bash
   ./scripts/set-bot-token.sh 'LE_JETON'
   ```
   Le jeton est enregistré dans `.env`, puis `up.sh` est relancé et démarre Airflow. Airflow utilise ce jeton pour écrire dans MLflow.

Connectez-vous une première fois à MLflow avec `labadmin`, puis rendez-le administrateur MLflow, pour voir les expériences et modèles créés par Airflow (`mlflow-bot`) :

```bash
./scripts/mlflow-admin.sh
```

À la fin, `up.sh` affiche les URLs. Vérifiez avec :

```bash
./scripts/status.sh
```

## 5. Accéder aux interfaces à distance

### Mode A : accès direct

Ouvrez `http://LAB_IP:5000`, `http://LAB_IP:8080` et `http://LAB_IP:8180/admin`. Si un pare-feu est actif sur la VM, ouvrez les ports avec :

```bash
./scripts/open-firewall.sh      # ou OPEN_FIREWALL=true dans .env
```

Avec ZeroTier ou un autre VPN, mettez l'IP du VPN dans `LAB_IP` et `LAB_HOST`. Les ports ne sont alors publiés que sur cette interface.

### Mode B : tunnel SSH

1. **Sur votre PC**, faites pointer le nom `mlops.lab` vers votre propre machine :
   - Windows (PowerShell **administrateur**) :
     ```powershell
     Add-Content C:\Windows\System32\drivers\etc\hosts "127.0.0.1 mlops.lab"
     ```
   - Linux/macOS : `echo "127.0.0.1 mlops.lab" | sudo tee -a /etc/hosts`
2. **Ouvrez le tunnel** et laissez la fenêtre ouverte :
   ```bash
   ssh -N -L 5000:127.0.0.1:5000 -L 8080:127.0.0.1:8080 -L 8180:127.0.0.1:8180 user@IP_DE_LA_VM
   # avec GitLab, ajoutez : -L 8929:127.0.0.1:8929
   # via un bastion :
   ssh -N -J user@BASTION -L 5000:127.0.0.1:5000 -L 8080:127.0.0.1:8080 -L 8180:127.0.0.1:8180 user@IP_DE_LA_VM
   ```
3. Ouvrez `http://mlops.lab:5000`, `http://mlops.lab:8080` et `http://mlops.lab:8180/admin`.

> Les ports locaux doivent être **les mêmes** que ceux de la VM, sinon les redirections Keycloak cassent. Si le port 8080 est déjà pris sur votre PC, changez `AIRFLOW_PORT` dans `.env` puis faites `./scripts/down.sh && ./scripts/up.sh`.

**Pourquoi un nom (`mlops.lab`) et pas `localhost` ?** Le navigateur et les conteneurs doivent utiliser la même URL Keycloak. Sur votre PC, `mlops.lab` pointe vers le tunnel. Dans Podman, `mlops.lab` est un alias réseau du conteneur Keycloak.

## 6. Vos DAGs

Le dossier `dags/` du dépôt est vide et monté dans Airflow (`/opt/airflow/dags`). Un fichier `.py` déposé dedans apparaît dans Airflow en moins d'une minute. Airflow a déjà les variables `MLFLOW_TRACKING_URI`, `MLFLOW_TRACKING_USERNAME` et `MLFLOW_TRACKING_PASSWORD` : un DAG peut donc écrire dans MLflow directement.

## 7. GitLab (optionnel)

GitLab CE s'ajoute au lab une fois Keycloak démarré :

```bash
./scripts/gitlab-up.sh          # 5 à 10 min la première fois
```

Le script :
1. génère `GITLAB_ROOT_PASSWORD` et `GITLAB_CLIENT_SECRET` dans `.env` (s'ils manquent) ;
2. crée le client OIDC `gitlab` dans Keycloak ;
3. démarre le conteneur `gitlab` (image `gitlab/gitlab-ce`, volumes `gitlab-config`, `gitlab-logs`, `gitlab-data`) ;
4. crée un jeton API pour `root` (`GITLAB_ADMIN_TOKEN` dans `.env`) ;
5. crée l'utilisateur `labadmin` (admin GitLab), déjà lié à son compte Keycloak.

Il ne crée **aucun dépôt** et ne relie GitLab **ni à Airflow ni à MLflow**. Ouvrez `http://LAB_HOST:8929`, cliquez sur **Keycloak** et connectez-vous avec `labadmin`. Pour cloner depuis votre PC, créez un jeton personnel : *Preferences → Access tokens*.

**CI (optionnel).** Pour exécuter les pipelines (`.gitlab-ci.yml`) de vos projets, lancez un runner d'instance :

```bash
./scripts/gitlab-runner.sh       # active podman.socket, enregistre un runner d'instance, démarre gitlab-runner
```

Les jobs tournent dans des conteneurs Podman sur le réseau `mlops`, et peuvent donc joindre `http://gitlab:8929` et `http://mlflow:5000`.

**Pourquoi les endpoints OIDC sont listés à la main.** Keycloak est en HTTP dans le lab, et la découverte OIDC de GitLab force HTTPS. Avec un Keycloak en HTTPS (OpenShift), `discovery: true` suffit.

## 8. Exploitation

| Action | Commande |
|---|---|
| État + santé | `./scripts/status.sh` |
| Logs | `podman logs --tail 50 mlflow` (ou `airflow`, `keycloak`, `gitlab`) |
| Arrêter (données conservées) | `./scripts/down.sh` |
| Redémarrer / appliquer un changement de `.env` | `./scripts/down.sh && ./scripts/up.sh` |
| Tout effacer (runs, modèles, utilisateurs) | `./scripts/reset.sh` (ou `--yes` sans question) |
| Mettre à jour la config depuis GitHub | `git pull && ./scripts/down.sh && ./scripts/up.sh` |

Les données sont dans les volumes Podman `mlflow-data`, `airflow-home` et `keycloak-data` (plus `gitlab-config`, `gitlab-logs`, `gitlab-data` et `gitlab-runner-config` avec GitLab). `down.sh` les conserve, et le jeton MLflow reste valide.

## 9. Dépannage

| Symptôme | Solution |
|---|---|
| `Network is unreachable` pendant un build | Les builds utilisent déjà `--network host`. Vérifiez l'accès à `pypi.org` ou le proxy. |
| `Invalid redirect uri` / boucle de connexion | L'URL du navigateur ne correspond pas à `LAB_HOST:PORT`. Corrigez `.env`, puis `down.sh && up.sh`. |
| MLflow refuse l'hôte (`Invalid Host header`) | Même cause : `LAB_HOST` doit être exactement le nom ou l'IP tapé dans le navigateur. |
| Airflow affiche le login intégré | Le conteneur n'a pas été lancé par `up.sh`. Faites `down.sh && up.sh`. |
| Airflow : 403 Forbidden / page Dags inaccessible | `./scripts/airflow-roles.sh`, puis **Logout** dans Airflow et reconnexion avec `labadmin` (pas `mlflow-bot`). |
| `MLFLOW_BOT_TOKEN rejected` | Créez un nouveau jeton (étape 4), puis `./scripts/set-bot-token.sh`. |
| `No module named 'skops'` | Reconstruisez l'image : `down.sh && up.sh` (`skops` est dans le Containerfile). |
| Un DAG n'apparaît pas | `podman exec airflow airflow dags list-import-errors`. |
| Port 8080 refusé pendant ~1 min | Airflow démarre encore : `podman logs --tail 30 airflow`. |
| Les conteneurs ne redémarrent pas après un reboot | `systemctl enable --now podman-restart.service`. Avec ZeroTier, ajoutez `After=zerotier-one.service` via `systemctl edit podman-restart.service`. |
| `up.sh` attend sans fin / `curl` ne répond plus après `firewall-cmd --reload` | Le reload efface les règles NAT de Podman : `podman network reload --all` (`open-firewall.sh` le fait déjà). |
| `Invalid user credentials [invalid_grant]` à l'étape realm | Le mot de passe admin est figé dans le volume `keycloak-data` au 1er démarrage et ne correspond plus à `.env`. Remettez l'ancien, ou repartez de zéro : `./scripts/reset.sh && ./scripts/up.sh`. |
| MLflow : « You do not have permission to access this resource » | Si `podman logs mlflow \| grep 'Blocked cross-origin'` affiche des lignes : `podman rm -f mlflow` puis `./scripts/up.sh` (ajoute `--cors-allowed-origins`). Sinon : `./scripts/mlflow-admin.sh`, **Logout** et reconnexion. |
| GitLab : `502` ou page « Waiting for GitLab » | GitLab démarre encore (2-5 min) : `podman logs --tail 30 gitlab`. |
| GitLab : bouton Keycloak → retour sur la page de login | `podman exec gitlab grep openid_connect /var/log/gitlab/gitlab-rails/application_json.log \| tail -3`. Le plus souvent `LAB_HOST` ne correspond pas à l'URL tapée : corrigez `.env`, puis `podman rm -f gitlab && ./scripts/up.sh`. |
| Pipeline GitLab bloqué en *pending* | Aucun runner : `./scripts/gitlab-runner.sh`. |
| Pas de DNS entre conteneurs | `podman info --format '{{.Host.NetworkBackend}}'` doit afficher `netavark` (voir `bootstrap-vm.sh`). |

## Sécurité

- C'est un **lab** : Keycloak tourne en `start-dev` en HTTP, MLflow utilise SQLite et GitLab est en HTTP. N'exposez pas ces ports sur Internet. Préférez le tunnel SSH ou un VPN.
- Les ports sont publiés uniquement sur `LAB_IP`. Podman passe par ses propres règles NAT, souvent avant firewalld, donc c'est ce binding qui limite vraiment l'exposition.
- Les secrets sont générés sur la VM et restent dans `.env`. Le dépôt n'en contient aucun.

Références : [GitLab OIDC](https://docs.gitlab.com/administration/auth/oidc/), [MLflow SSO](https://mlflow.org/docs/latest/self-hosting/security/sso/), [mlflow-oidc-auth](https://github.com/mlflow-oidc/mlflow-oidc-auth/blob/main/docs/configuration.md), [Airflow Keycloak auth manager](https://airflow.apache.org/docs/apache-airflow-providers-keycloak/stable/auth-manager/setup/config.html), [MLflow allowed hosts](https://mlflow.org/docs/latest/self-hosting/security/network/).
