# Clúster: de las VMs de clase a 3 nodos listos para Argo CD — Rol B

Scripts para llevar las 2 VMs de la clase (VirtualBox, Rocky Linux 10.2,
Kubernetes 1.31) a una PC de 16 GB con **3 nodos Ready**, discos suficientes y el
NFS en el master. Al terminar sigue el [arranque con Argo CD](../../README.md#arranque-del-clúster-una-sola-vez).

No son parte de GitOps: preparan las máquinas, que no son recursos de Kubernetes.

| Archivo | Dónde corre | Qué hace |
|---|---|---|
| `cluster.env.example` | — | Nombres, IPs y tamaños. Se copia a `cluster.env` (ignorado por Git: **sin IPs en GitHub**) |
| `vms.ps1` | Windows | `estado`, `recursos` (RAM/CPU, quita la ISO), `discos` (agranda el .vdi), `clonar` (worker 2) |
| `nodo-ip-estatica.sh` | cada nodo | Congela la IP host-only (hoy es DHCP) y escribe `/etc/hosts` con los 3 nodos |
| `nodo-preparar.sh` | cada nodo | Usa el disco nuevo (`/var` → `VAR_GB`, raíz con el resto), cliente NFS, swap/sysctl |
| `nodo-preparar-clon.sh` | el clon | `kubeadm reset`, hostname, machine-id, llaves SSH e IP nuevas |
| `master-limpiar-clase.sh` | master | Borra namespaces de laboratorio y el `monitoring` de clase; quita la default de `nfs-csi` |
| `master-nfs.sh` | master | Export `/srv/nfs/k8s-storage` (`rw,sync,no_root_squash`) |
| `verificar.sh` | master | Solo lee: nodos, memoria, StorageClass, NFS, restos de clase. Sale con 1 si falta algo |

## Decisiones

- **Kubernetes 1.31.14 se queda** (lo que ya tienen las VMs). AGENTS.md §8 fija las
  versiones "contra 1.28" como **mínimo**: Argo CD v2.14 soporta 1.28–1.31, Tekton
  v0.62 pide ≥ 1.28 y los manifiestos no usan APIs que se quitaron entre 1.28 y 1.31.
  Reconstruir con kubeadm 1.28 costaría una tarde sin ganar nada.
- **NFS en el master**, no en una VM aparte (no cabe otra VM en 16 GB). **Sin
  node_exporter de systemd**: el DaemonSet de kube-prometheus-stack ya ocupa el
  9100 del master y mide el disco del export (el dashboard y `DiscoArriba80` lo
  ven como `instance="k8s-master"`). Sin IP en Git: `nfs-provisioner` monta
  `k8s-master`, que cada nodo resuelve por `/etc/hosts`.
- **IPs estáticas.** Hoy las da el DHCP de VirtualBox; en otra PC pueden cambiar de
  orden y el master deja de ser alcanzable en la IP de sus certificados.
- **Tercer nodo = clon del worker 1**: ya trae containerd, kubelet 1.31 y las imágenes.

### Memoria: el punto débil

| VM | RAM | CPUs | Notas |
|---|---|---|---|
| master | 3 GB | 2 | Control plane + NFS. No recibe pods (taint) |
| worker 1 | 5 GB | 3 | |
| worker 2 | 5 GB | 3 | |
| **Total** | **13 GB** | | Quedan ~3 GB para Windows |

Los workers suman ~9.4 GiB asignables. Requests de memoria de los manifiestos
de este repo (con las cachés memcached de Loki apagadas):

| Bloque | Requests |
|---|---|
| `tienda` (réplicas de la demo) | ~2.9 GiB |
| `monitoring` | ~2.3 GiB |
| Plataforma (ingress-nginx, metrics-server, sealed-secrets, nfs-provisioner, webhook) | ~0.3 GiB |
| `kube-system` | ~0.3 GiB |
| **Normal** | **~5.8 GiB** |
| Picos: Kaniko 1.5 GiB + Jobs de Medusa + CronJobs de k6 | hasta ~8.3 GiB |

Caben sin bajar requests ni quitar el taint del master. El riesgo es el consumo
real: Argo CD y Tekton se instalan sin requests (Argo CD usa ~0.6–1 GiB).
Después de desplegar, medir con `kubectl top pods -A` y ajustar sólo lo que
sobre o falte. `verificar.sh` avisa si los workers bajan de 9 GiB.

## Paso a paso

### Fase 1 — En la laptop, antes de exportar

```powershell
# Windows: copiar los scripts a cada nodo (las VMs prendidas)
cd <ruta>\pollos-gitops\infra\cluster
copy cluster.env.example cluster.env      # y llénalo con las IPs actuales
scp -r . root@<IP_MASTER>:/root/cluster
scp -r . root@<IP_WORKER1>:/root/cluster
```

```bash
# En cada nodo (master y worker 1)
cd /root/cluster && chmod +x *.sh
./nodo-ip-estatica.sh          # congela la IP que tiene ahora
```

Apaga (`poweroff`: primero el worker, al final el master) y exporta el `.ova`.

### Fase 2 — En la PC de escritorio

1. VirtualBox 7.2.x. En *Archivo → Herramientas → Network Manager*, un adaptador
   host-only con la **misma red** que en la laptop.
2. Importa el `.ova` conservando las MAC (`--options keepallmacs`) y revisa que el
   adaptador 2 de cada VM apunte al host-only de esta PC.
3. Con las VMs apagadas:

   ```powershell
   cd <ruta>\pollos-gitops\infra\cluster
   powershell -ExecutionPolicy Bypass -File .\vms.ps1 recursos   # -WorkerCPU 4 si tu CPU tiene 8+ hilos
   powershell -ExecutionPolicy Bypass -File .\vms.ps1 discos -DiscoGB 40   # el .ova trae VMDK: los convierte a VDI (VirtualBox no agranda VMDK)
   powershell -ExecutionPolicy Bypass -File .\vms.ps1 clonar
   powershell -ExecutionPolicy Bypass -File .\vms.ps1 estado
   ```

4. **Prende sólo el clon** (`Rocky-Linux-DevOps-worker2`). Arranca con la IP del
   worker 1, así que el worker 1 debe seguir apagado:

   ```bash
   ssh root@<IP_WORKER1>            # en realidad entras al clon
   cd /root/cluster && ./nodo-preparar-clon.sh   # al final cambia a WORKER2_IP y corta la sesión
   ```

5. Prende master y worker 1. En **los 3 nodos**:

   ```bash
   cd /root/cluster && ./nodo-preparar.sh
   ```

6. Une el worker 2 (desde Windows):

   ```powershell
   ssh-keygen -R <IP_WORKER2>
   $join = ssh root@<IP_MASTER> "kubeadm token create --print-join-command"
   ssh root@<IP_WORKER2> $join
   ```

7. En el master:

   ```bash
   cd /root/cluster
   ./master-limpiar-clase.sh       # pide confirmación
   ./master-nfs.sh
   ./verificar.sh                  # debe terminar en "Listo para Argo CD"
   ```

### Fase 3 — Argo CD

Sigue el [arranque del clúster](../../README.md#arranque-del-clúster-una-sola-vez):
el NFS ya apunta a `k8s-master` e `ingress-nginx` ya está en `apps/plataforma/`;
falta instalar Argo CD y aplicar `apps/root.yaml`.

## Si algo sale mal

| Síntoma | Causa probable |
|---|---|
| Nodos `NotReady` justo al prender | Normal 1–2 min mientras arranca Flannel |
| `kubectl` no conecta tras migrar | La IP del master cambió: revisa el adaptador host-only y `ip -4 a` en el master |
| El worker 2 no aparece | Token vencido: repite el paso 6 (genera uno nuevo) |
| Pods de Flannel en `CrashLoopBackOff` en el worker 2 | Quedó red del worker 1 (`cni0`, `/run/flannel`): en el worker 2, `kubeadm reset -f`, `rm -rf /etc/cni/net.d/* /run/flannel`, `ip link delete cni0`, y repite el paso 6 |
| La VM se queda en `Powering off.` y VirtualBox la sigue viendo prendida | Pasa con estas VMs (EFI). Si la consola ya dice `Powering off.`, los discos ya se sincronizaron: `VBoxManage controlvm <VM> poweroff` |
| `growpart` falla | El .vdi no se agrandó: `vms.ps1 estado` con la VM apagada |
