# TP7 Kubernetes « Packaging Helm et sécurité »

**Nabila Boubekr** · GI3-GL · ENSA Al Hoceima · 2026/2027

On reprend l'application 3-tiers du TP6 (nginx → API Flask → PostgreSQL, exposée par Envoy Gateway). Ce TP la transforme en chart Helm paramétrable par environnement, puis la sécurise avec RBAC, des conteneurs non privilégiés et des NetworkPolicies.

## Contenu du dossier

```
tp7/
├── ensah-app/                  # le chart Helm
│   ├── Chart.yaml
│   ├── values.yaml             # valeurs par défaut
│   ├── values.schema.json      # défi : validation des valeurs
│   └── templates/
│       ├── _helpers.tpl        # labels + securityContext communs
│       ├── secret.yaml         # identifiants PostgreSQL
│       ├── postgres.yaml       # StatefulSet + Service headless
│       ├── api.yaml            # Deployment + Service (durci)
│       ├── frontend.yaml       # ConfigMap HTML + Deployment + Service
│       ├── httproute.yaml      # route vers la Gateway partagée
│       └── NOTES.txt
├── values-dev.yaml             # 1 réplica, 1Gi
├── values-prod.yaml            # 3 réplicas, 5Gi, limites plus hautes
├── gateway.yaml                # Gateway "eg" du TP6, ouverte aux routes de dev et prod
├── rbac-lecteur.yaml           # ServiceAccount + Role + RoleBinding
├── networkpolicies/
│   ├── 01-default-deny-ingress.yaml
│   ├── 02-postgres-from-api.yaml
│   ├── 03-api-frontend-from-gateway.yaml
│   └── 04-api-egress.yaml      # question 3
└── tp7.sh                      # commandes du TP, partie par partie
```

## Prérequis (déjà en place depuis le TP6)

- Cluster **kind ≥ 0.24**. Cette version applique les NetworkPolicies sans CNI supplémentaire. Vérifier avec `kind version`.
- **Envoy Gateway** installé (namespace `envoy-gateway-system`).
- Image `ensah/api:1.0` construite à partir de `tp6/api/`.
- **Helm 3** installé (WSL : `curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash`).

Pour libérer de la RAM, supprimer l'ancienne application du TP6 dans `default` sans toucher à la Gateway :

```bash
kubectl delete -f ../tp6/api.yaml -f ../tp6/frontend.yaml
kubectl delete httproute app -n default
kubectl delete -f ../tp5/postgres.yaml        # si elle tourne encore
```

```bash
./tp7.sh 0      # charge l'image dans kind et ouvre la Gateway aux autres namespaces
```

**Accès à l'application :** ouvrir un 2ᵉ terminal et le laisser tourner :

```bash
export ENVOY_SERVICE=$(kubectl get svc -n envoy-gateway-system \
  --selector=gateway.envoyproxy.io/owning-gateway-namespace=default,gateway.envoyproxy.io/owning-gateway-name=eg \
  -o jsonpath='{.items[0].metadata.name}')
kubectl -n envoy-gateway-system port-forward service/${ENVOY_SERVICE} 8888:80
```

Les deux environnements partagent une même Gateway. On les distingue par le nom d'hôte :

```bash
curl -H "Host: dev.ensah.local"  http://localhost:8888/api/visites
curl -H "Host: prod.ensah.local" http://localhost:8888/api/visites
```

Pour une capture dans le navigateur, ajouter `127.0.0.1 dev.ensah.local prod.ensah.local` au fichier `C:\Windows\System32\drivers\etc\hosts` (en administrateur). Ouvrir ensuite `http://dev.ensah.local:8888`.

---

## Partie A : chart Helm — `./tp7.sh A`

Le chart reprend les manifestes du TP6. Les valeurs en dur sont remplacées par des variables :

| Variable | Utilisée dans |
|---|---|
| `{{ .Values.api.image.tag }}` | image de l'API |
| `{{ .Values.api.replicas }}` | `replicas` du Deployment api |
| `{{ .Values.postgres.storage }}` | taille du volume (volumeClaimTemplates) |
| `{{ .Release.Name }}` | nom du Secret (`app-dev-db-cred`), de la route, label `app.kubernetes.io/instance` |

