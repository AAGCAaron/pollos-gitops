# Observabilidad: Rol C (SRE)

Métricas, alertas, logs y trazas de **Los Pollos Hermanos**. Todo lo instala Argo CD desde este repo: aquí no se usa `kubectl apply`.

```text
Pods de tienda ──/metrics──────────► Prometheus ──► Alertmanager ──► Telegram
      │                                  ▲
      │ stdout JSON                      └── node_exporter (nodos + VM NFS)
      ▼
   Alloy (DaemonSet) ──logs──► Loki ───┐
      ▲                               ├──► Grafana (3 dashboards, log ↔ traza)
      └──OTLP :4318───► Tempo ────────┘
```

## Qué hay en esta carpeta

| Ruta | Contenido | Quién lo aplica |
|---|---|---|
| `values/kube-prometheus-stack.yaml` | Prometheus (10 Gi, 7d), Alertmanager (1 Gi), Grafana (2 Gi) con datasources Loki y Tempo enlazados | App `kube-prometheus-stack` (chart 72.9.1) |
| `values/loki.yaml` | Loki SingleBinary, 10 Gi, retención 7d | App `loki` (chart 6.55.0) |
| `values/tempo.yaml` | Tempo monolítico, 5 Gi, retención 72h, metrics-generator → Prometheus | App `tempo` (chart 1.24.4) |
| `values/alloy.yaml` | Alloy DaemonSet: logs → Loki y OTLP → Tempo | App `alloy` (chart 1.16.0) |
| `servicemonitors/` | 4 ServiceMonitors (frontend, svc-tienda, svc-cocina, svc-lealtad) | App `monitoring-config` |
| `scrapeconfig-nfs.yaml` | Scrape del node_exporter de la VM NFS | App `monitoring-config` |
| `prometheusrules/alertas-pollos.yaml` | Las 6 alertas obligatorias, más sus pruebas en `tests/` | App `monitoring-config` |
| `alertmanagerconfig/telegram.yaml` | Ruta y receptor de Telegram | App `monitoring-config` |
| `dashboards/*.json` | Infraestructura, Aplicación y Negocio (ConfigMaps con `grafana_dashboard: "1"`) | App `monitoring-config` |
| `base-referencia/` | Manifiestos copiados de `monitoreo-Limpio`, **solo como referencia**. No se despliegan | — |

Las Applications de Argo CD están en `apps/monitoring/`. El k6 vive en `tienda/jobs/k6/` (App `loadtest-k6`).

### Orden de sincronización (sync-waves de las Applications)

| Wave | Application | Motivo |
|---|---|---|
| `-3` | `kube-prometheus-stack`, `loki`, `tempo` | Crean los CRDs y los backends |
| `-2` | `alloy` | Necesita a Loki y a Tempo como destino |
| `-1` | `monitoring-config` | Usa los CRDs (`ServiceMonitor`, `ScrapeConfig`…); trae `SkipDryRunOnMissingResource` y reintentos |
| `3` | `loadtest-k6` | Después de que la tienda esté arriba (wave 2) |

> **Para `apps/root.yaml` (lo hace Rol B):** las Applications están en la subcarpeta `apps/monitoring/`, así que el root debe leer `apps/` con `directory.recurse: true`, o apuntar también a `apps/monitoring`.

---

## Contrato con los servicios (lo que monitoreo espera de cada equipo)

Si algo de esto cambia, los ServiceMonitors, las alertas y los dashboards dejan de funcionar.

| Requisito | Detalle | Lo consume |
|---|---|---|
| **Service** | Nombre del Service = nombre del servicio (`frontend`, `svc-tienda`, `svc-cocina`, `svc-lealtad`), con la etiqueta `app.kubernetes.io/name: <servicio>` y el puerto llamado **`http`** | ServiceMonitors y la etiqueta `service` de las alertas |
| **Pods** | Etiqueta `app.kubernetes.io/name: <servicio>` (si no está, se usa `app` y luego el nombre del contenedor) | Etiqueta `service` en Loki |
| **Contenedor del frontend** | Se llama `frontend` | Panel "CPU frontend vs request" del HPA |
| **Ruta de métricas** | `/metrics` en los backends y `/api/metrics` en el frontend | ServiceMonitors |
| **Métricas HTTP** | `http_requests_total{service,method,route,status}` y `http_request_duration_seconds_bucket`; `route` = **patrón**, nunca IDs | `Errores5xxAltos` y dashboard de Aplicación |
| **Métricas de negocio** | `restaurante_pedidos_total`, `cocina_comandas_pendientes`, `cocina_tiempo_preparacion_seconds`, `lealtad_puntos_otorgados_total` | Dashboard de Negocio y `SinPedidosEnHorario` |
| **Logs** | JSON en stdout con `level`, `service`, `msg`, `trace_id`, `span_id`. `level` puede ser texto (`"error"`) o el número de pino (`50`): Alloy lo normaliza | Loki `{service="…", level="error"}` y el enlace log → traza |
| **Trazas** | `OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy.monitoring:4318` y `OTEL_SERVICE_NAME=<servicio>` en el ConfigMap | Tempo y el enlace traza → logs (`service.name` ↔ `service`) |

Recomendación para los backends: no contar `/health` ni `/metrics` en `http_requests_total`. Las sondas del kubelet diluyen el % de 5xx de la Demo 3.

---

## Secretos (SealedSecrets en `sealed-secrets/monitoring/`)

