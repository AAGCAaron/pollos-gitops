# Servidor NFS (VM externa al clúster) — Rol B

La VM NFS da almacenamiento a la StorageClass `nfs-client` (la instala Argo CD
desde `apps/plataforma/nfs-provisioner.yaml`) y expone `node_exporter` 1.8 para
la alerta `DiscoArriba80` (habría que agregar un `ScrapeConfig` en `monitoring/`;
se quitó porque hoy el NFS vive en el master y su node-exporter ya se mide).

> **Si el NFS vive en el master** (plan actual en la PC de 16 GB): usa
> [`infra/cluster/master-nfs.sh`](../cluster/README.md) y **no** instales el
> node_exporter del §2 (choca en el puerto 9100 con el DaemonSet de
> kube-prometheus-stack, que ya mide ese disco).

Estos pasos se hacen **una vez, por SSH en la VM NFS**. No son parte de GitOps
porque la VM no es un recurso de Kubernetes.

## 1. Export NFS

Postgres no arranca sobre NFS sin `no_root_squash` (AGENTS.md §7).

```bash
sudo dnf install -y nfs-utils            # Rocky/Alma. En Ubuntu: apt install nfs-kernel-server
sudo mkdir -p /srv/nfs/k8s-storage
sudo chmod 777 /srv/nfs/k8s-storage

# Red de los nodos del clúster (ajustar a la red real)
echo '/srv/nfs/k8s-storage  REEMPLAZAR_RED_NODOS/24(rw,sync,no_subtree_check,no_root_squash)' \
  | sudo tee /etc/exports.d/k8s.exports

sudo systemctl enable --now nfs-server
sudo exportfs -rav
sudo firewall-cmd --permanent --add-service={nfs,mountd,rpc-bind} && sudo firewall-cmd --reload
```

En **cada nodo** del clúster debe estar el cliente NFS (`nfs-utils` o `nfs-common`).

Verificación desde un nodo:

```bash
showmount -e REEMPLAZAR_IP_NFS
```

## 2. node_exporter 1.8 (systemd)

```bash
VER=1.8.2
curl -LO https://github.com/prometheus/node_exporter/releases/download/v${VER}/node_exporter-${VER}.linux-amd64.tar.gz
tar xzf node_exporter-${VER}.linux-amd64.tar.gz
sudo install -m 0755 node_exporter-${VER}.linux-amd64/node_exporter /usr/local/bin/
sudo useradd --system --no-create-home --shell /sbin/nologin node_exporter

sudo tee /etc/systemd/system/node_exporter.service >/dev/null <<'EOF'
[Unit]
Description=Prometheus node_exporter
After=network-online.target

[Service]
User=node_exporter
ExecStart=/usr/local/bin/node_exporter
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now node_exporter
sudo firewall-cmd --permanent --add-port=9100/tcp && sudo firewall-cmd --reload
curl -s localhost:9100/metrics | grep node_filesystem_avail_bytes | head -3
```

## 3. Datos que hay que pasar

| Dato | Dónde se usa |
|---|---|
| Hostname o IP de la VM NFS | `apps/plataforma/nfs-provisioner.yaml` (`nfs.server`) y un `ScrapeConfig` nuevo en `monitoring/` |
| Ruta del export | `apps/plataforma/nfs-provisioner.yaml` (`/srv/nfs/k8s-storage`) |

## 4. Si el clúster ya tiene otra StorageClass default

El clúster de clase traía `nfs-csi` como default. Dos StorageClass default
hacen que los PVC sin `storageClassName` queden ambiguos. Quitarle la marca:

```bash
kubectl annotate storageclass nfs-csi storageclass.kubernetes.io/is-default-class-
kubectl get storageclass     # solo nfs-client debe decir (default)
```