Les noms des Services (`api`, `frontend`, `postgres`) restent fixes. C'est voulu : l'API joint la base via `DB_HOST=postgres`, et le test de la partie C utilise aussi le nom `postgres`. Comme chaque release a son propre namespace, il n'y a pas de conflit de noms.

| | dev | prod |
|---|---|---|
| Réplicas API / frontend | 1 / 1 | 3 / 3 |
| Volume PostgreSQL | 1Gi | 5Gi |
| Limites API | 500m / 256Mi | 1 CPU / 512Mi |
| Hôte | dev.ensah.local | prod.ensah.local |

Le script lance `helm lint`, `helm template`, les deux `helm install`, l'upgrade à 2 réplicas, `helm history` puis `helm rollback app-dev 1`. Après le rollback, `helm history` affiche une **révision 3**, dont la description est « Rollback to 1 ». L'API revient à 1 réplica.

> Remarque : `volumeClaimTemplates` est immuable. Un `helm upgrade` qui modifie `postgres.storage` serait refusé. Il faut alors désinstaller la release puis la réinstaller.

## Partie B : RBAC et sécurité des conteneurs

### RBAC — `./tp7.sh B`

Résultats attendus (enregistrés dans `sorties/auth-can-i.txt`) :

```
list pods -n dev        → yes
delete pods -n dev      → no
list secrets -n dev     → no
get pods -n prod        → Error from server (Forbidden): pods is forbidden: User
                          "system:serviceaccount:dev:lecteur" cannot list resource "pods" ... in the namespace "prod"
logs deploy/api -n dev  → fonctionne (droit sur pods/log)
```

### Durcissement + Pod Security Admission — `./tp7.sh B-psa`

L'API reçoit le `securityContext` demandé : `runAsNonRoot`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `drop: ["ALL"]`. Ce bloc ne suffit pourtant pas pour le profil **restricted**. Une fois le namespace `prod` labellisé, les éléments suivants sont refusés :

| Refusé par restricted | Correction dans le chart |
|---|---|
| API : pas de `seccompProfile` | `seccompProfile: RuntimeDefault` au niveau du Pod (helper `ensah-app.podSecurity`) |
| API : en lecture seule, gunicorn ne trouve plus de dossier temporaire | `emptyDir` monté sur `/tmp` |
| frontend : `nginx:1.27-alpine` tourne en root | image `nginxinc/nginx-unprivileged:1.27-alpine` (uid 101), qui écoute sur **8080** ; le Service garde 80 → 8080 |
| postgres : l'image démarre en root | `runAsUser/runAsGroup/fsGroup: 999` (utilisateur `postgres` de l'image), `drop ALL` ; l'image sait démarrer sans root |

Le script montre les deux cas. D'abord `--set securite.enabled=false` (les conteneurs « comme au TP6 ») : les Pods sont refusés et un événement `FailedCreate … violates PodSecurity "restricted:latest"` apparaît. Ensuite le redéploiement avec le durcissement : tous les Pods passent.

## Partie C : NetworkPolicies — `./tp7.sh C`

Le port-forward vers Envoy doit tourner dans le 2ᵉ terminal.

| Étape | Résultat attendu |
|---|---|
| 4. Pod `pirate` → `postgres:5432` | `postgres (10.244.x.x:5432) open` |
| 5. `default-deny-ingress` | `curl` ne répond plus (timeout) : plus aucun Pod de dev n'accepte de trafic |
| 6. Politiques ajoutées | `postgres-from-api`, `api-from-gateway`, `frontend-from-gateway` |
| 7. Pod `pirate` | `nc: postgres (…:5432): Connection timed out` → **bloqué** |
| 7. Application via la Gateway | `{"pod":"api-…","visites":N}` → **fonctionne** |

Seul le chemin Gateway (`envoy-gateway-system`) → frontend/API → PostgreSQL reste ouvert. Les probes du kubelet continuent de passer, parce que le trafic venant du nœud lui-même n'est pas filtré.

> Le frontend autorise le port **8080** (port du conteneur), pas 80. Une NetworkPolicy porte sur le port du Pod, pas sur celui du Service.

---

## Réponses aux questions

### 1. Role/RoleBinding ou ClusterRole/ClusterRoleBinding ?

