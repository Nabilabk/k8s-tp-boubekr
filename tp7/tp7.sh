#!/usr/bin/env bash
# TP7 Kubernetes « Packaging Helm et sécurité » — Nabila Boubekr (GL ENSAH)
# Utilisation : ./tp7.sh 0 | A | B | B-psa | C | defi
# Les sorties utiles au compte rendu sont enregistrées dans ./sorties/
set -u
mkdir -p sorties
step() { echo; echo "===== $* ====="; }

case "${1:-}" in

0)  # Préparation : cluster kind + Envoy Gateway + image de l'API (déjà faits au TP6)
    step "Cluster et contexte"
    kind version; helm version; kubectl get nodes -o wide
    step "Image de l'API chargée dans kind"
    kind load docker-image ensah/api:1.0 --name "${KIND_CLUSTER:-kind}"
    step "Gateway partagée : accepter les routes des autres namespaces"
    kubectl apply -f gateway.yaml
    kubectl wait --for=condition=Programmed gateway/eg -n default --timeout=120s
    ;;

A)  # Partie A : chart Helm
    step "helm lint";      helm lint ./ensah-app -f values-dev.yaml | tee sorties/helm-lint.txt
    step "helm template";  helm template app-dev ./ensah-app -f values-dev.yaml -n dev > sorties/rendu-dev.yaml
                           helm template app-prod ./ensah-app -f values-prod.yaml -n prod > sorties/rendu-prod.yaml
                           echo "rendu écrit dans sorties/rendu-*.yaml"
    step "install dev";    helm install app-dev  ./ensah-app -f values-dev.yaml  -n dev  --create-namespace
    step "install prod";   helm install app-prod ./ensah-app -f values-prod.yaml -n prod --create-namespace
    kubectl rollout status deploy/api -n dev --timeout=180s
    kubectl rollout status deploy/api -n prod --timeout=180s
    kubectl get pods,svc,pvc,httproute -n dev  | tee sorties/dev-resources.txt
    kubectl get pods,svc,pvc,httproute -n prod | tee sorties/prod-resources.txt
    step "upgrade dev (api.replicas=2)"
    helm upgrade app-dev ./ensah-app -f values-dev.yaml --set api.replicas=2 -n dev
    kubectl rollout status deploy/api -n dev --timeout=120s
    kubectl get deploy api -n dev
    step "history";        helm history app-dev -n dev | tee sorties/helm-history-avant-rollback.txt
    step "rollback vers 1"; helm rollback app-dev 1 -n dev
    sleep 5; kubectl get deploy api -n dev
    helm history app-dev -n dev | tee sorties/helm-history-apres-rollback.txt
    helm list -A | tee sorties/helm-list.txt
    ;;

B)  # Partie B : RBAC
    kubectl apply -f rbac-lecteur.yaml
    SA=system:serviceaccount:dev:lecteur
    {
      echo "\$ kubectl auth can-i list pods -n dev --as=$SA";     kubectl auth can-i list pods -n dev --as=$SA
      echo "\$ kubectl auth can-i delete pods -n dev --as=$SA";   kubectl auth can-i delete pods -n dev --as=$SA
      echo "\$ kubectl auth can-i list secrets -n dev --as=$SA";  kubectl auth can-i list secrets -n dev --as=$SA
      echo "\$ kubectl get pods -n prod --as=$SA";                kubectl get pods -n prod --as=$SA 2>&1
      echo "\$ kubectl logs deploy/api -n dev --tail=3 --as=$SA"; kubectl logs deploy/api -n dev --tail=3 --as=$SA 2>&1
    } | tee sorties/auth-can-i.txt
    ;;

B-psa)  # Partie B : Pod Security Admission "restricted" sur prod
    step "Ce que restricted refuserait (dry-run, rien n'est modifié)"
    kubectl label --dry-run=server --overwrite ns prod pod-security.kubernetes.io/enforce=restricted
    step "Activation"
    kubectl label --overwrite ns prod pod-security.kubernetes.io/enforce=restricted
    step "Redéploiement SANS durcissement (comme au TP6) -> refusé"
    helm upgrade app-prod ./ensah-app -f values-prod.yaml -n prod --set securite.enabled=false
    sleep 10
    kubectl get events -n prod --field-selector reason=FailedCreate | tee sorties/psa-refus.txt
    step "Redéploiement AVEC durcissement -> accepté"
    helm upgrade app-prod ./ensah-app -f values-prod.yaml -n prod
    kubectl rollout status deploy/api -n prod --timeout=180s
    kubectl rollout status deploy/frontend -n prod --timeout=180s
    kubectl get pods -n prod | tee sorties/psa-ok.txt
    kubectl get pod -n prod -l app=api -o jsonpath='{.items[0].spec.containers[0].securityContext}' ; echo
    ;;

C)  # Partie C : NetworkPolicies (dans un 2e terminal : port-forward vers Envoy, voir README)
    pirate() { kubectl run "pirate-$RANDOM" -n dev --rm -i --restart=Never --image=busybox:1.36 -- nc -zv -w 3 postgres 5432 2>&1; }
    app()    { curl -s -m 5 -H "Host: dev.ensah.local" http://localhost:8888/api/visites || echo "pas de réponse"; echo; }
    step "4. Avant : un Pod quelconque joint la base";  { echo "# avant"; pirate; } | tee sorties/netpol.txt
    step "5. Refus par défaut";  kubectl apply -f networkpolicies/01-default-deny-ingress.yaml
    sleep 3; { echo "# après default-deny : application"; app; } | tee -a sorties/netpol.txt
    step "6. Politiques nécessaires"
    kubectl apply -f networkpolicies/02-postgres-from-api.yaml -f networkpolicies/03-api-frontend-from-gateway.yaml
    kubectl get networkpolicy -n dev | tee -a sorties/netpol.txt
    sleep 3
    step "7. Vérification"
    { echo "# pirate après politiques"; pirate; echo "# application via le Gateway"; app; } | tee -a sorties/netpol.txt
    ;;

C-egress)  # Question 3 (optionnel)
    kubectl apply -f networkpolicies/04-api-egress.yaml
    kubectl exec -n dev deploy/api -- python -c "import socket;print(socket.gethostbyname('postgres'))"
    kubectl exec -n dev deploy/api -- python -c "import urllib.request;urllib.request.urlopen('http://example.com',timeout=3)" \
      && echo "sortie internet AUTORISÉE" || echo "sortie internet BLOQUÉE (attendu)"
    ;;

defi)  # Défi : values.schema.json
    { echo "\$ helm lint ./ensah-app";                          helm lint ./ensah-app
      echo "\$ helm lint ./ensah-app --set api.replicas=0";     helm lint ./ensah-app --set api.replicas=0
      echo "\$ helm lint ./ensah-app --set-string api.image.tag=\"\""; helm lint ./ensah-app --set-string api.image.tag=""
    } 2>&1 | tee sorties/defi-schema.txt
    ;;

*)  echo "usage : $0 0 | A | B | B-psa | C | C-egress | defi"; exit 1 ;;
esac
