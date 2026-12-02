#!/usr/bin/env bash
# Convierte una copia del worker 1 (hecha con "vms.ps1 clonar") en el worker 2.
#
# El clon arranca con la identidad del worker 1: mismo hostname, machine-id,
# llaves SSH, certificados del kubelet e IP. Por eso hay que prender el clon
# con el worker 1 APAGADO, entrar por SSH a la IP del worker 1 y correr esto.
#
# Uso: ./nodo-preparar-clon.sh
# Al final la IP cambia a WORKER2_IP y la sesión SSH se corta.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
requiere MASTER_IP WORKER1_NOMBRE WORKER2_NOMBRE WORKER2_IP

[[ "$(hostname)" == "$WORKER1_NOMBRE" ]] \
  || falla "Este nodo se llama $(hostname); se esperaba un clon de $WORKER1_NOMBRE"
if ping -c1 -W1 "$WORKER2_IP" >/dev/null 2>&1; then
  falla "Ya hay algo respondiendo en $WORKER2_IP"
fi

info "Saliendo del clúster (kubeadm reset)"
kubeadm reset -f >/dev/null 2>&1
rm -rf /etc/cni/net.d/* /var/lib/cni /run/flannel
ip link delete cni0 2>/dev/null || true
ip link delete flannel.1 2>/dev/null || true
iptables -F; iptables -t nat -F; iptables -t mangle -F; iptables -X
ok "Sin certificados ni red de pods del worker 1"

info "Identidad nueva: $WORKER2_NOMBRE"
hostnamectl set-hostname "$WORKER2_NOMBRE"
rm -f /etc/machine-id /var/lib/dbus/machine-id
systemd-machine-id-setup >/dev/null
rm -f /etc/ssh/ssh_host_*
ssh-keygen -A >/dev/null
systemctl restart containerd
ok "hostname, machine-id y llaves SSH nuevas"

"$DIR/nodo-ip-estatica.sh" "$WORKER2_IP"

cat <<EOF

Siguiente (desde Windows, con los 3 nodos prendidos):
  ssh-keygen -R $WORKER2_IP
  \$join = ssh root@$MASTER_IP "kubeadm token create --print-join-command"
  ssh root@$WORKER2_IP \$join
EOF
