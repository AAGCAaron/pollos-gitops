#!/usr/bin/env bash
# Quita del clúster de clase lo que choca con pollos-gitops. Se corre UNA vez en
# el master, ANTES de instalar Argo CD.
#
#   - Namespaces de los laboratorios (dev, prod, bootcamp, mi-app...).
#   - "monitoring" de la clase: Prometheus, Loki, promtail y un node-exporter
#     que ocupa el puerto 9100 de cada nodo (el de kube-prometheus-stack no
#     podría arrancar). Sus PVC son de nfs-csi con política Delete.
#   - La marca "default" de la StorageClass nfs-csi (la default será nfs-client).
#
# Uso: ./master-limpiar-clase.sh [--si]     (--si: sin pedir confirmación)
set -euo pipefail
source "$(dirname "$0")/lib.sh"

NS_CLASE=(dev prod bootcamp mi-app clase2 demo monitoring)

if kubectl get ns argocd >/dev/null 2>&1; then
  falla "Ya existe el namespace argocd: el clúster ya arrancó con GitOps. No borres 'monitoring' a mano."
fi

BORRAR=()
for ns in "${NS_CLASE[@]}"; do
  kubectl get ns "$ns" >/dev/null 2>&1 && BORRAR+=("$ns")
done

info "Namespaces de la clase"
if (( ${#BORRAR[@]} == 0 )); then
  ok "No queda ninguno"
else
  for ns in "${BORRAR[@]}"; do
    echo "      $ns: $(kubectl get all -n "$ns" --no-headers 2>/dev/null | wc -l) recursos, $(kubectl get pvc -n "$ns" --no-headers 2>/dev/null | wc -l) PVC"
  done
  if [[ "${1:-}" != "--si" ]]; then
    read -r -p "  ¿Borrar estos namespaces y todo su contenido? [s/N] " r
    [[ "$r" =~ ^[sS]$ ]] || falla "Cancelado"
  fi
  kubectl delete ns "${BORRAR[@]}" --timeout=180s
  ok "Borrados"
fi

info "StorageClass default"
for sc in $(kubectl get sc -o name); do
  if [[ "$(kubectl get "$sc" -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}')" == "true" \
        && "$sc" != "storageclass.storage.k8s.io/nfs-client" ]]; then
    kubectl annotate "$sc" storageclass.kubernetes.io/is-default-class- >/dev/null
    ok "Quitada la marca default de ${sc#*/}"
  fi
done
kubectl get sc

info "Lo que queda fuera de kube-system"
kubectl get ns --no-headers | awk '{print "      " $1}'