En Git no va ningún secreto en texto plano. Se cifran con `kubeseal` contra el controller del clúster:

```bash
# Token del bot de Telegram (@BotFather)
kubectl create secret generic telegram-bot -n monitoring \
  --from-literal=token='<BOT_TOKEN>' --dry-run=client -o yaml \
| kubeseal --controller-namespace kube-system --format yaml \
  > sealed-secrets/monitoring/telegram-bot.yaml

# Usuario y contraseña de Grafana
kubectl create secret generic grafana-admin -n monitoring \
  --from-literal=admin-user=admin --from-literal=admin-password='<PASSWORD>' \
  --dry-run=client -o yaml \
| kubeseal --controller-namespace kube-system --format yaml \
  > sealed-secrets/monitoring/grafana-admin.yaml
```

Estos SealedSecrets van en la wave `-2` junto con el resto de `sealed-secrets/` (Rol B), antes de `kube-prometheus-stack`.

## Datos pendientes de llenar

| Placeholder | Archivo | Valor |
|---|---|---|
| `REEMPLAZAR_ORG` | `apps/monitoring/*.yaml` | Organización o usuario de GitHub del repo `pollos-gitops` |
| `REEMPLAZAR_IP` | `values/kube-prometheus-stack.yaml` | IP del nodo Ingress (`grafana.pollos.<IP>.nip.io`) |
| `REEMPLAZAR_IP_NFS` | `scrapeconfig-nfs.yaml` | IP de la VM NFS (puerto 9100 de node_exporter 1.8) |
| `chatID: -1000000000000` | `alertmanagerconfig/telegram.yaml` | ID del grupo, que devuelve `https://api.telegram.org/bot<TOKEN>/getUpdates` |
| `REEMPLAZAR_PUBLISHABLE_KEY` | `tienda/jobs/k6/kustomization.yaml` | La key que imprime el Job `medusa-seed` |

---

## Las 6 alertas

Solo llegan a Telegram las alertas con la etiqueta `equipo: pollos`. Las reglas por defecto del chart (por ejemplo, Watchdog) no llegan al grupo.

| Alerta | `for` | Severidad | Etiquetas `namespace` / `service` |
|---|---|---|---|
| `MicroservicioCaido` (`up == 0` más `absent()` × 4) | 1m | critical | `tienda` / servicio |
| `PodReiniciandose` | 0m | warning | `tienda` / contenedor |
| `NodoNotReady` | 2m | critical | `infra` / nodo |
| `DiscoArriba80` (nodos y VM NFS; excluye montajes NFS vistos desde los nodos) | 5m | warning | `infra` / instancia |
| `Errores5xxAltos` | 5m | critical | `tienda` / servicio |
| `SinPedidosEnHorario` (18:00–04:00 UTC) | 10m | warning | `tienda` / `svc-tienda` |

Mensaje en Telegram:

```text
🔥 [FIRING] Errores5xxAltos
Severidad: critical
Namespace: tienda
Servicio: svc-cocina
Detalle: 30% de respuestas 5xx en 5 min
```

## Validación local (sin clúster)

```bash
# Alertas: sintaxis más pruebas unitarias que simulan cada falla
sh monitoring/prometheusrules/tests/run.sh        # PYTHON=python en Windows

# Render de Kustomize
kustomize build monitoring
kustomize build tienda/jobs/k6

# Render de los charts con los values (por ejemplo, Alloy)
helm template alloy alloy --repo https://grafana.github.io/helm-charts \
  --version 1.16.0 -n monitoring -f monitoring/values/alloy.yaml
```

Ojo con `values/alloy.yaml`: el chart pasa la config por `tpl` de Helm. Cualquier `{{ }}` propio de Alloy debe ir envuelto en un raw string de Helm (ver `stage.template`).

## Verificación en el clúster (después del sync)

```bash
kubectl get pvc -n monitoring                        # prometheus 10Gi, grafana 2Gi, alertmanager 1Gi, loki 10Gi, tempo 5Gi → Bound
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090
#   http://localhost:9090/targets → serviceMonitor/monitoring/{frontend,svc-*}, nfs-node-exporter: UP
#   http://localhost:9090/alerts  → las 6 alertas cargadas
```

En Grafana (`grafana.pollos.<IP>.nip.io`), carpeta **Los Pollos Hermanos**:
- Explore → Loki: `{service="svc-cocina", level="error"}` → clic en **Ver traza en Tempo**.
- Explore → Tempo: abrir una traza → **Logs for this span** salta a Loki.

## Demo 3 (guion de Rol C)

1. **Minuto 0 del pitch:** commit en `tienda/svc-cocina/` con `CHAOS_ERROR_RATE: "0.3"`, y luego
   `kubectl create job --from=cronjob/k6-seguimiento demo3-k6 -n tienda`.
2. Dashboard **Aplicación**: sube el % de 5xx de `svc-cocina`.
3. Loki `{service="svc-cocina", level="error"}` → `trace_id` → Tempo (`frontend → svc-cocina → postgres`).
4. Telegram: `🔥 [FIRING] Errores5xxAltos … Servicio: svc-cocina` (unos 5 a 6 min después de la inyección).
5. **Cierre:** `git revert` del commit de chaos; llega `✅ [RESOLVED]`.

Plan B: commit con `CRASH_ON_START: "true"` en `svc-lealtad`, que dispara `MicroservicioCaido` y `PodReiniciandose`. **No** usar `kubectl scale --replicas=0`: Argo CD lo revierte.
