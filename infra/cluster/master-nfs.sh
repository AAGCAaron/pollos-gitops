#!/usr/bin/env bash
# Servidor NFS en el master: export que usa la StorageClass nfs-client.
# Es la versión automatizada de infra/nfs/README.md §1 para cuando el NFS vive
# en el master y no en una VM aparte.
#
# node_exporter: NO se instala aquí. El DaemonSet de kube-prometheus-stack ya
# corre node-exporter en el master (puerto 9100) y mide el mismo disco del
# export; un node_exporter de systemd chocaría en ese puerto. El dashboard de
# infraestructura y DiscoArriba80 usan ese node-exporter (instance="k8s-master").
# (Si algún día el NFS va en una VM aparte, usa infra/nfs/README.md §2.)
#
# Uso, en el master: ./master-nfs.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"
requiere RED_NODOS NFS_RUTA MASTER_IP

info "Export $NFS_RUTA para $RED_NODOS"
rpm -q nfs-utils >/dev/null || dnf install -y -q nfs-utils
mkdir -p "$NFS_RUTA"
chmod 777 "$NFS_RUTA"
# sync + no_root_squash: Postgres sobre NFS (AGENTS.md §7).
echo "$NFS_RUTA $RED_NODOS(rw,sync,no_subtree_check,no_root_squash)" > /etc/exports.d/pollos.exports
systemctl enable --now nfs-server >/dev/null 2>&1
exportfs -ra
ok "$(exportfs -v | grep -A1 "$NFS_RUTA" | tr -s '[:space:]' ' ')"

if systemctl is-active --quiet firewalld; then
  firewall-cmd -q --permanent --add-service={nfs,mountd,rpc-bind}
  firewall-cmd -q --reload
  ok "firewalld: nfs, mountd y rpc-bind abiertos"
fi

info "Prueba"
showmount -e "$MASTER_IP" | sed 's/^/      /'
echo
echo "nfs-provisioner usa el hostname k8s-master (apps/plataforma/nfs-provisioner.yaml):"
echo "  cada nodo debe resolverlo en /etc/hosts (nodo-ip-estatica.sh)."
