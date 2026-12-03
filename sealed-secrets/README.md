# Sealed Secrets

Único lugar del repo con secretos, y solo **cifrados** (`SealedSecret`).
Solo el controller del clúster (`kube-system/sealed-secrets-controller`) puede
descifrarlos. Prohibido subir `Secret` en texto plano, `.env` o tokens (AGENTS.md §2.4).

Argo CD aplica todo este directorio (con subcarpetas) desde
`apps/tienda/secretos.yaml` en la **wave -2**, antes que Postgres y los servicios.

| Carpeta | Namespace | Responsable | Secrets |
|---|---|---|---|
| `tienda/` | `tienda` | Rol B | `postgres-credenciales`, `svc-tienda-secretos`, `svc-cocina-secretos`, `svc-lealtad-secretos` |
| `monitoring/` | `monitoring` | Rol C | `telegram-bot`, `grafana-admin` (ver `monitoring/README.md`) |
| `tekton-pipelines/` | `tekton-pipelines` | Rol A | `dockerhub-config`, `github-gitops-token`, `github-webhook-secret` |

## Contenido de los secrets de `tienda`

| Secret | Llaves | Lo usa |
|---|---|---|
| `postgres-credenciales` | `POSTGRES_PASSWORD`, `MEDUSA_DB_PASSWORD`, `COCINA_DB_PASSWORD`, `LEALTAD_DB_PASSWORD` | StatefulSet `postgres` (initdb crea los 3 usuarios) |
| `svc-tienda-secretos` | `DATABASE_URL` (usuario `medusa`), `JWT_SECRET`, `COOKIE_SECRET` | `svc-tienda`, `svc-tienda-worker`, Jobs migrate/seed |
| `svc-cocina-secretos` | `DATABASE_URL` (usuario `cocina`) | `svc-cocina` |
| `svc-lealtad-secretos` | `DATABASE_URL` (usuario `lealtad`) | `svc-lealtad` |

Las `DATABASE_URL` apuntan a `postgres.tienda:5432/pollos`. Cada servicio usa su
esquema (`DATABASE_SCHEMA` en su ConfigMap; además el `search_path` de cada
usuario ya apunta a su esquema).

## Generarlos (una sola vez, con el clúster arriba)

```bash
./sealed-secrets/generar-secretos-tienda.sh
git add sealed-secrets/tienda && git commit -m "feat(gitops): sealed secrets de tienda" && git push
```

El script genera contraseñas aleatorias, las cifra al vuelo y **no las guarda en
ningún lado**. No lo vuelvas a correr si la base ya se inicializó: PostgreSQL
solo fija las contraseñas en el primer arranque.

## Secrets de Tekton (Rol A)

`dockerhub-config` y `github-gitops-token` los pide un script, sin mostrarlos en
pantalla, y solo escribe los SealedSecret:

```bash
ssh -t root@<IP_MASTER> "bash /root/pollos-gitops/sealed-secrets/generar-secretos-tekton.sh"
scp 'root@<IP_MASTER>:/root/pollos-gitops/sealed-secrets/tekton-pipelines/*.yaml' sealed-secrets/tekton-pipelines/
```

Antes de correrlo hay que crear:

- **Docker Hub → Account settings → Personal access tokens:** permiso *Read & Write*.
- **GitHub → Settings → Developer settings → Fine-grained tokens:** *Only select
  repositories* = `pollos-gitops`, permiso *Contents: Read and write*. Ningún otro repo.

`github-webhook-secret` (key `secretToken`) es un valor aleatorio que también va
en el webhook del repo de la aplicación. Se genera, se cifra y se registra en
GitHub en un solo paso, sin escribirlo en ningún lado:

```bash
WS=$(openssl rand -hex 32)
printf '%s' "$WS" | ssh root@<IP_MASTER> 'kubectl create secret generic github-webhook-secret \
  -n tekton-pipelines --from-file=secretToken=/dev/stdin --dry-run=client -o yaml \
  | kubeseal --controller-namespace kube-system --controller-name sealed-secrets-controller --format yaml' \
  > sealed-secrets/tekton-pipelines/github-webhook-secret.yaml
gh api -X PATCH repos/<owner>/<repo-app>/hooks/<id> -f "config[secret]=$WS"
unset WS
```

Para cifrar **sin acceso al clúster** se usa `pub-cert.pem`, el certificado
público del controller. Es seguro subirlo: solo sirve para cifrar y no permite
descifrar nada. Hace falta `kubeseal` 0.41.2; `kubectl create ... --dry-run=client`
funciona sin clúster. Si el controller cambia de llave, se actualiza con
`kubeseal --controller-namespace kube-system --controller-name sealed-secrets-controller --fetch-cert > sealed-secrets/pub-cert.pem`.

## Secrets de monitoring (Rol C)

El script pide el token del bot y la contraseña de Grafana sin mostrarlos en
pantalla y escribe solo los SealedSecret:

```bash
ssh -t root@<IP_MASTER> "bash /root/pollos-gitops/sealed-secrets/generar-secretos-monitoring.sh"
scp 'root@<IP_MASTER>:/root/pollos-gitops/sealed-secrets/monitoring/*.yaml' sealed-secrets/monitoring/
```

## Respaldo de la llave del controller

Si se reinstala el clúster sin esta llave, ningún SealedSecret del repo se
puede descifrar. Guardarla **fuera de Git** (por ejemplo, en el gestor de
contraseñas del equipo):

```bash
# Fuera del repo, para no subirla por error
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > ~/sealed-secrets-key.backup.yaml
```
