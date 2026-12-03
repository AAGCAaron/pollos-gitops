#!/usr/bin/env bash
# Deja un nodo listo para el stack de Los Pollos Hermanos. Se corre en los 3 nodos,
# después de agrandar los discos con "vms.ps1 discos".
#
#   1. Usa el espacio nuevo del disco: crece la partición LVM, /var a VAR_GB y
#      la raíz con el resto. (La instalación de clase dejó /var en 1 GB, y ahí
#      viven /var/lib/kubelet y /var/log/pods.)
#   2. Cliente NFS (la StorageClass nfs-client lo necesita en cada nodo).
#   3. Revisa swap, SELinux y sysctl de Kubernetes.
#
# Uso: ./nodo-preparar.sh     (idempotente: se puede repetir)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
requiere VAR_GB

info "Disco"
# awk y no head -1: head cierra el pipe antes de que pvs termine y, con
# pipefail, el SIGPIPE (código 141) corta el script sin mensaje.
PV="$(pvs --noheadings -o pv_name | awk 'NR==1' | xargs)"
[[ -n "$PV" ]] || falla "No encontré un volumen físico LVM"
VG="$(pvs --noheadings -o vg_name "$PV" | xargs)"
PARTNUM="$(cat "/sys/class/block/$(basename "$PV")/partition")"
DISCO="/dev/$(lsblk -ndo pkname "$PV")"
ok "PV $PV (partición $PARTNUM de $DISCO), VG $VG"

command -v growpart >/dev/null || dnf install -y -q cloud-utils-growpart
rc=0; growpart "$DISCO" "$PARTNUM" >/dev/null || rc=$?
case $rc in
  0) ok "Partición ampliada" ;;
  1) ok "La partición ya ocupa todo el disco" ;;
  *) falla "growpart terminó con código $rc" ;;
esac
pvresize "$PV" >/dev/null
ok "Libre en $VG: $(vgs --noheadings --units g -o vg_free "$VG" | xargs)"

VAR_LV="$(findmnt -no SOURCE /var || true)"
ROOT_LV="$(findmnt -no SOURCE /)"
if [[ -n "$VAR_LV" && "$VAR_LV" != "$ROOT_LV" ]]; then
  ACTUAL="$(lvs --noheadings --units g --nosuffix -o lv_size "$VAR_LV" | xargs)"
  if awk -v a="$ACTUAL" -v b="$VAR_GB" 'BEGIN{exit !(a < b - 0.1)}'; then
    lvextend -q -r -L "${VAR_GB}G" "$VAR_LV" >/dev/null
    ok "/var: ${ACTUAL}G -> ${VAR_GB}G"
  else
    ok "/var ya mide ${ACTUAL}G"
  fi
fi

if (( $(vgs --noheadings -o vg_free_count "$VG" | xargs) > 0 )); then
  lvextend -q -r -l +100%FREE "$ROOT_LV" >/dev/null
  ok "Raíz ampliada con el resto"
fi
df -h / /var | sed 's/^/      /'

info "Cliente NFS"
rpm -q nfs-utils >/dev/null || dnf install -y -q nfs-utils
ok "$(rpm -q nfs-utils)"

info "Requisitos de Kubernetes"
if [[ -n "$(swapon --show --noheadings)" ]]; then
  swapoff -a
  sed -i -E '/[[:space:]]swap[[:space:]]/ s/^([^#])/#\1/' /etc/fstab
  ok "Swap apagada y comentada en /etc/fstab"
else
  ok "Swap apagada"
fi
ok "SELinux: $(getenforce)"
for k in net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables; do
  [[ "$(sysctl -n "$k" 2>/dev/null)" == 1 ]] && ok "$k = 1" || aviso "$k no está en 1"
done
systemctl is-active --quiet containerd && ok "containerd activo" || aviso "containerd no está activo"
systemctl is-enabled --quiet kubelet && ok "kubelet habilitado" || aviso "kubelet no está habilitado"
