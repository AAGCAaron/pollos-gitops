#!/usr/bin/env bash
# Revisa que el clúster esté listo para aplicar Argo CD y apps/root.yaml.
# Solo lee: no cambia nada. Se corre en el master.
#
# Uso: ./verificar.sh       (sale con código 1 si algo obligatorio falla)
set -uo pipefail
source "$(dirname "$0")/lib.sh"
requiere MASTER_IP NFS_RUTA

FALLAS=0
mal() { printf '  \033[31mXX\033[0m  %s\n' "$*"; FALLAS=$((FALLAS + 1)); }

info "Nodos"
kubectl get nodes -o wide | sed 's/^/      /'
LISTOS="$(kubectl get nodes --no-headers | awk '$2=="Ready"' | wc -l)"
(( LISTOS >= 3 )) && ok "$LISTOS nodos Ready" || mal "$LISTOS nodos Ready (la rúbrica pide 3)"

for n in $(kubectl get nodes -o name); do
  presion="$(kubectl get "$n" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type} {end}' | sed 's/Ready//')"
  [[ -z "${presion// /}" ]] || mal "${n#*/}: $presion"
done

info "Memoria asignable (requests del stack: ~5.8 GiB normal, ~8.3 GiB en picos; README.md)"
TOTAL_KI=0
while read -r nombre mem taint; do
  ki="${mem%Ki}"
  if [[ "$taint" == *node-role.kubernetes.io/control-plane* ]]; then
    echo "      $nombre: $((ki / 1024)) MiB (control plane, no recibe pods)"
  else
    echo "      $nombre: $((ki / 1024)) MiB"
    TOTAL_KI=$((TOTAL_KI + ki))
  fi
done < <(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name} {.status.allocatable.memory} {.spec.taints[*].key}{"\n"}{end}')
TOTAL_GI=$((TOTAL_KI / 1024 / 1024))
(( TOTAL_GI >= 9 )) && ok "Workers: ~${TOTAL_GI} GiB (alcanza; mide el consumo real con kubectl top)" \
  || aviso "Workers: ~${TOTAL_GI} GiB. No alcanza para los picos: bájale requests o dale más RAM a los workers"

info "StorageClass"
DEFAULTS="$(kubectl get sc -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name} {end}')"
case "$(wc -w <<<"$DEFAULTS")" in
  0) aviso "Ninguna default todavía (nfs-client llega con Argo CD)" ;;
  1) ok "Default: $DEFAULTS" ;;
  *) mal "Varias default: $DEFAULTS (corre master-limpiar-clase.sh)" ;;
esac

info "NFS"
if showmount -e "$MASTER_IP" 2>/dev/null | grep -q "^$NFS_RUTA "; then
  ok "$MASTER_IP exporta $NFS_RUTA"
else
  mal "$MASTER_IP no exporta $NFS_RUTA (corre master-nfs.sh)"
fi
USO="$(df --output=pcent "$NFS_RUTA" 2>/dev/null | tail -1 | tr -dc 0-9)"
[[ -n "$USO" ]] && { (( USO < 70 )) && ok "Disco del export al ${USO}%" || aviso "Disco del export al ${USO}%"; }

info "Restos de la clase"
for ns in dev prod bootcamp mi-app clase2 demo; do
  kubectl get ns "$ns" >/dev/null 2>&1 && mal "Sigue el namespace $ns (corre master-limpiar-clase.sh)"
done
if ! kubectl get ns argocd >/dev/null 2>&1 && kubectl get ns monitoring >/dev/null 2>&1; then
  mal "Sigue el 'monitoring' de la clase (corre master-limpiar-clase.sh)"
fi
ok "Revisado"

info "Siguiente pieza"
if kubectl get ingressclass --no-headers 2>/dev/null | grep -q .; then
  ok "Hay IngressClass: $(kubectl get ingressclass -o name | sed 's#.*/##' | paste -sd' ')"
else
  aviso "Sin Ingress controller: mueve infra/opcional/ingress-nginx.yaml a apps/plataforma/ antes de root.yaml"
fi
if kubectl get ns argocd >/dev/null 2>&1; then
  ok "Argo CD ya instalado"
else
  aviso "Argo CD no instalado: sigue el README de pollos-gitops, \"Arranque del clúster\""
fi

echo
if (( FALLAS )); then
  printf '\033[1;31m%d falla(s)\033[0m\n' "$FALLAS"; exit 1
fi
printf '\033[1;32mListo para Argo CD\033[0m\n'