- Un **Role** est un objet *namespacé*. Ses règles ne valent que dans son namespace (ici `lecture-pods` dans `dev`). Un **RoleBinding** donne ces droits à un sujet (utilisateur, groupe, ServiceAccount), toujours dans ce seul namespace.
- Un **ClusterRole** n'appartient à aucun namespace. Il peut décrire des droits sur des ressources *de cluster* (nodes, namespaces, PersistentVolumes, CRD…), sur des URL hors API (`/healthz`), ou sur une ressource namespacée dans *tous* les namespaces. Un **ClusterRoleBinding** accorde un ClusterRole sur tout le cluster.
- On peut aussi combiner les deux : un **RoleBinding qui pointe vers un ClusterRole**. On définit alors les droits une seule fois (par exemple le ClusterRole `view`) et on les accorde namespace par namespace.
- Dans ce TP, le Role suffit. C'est le principe du moindre privilège : `lecteur` reçoit `Forbidden` dans `prod`. Avec un ClusterRoleBinding, il aurait pu lire les Pods de tout le cluster.

### 2. Pourquoi `readOnlyRootFilesystem` peut casser une application, et comment le contourner ?

Beaucoup de programmes écrivent sur le disque au démarrage : fichiers temporaires dans `/tmp`, fichier PID, cache, sockets, logs. En lecture seule, chaque écriture échoue (`Read-only file system`), et le conteneur plante ou entre en `CrashLoopBackOff`. Dans notre API, gunicorn crée un fichier temporaire de contrôle pour chaque worker. Sans dossier inscriptible, Python lève `No usable temporary directory found` (à vérifier avec `helm upgrade … --set api.tmpVolume=false` puis `kubectl logs`).

Pour contourner le problème, on monte un volume **`emptyDir`** sur les seuls dossiers qui doivent être inscriptibles, ici `/tmp` :

```yaml
volumeMounts: [{ name: tmp, mountPath: /tmp }]
volumes:      [{ name: tmp, emptyDir: { sizeLimit: 64Mi } }]
```

Le reste de l'image reste en lecture seule, ce qui empêche de modifier le binaire ou d'y déposer un outil. On peut aussi passer à gunicorn `--worker-tmp-dir /dev/shm`, ou utiliser `emptyDir: { medium: Memory }`.

### 3. Une NetworkPolicy sans `policyTypes: ["Egress"]` limite-t-elle les sorties ?

**Non.** Quand une politique ne contient que des règles `ingress`, `policyTypes` vaut `["Ingress"]` par défaut et seules les entrées sont filtrées. Les Pods visés peuvent toujours sortir vers n'importe quelle destination (autres namespaces, Internet). Pour filtrer les sorties, il faut une politique avec `Egress` dans `policyTypes`. Dès qu'elle sélectionne un Pod, toute sortie non listée lui est interdite.

Politique egress de l'API (`networkpolicies/04-api-egress.yaml`) :

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: api-egress-dns-postgres, namespace: dev }
spec:
  podSelector: { matchLabels: { app: api } }
  policyTypes: ["Egress"]
  egress:
    - to:
        - namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: kube-system } }
          podSelector:       { matchLabels: { k8s-app: kube-dns } }
      ports: [{ protocol: UDP, port: 53 }, { protocol: TCP, port: 53 }]
    - to:
        - podSelector: { matchLabels: { app: postgres } }
      ports: [{ protocol: TCP, port: 5432 }]
```

Il ne faut pas oublier le DNS. Sans lui, l'API ne peut même plus résoudre le nom `postgres`. Le test : `./tp7.sh C-egress` (la résolution DNS fonctionne, la sortie vers Internet est bloquée).

## Défi : `values.schema.json` — `./tp7.sh defi`

Le schéma impose `api.replicas` entier **≥ 1** et `api.image.tag` chaîne **non vide** (`minLength: 1` et au moins un caractère non blanc). Il vérifie aussi le format de `postgres.storage` (`1Gi`, `500Mi`…). Helm l'applique automatiquement lors de `lint`, `template`, `install` et `upgrade`. Le texte exact du message dépend de la version de Helm :

```
$ helm lint ./ensah-app --set api.replicas=0
[ERROR] values.yaml: - api.replicas: Must be greater than or equal to 1
$ helm lint ./ensah-app --set-string api.image.tag=""
[ERROR] values.yaml: - api.image.tag: String length must be greater than or equal to 1
```

> Utiliser `--set-string` pour le tag. Avec `--set api.image.tag=1.0`, Helm lit `1.0` comme un nombre et le schéma (type string) le refuse.
