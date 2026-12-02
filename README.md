# pollos-gitops — estado deseado de Los Pollos Hermanos

Repositorio que lee **Argo CD**. Aquí solo hay manifiestos: el código y los
pipelines viven en `pollos-app` (**Tekton construye, Argo CD despliega**).

> Código fuente, Tekton y documentación: repo
> [`AAGCAaron/Restaurante`](https://github.com/AAGCAaron/Restaurante) (`Proyecto/pollos-app/`).
> Este repo se separó de ahí conservando su historia.

## Estructura

| Carpeta | Rol | Contenido |
|---|---|---|
| `apps/root.yaml` | B | App-of-Apps: el último `kubectl apply` manual |
| `apps/plataforma/` | B | nfs-provisioner, metrics-server, sealed-secrets-controller, Tekton, webhook de Argo CD, Ingress de Argo CD y Tekton |
| `apps/tienda/` | B | Una Application por componente de `tienda/` + secretos |
| `apps/monitoring/` | C | kube-prometheus-stack, Loki, Tempo, Alloy, monitoring-config, k6 |
| `infra/argocd/` | B | Instalación de Argo CD v2.14.21 con `timeout.reconciliation: 60s` |
| `infra/argocd-webhook/` | B | gosmee v0.32.1: webhook de GitHub (pollos-gitops) → smee.io (canal 2) → Argo CD |
| `infra/tekton/` | B | Instalación de Tekton Pipelines v0.62.9, Triggers v0.29.2 y Dashboard v0.49.0 (las definiciones de CI son del Rol A) |
| `infra/cluster/` | B | Scripts de las VMs: IPs estáticas, discos, tercer nodo (clon), NFS en el master, limpieza de la clase y verificación |
| `infra/nfs/` | B | Preparación de la VM NFS y node_exporter 1.8 (manual, por SSH) |
| `infra/ingress-plataforma/` | B | Ingress de `argocd.` y `tekton.pollos.<IP>.nip.io` |
| `infra/opcional/` | B | ingress-nginx 4.11.8, solo si el clúster no tiene Ingress controller |
| `tienda/` | B | postgres, redis, svc-tienda (+ Jobs), svc-cocina, svc-lealtad, frontend (+ HPA), `ingress.yaml` |
| `tienda/jobs/k6/` | C | CronJobs de k6 |
| `monitoring/` | C | ServiceMonitors, alertas, Telegram, dashboards, values de Helm |
| `sealed-secrets/` | B (y C, A en sus subcarpetas) | Solo `SealedSecret` cifrados |

## Arranque del clúster (una sola vez)

```bash
# 0. Clúster: 3 nodos Ready -> infra/cluster/README.md (termina con ./verificar.sh)
kubectl get nodes -o wide

# 1. VM NFS: export + node_exporter  -> infra/nfs/README.md
#    Si el clúster ya tiene otra StorageClass default, quitarle la marca.

# 2. Ingress controller: si "kubectl get ingressclass" está vacío,
#    mover infra/opcional/ingress-nginx.yaml a apps/plataforma/ antes del paso 4.

# 3. Argo CD v2.14.21
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts -k infra/argocd
kubectl -n argocd rollout status deploy/argocd-server

# 4. App-of-Apps: ÚLTIMO kubectl apply manual
kubectl apply -f apps/root.yaml

# 5. Cuando sealed-secrets-controller esté arriba: cifrar secretos y subirlos
./sealed-secrets/generar-secretos-tienda.sh
git add sealed-secrets && git commit -m "feat(gitops): sealed secrets de tienda" && git push

# 6. Webhooks: crear 2 canales en https://smee.io/new
#    - Canal 1 (Tekton, Rol A): repo pollos-app -> EventListener
#    - Canal 2 (Argo CD, Rol B): repo pollos-gitops -> REEMPLAZAR_CANAL_ARGOCD
#      en infra/argocd-webhook/kustomization.yaml (commit + push)
#    Tekton Pipelines, Triggers y Dashboard ya los instala Argo CD (apps/plataforma/tekton.yaml).
```

Desde el paso 4, **todo cambio entra por `git commit` + `git push`**: réplicas,
configuración, caos (`CHAOS_ERROR_RATE`, `CRASH_ON_START`) y tags de imagen.

## Orden de despliegue (sync-waves)

| Wave | Applications |
|---|---|
| -5 | `nfs-provisioner`, `metrics-server`, `sealed-secrets-controller` |
| -4 | `tekton`, `argocd-webhook`, `ingress-plataforma` |
| -3 | `kube-prometheus-stack`, `loki`, `tempo` (C) |
| -2 | `secretos`, `secretos-tekton`, `alloy` (C) |
| -1 | `postgres`, `redis`, `monitoring-config` (C) |
| 1 | `svc-tienda` → dentro: ConfigMap (-2), `medusa-migrate` (0), Deployments (1), `medusa-seed` (2) |
| 2 | `svc-cocina`, `svc-lealtad`, `frontend`, `tienda-ingress` |
| 3 | `loadtest-k6` (C) |

Las waves ordenan la **creación**. Si algo arranca antes que su dependencia
(por ejemplo, un servicio antes que Postgres), sus pods reintentan y Argo CD
reintenta el sync (`retry`) hasta que todo queda `Synced/Healthy`.

## Valores por reemplazar

| Marcador | Archivos | Valor |
|---|---|---|
| `REEMPLAZAR_IP` | `tienda/ingress.yaml`, `tienda/svc-tienda/kustomization.yaml` (CORS), `tienda/frontend/kustomization.yaml`, `infra/ingress-plataforma/*` | IP del nodo con el Ingress controller |
| `REEMPLAZAR_IP_NFS` | `apps/plataforma/nfs-provisioner.yaml`, `monitoring/scrapeconfig-nfs.yaml` | IP del servidor NFS (la misma en ambos) |
| `REEMPLAZAR_DOCKERHUB_USER` | `tienda/*/kustomization.yaml` | Usuario de Docker Hub |
| `REEMPLAZAR_SHA` | `tienda/*/kustomization.yaml` | Lo escribe Tekton en el primer build |
| `REEMPLAZAR_PUBLISHABLE_KEY` | `tienda/frontend/kustomization.yaml` | La imprime el Job `medusa-seed` |
| `REEMPLAZAR_CANAL_ARGOCD` | `infra/argocd-webhook/kustomization.yaml` | Canal 2 de smee.io (webhook de pollos-gitops) |

## Contratos

### Puertos y nombres (no cambiar sin avisar a A y C)

| Service | DNS | Puerto (`http`) | Etiqueta `app.kubernetes.io/name` |
|---|---|---|---|
| frontend | `frontend.tienda` | 8000 | `frontend` |
| svc-tienda | `svc-tienda.tienda` | 9000 | `svc-tienda` (worker: `svc-tienda-worker`) |
| svc-cocina | `svc-cocina.tienda` | 3000 | `svc-cocina` |
| svc-lealtad | `svc-lealtad.tienda` | 3000 | `svc-lealtad` |
| postgres | `postgres.tienda` | 5432 (`postgres`), base `pollos` | `postgres` |
| redis | `redis.tienda` | 6379 (`redis`) | `redis` |

### Para el Rol A (imágenes)

- Imagen `docker.io/<dockerhub-user>/pollos-<servicio>:<SHA>`. Tekton actualiza el
  bloque `images` de `tienda/<servicio>/kustomization.yaml` con
  `kustomize edit set image pollos-<servicio>=docker.io/<user>/pollos-<servicio>:<SHA>`.
- Usuario no root **UID 1000** (`node` de `node:22-alpine`): los Deployments
  usan `runAsNonRoot` + `runAsUser: 1000`.
- Escuchar en `$PORT`: 8000 (frontend), 9000 (svc-tienda), 3000 (cocina, lealtad).
- Sondas: `/health` (solo proceso) y `/health?ready=1` (BD, + Redis en svc-tienda);
  frontend `/api/health`. Métricas: `/metrics` y `/api/metrics`.
- `svc-cocina` y `svc-lealtad` corren con `readOnlyRootFilesystem: true`: no
  escribir en disco.
- Frontend: salida `standalone` en `/app`; `.next/cache` se monta como volumen.
- Medusa: la imagen debe correr `npx medusa db:migrate` y
  `npx medusa exec ./src/scripts/seed.ts` (Jobs). Usar `DATABASE_SCHEMA`
  (`medusa`) como `databaseSchema` en `medusa-config`; el usuario `medusa` no
  tiene permisos en `public`.
- Variables que reciben: ver `configMapGenerator` de cada `tienda/<servicio>/kustomization.yaml`
  y los secrets en `sealed-secrets/README.md`.

### Para el Rol C (observabilidad)

- Services y Pods con `app.kubernetes.io/name: <servicio>` y puerto `http` ✅
- `OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy.monitoring:4318` y
  `OTEL_SERVICE_NAME=<servicio>` en cada servicio ✅
- `apps/root.yaml` con `directory.recurse: true` ✅
- `sealed-secrets/monitoring/` incluido en la Application `secretos` (wave -2) ✅
- IP del Ingress e IP de la VM NFS (con node_exporter 1.8 en el puerto 9100):
  pendientes hasta tener el clúster.
- Si se usa `infra/opcional/ingress-nginx.yaml`, trae su ServiceMonitor
  (métricas `nginx_ingress_controller_*` de los dashboards). Si el clúster ya
  tenía un Ingress controller, hay que crearle un ServiceMonitor aparte.

Documentación detallada del Rol B: [`pollos-app/docs/rol-b/`](https://github.com/AAGCAaron/Restaurante/tree/main/Proyecto/pollos-app/docs/rol-b).

## Pruebas de aceptación del Rol B

```bash
kubectl get pvc -A                                   # todos Bound (postgres 5Gi, ...)
kubectl get deploy,sts,svc,hpa -n tienda             # 4 servicios + worker + postgres + redis
kubectl delete pod postgres-0 -n tienda              # Demo 2a: el pedido sigue en el Admin
kubectl scale deploy/svc-lealtad --replicas=5 -n tienda   # Demo 2b: Argo CD lo regresa a 1
```
