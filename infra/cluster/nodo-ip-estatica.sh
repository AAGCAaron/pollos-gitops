#!/usr/bin/env bash
# Fija como estática la IP de la red host-only y escribe /etc/hosts con los 3 nodos.
#
# Por qué: las VMs de la clase toman la IP por DHCP de VirtualBox. En otra PC el
# DHCP puede repartirlas en otro orden y el clúster deja de arrancar (el API
# server y los certificados usan la IP del master).
#
# Uso, en cada nodo como root:
#   ./nodo-ip-estatica.sh          # congela la IP que el nodo tiene ahora
#   ./nodo-ip-estatica.sh <IP>     # cambia a otra IP (lo usa nodo-preparar-clon.sh)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
requiere IFACE PREFIJO MASTER_NOMBRE MASTER_IP WORKER1_NOMBRE WORKER1_IP WORKER2_NOMBRE WORKER2_IP

CON="$(nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null || true)"
[[ -n "$CON" ]] || falla "No hay conexión de NetworkManager activa en $IFACE"

ACTUAL="$(ip -4 -o addr show "$IFACE" | awk '{print $4}' | cut -d/ -f1 | head -1)"
IP="${1:-$ACTUAL}"
[[ -n "$IP" ]] || falla "$IFACE no tiene IP; pásala como argumento"

info "/etc/hosts con los 3 nodos"
for n in "$MASTER_NOMBRE" "$WORKER1_NOMBRE" "$WORKER2_NOMBRE"; do
  sed -i -E "/[[:space:]]$n([[:space:]]|$)/d" /etc/hosts
done
cat >> /etc/hosts <<EOF
$MASTER_IP $MASTER_NOMBRE
$WORKER1_IP $WORKER1_NOMBRE
$WORKER2_IP $WORKER2_NOMBRE
EOF
ok "$(grep -c -E "$MASTER_NOMBRE|$WORKER1_NOMBRE|$WORKER2_NOMBRE" /etc/hosts) entradas"

info "Conexión '$CON' ($IFACE): $IP/$PREFIJO estática"
# never-default: la salida a internet sigue por el adaptador NAT (enp0s3).
nmcli con mod "$CON" ipv4.method manual ipv4.addresses "$IP/$PREFIJO" \
  ipv4.gateway "" ipv4.never-default yes ipv4.ignore-auto-dns yes
ok "$(nmcli -g ipv4.method,ipv4.addresses con show "$CON" | paste -sd' ')"

if [[ "$IP" == "$ACTUAL" ]]; then
  nmcli con up "$CON" >/dev/null
  ok "Aplicada (la IP no cambió)"
else
  # Si estás por SSH en esta IP, la sesión se corta: se aplica 3 s después.
  systemd-run --quiet --on-active=3 --unit="pollos-ip-$$" nmcli con up "$CON"
  aviso "La IP cambia de $ACTUAL a $IP en 3 s. Reconéctate con: ssh root@$IP"
fi
