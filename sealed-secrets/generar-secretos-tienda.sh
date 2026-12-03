#!/usr/bin/env bash
# Genera y cifra los secretos del namespace "tienda" (Rol B).
#
#   ./sealed-secrets/generar-secretos-tienda.sh
#
# Requisitos: kubectl con acceso al clúster, kubeseal y el controller
# "sealed-secrets-controller" corriendo en kube-system
# (apps/plataforma/sealed-secrets-controller.yaml).
#
# Qué hace:
#   - Genera contraseñas aleatorias (hex, sin caracteres que haya que escapar
#     en DATABASE_URL).
#   - Crea cada Secret en memoria con "kubectl create --dry-run" y lo pasa
#     directo a kubeseal. El texto plano NUNCA se escribe en disco ni en Git.
#   - Escribe solo los SealedSecret en sealed-secrets/tienda/.
#
# NO lo vuelvas a correr cuando la base ya existe: generaría contraseñas nuevas
# y PostgreSQL (que solo las fija en el initdb) dejaría de aceptarlas. Por eso
# se detiene si los archivos ya existen; --force los regenera de todos modos.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)/tienda"
NS=tienda
DB=pollos
DB_HOST=postgres.tienda:5432

if [[ "${1:-}" != "--force" ]] && ls "$DIR"/*.yaml >/dev/null 2>&1; then
  echo "Ya existen SealedSecrets en $DIR. No se regeneran (usa --force si la base es nueva)." >&2
  exit 1
fi

command -v kubeseal >/dev/null || { echo "Falta kubeseal" >&2; exit 1; }
command -v kubectl  >/dev/null || { echo "Falta kubectl"  >&2; exit 1; }
mkdir -p "$DIR"

# hex <bytes>: aleatorio en hexadecimal. openssl si existe; si no (Rocky
# mínimo no lo trae), /dev/urandom.
hex() {
  if command -v openssl >/dev/null; then openssl rand -hex "$1"
  else od -An -vtx1 -N "$1" /dev/urandom | tr -d ' \n'; fi
}
pw() { hex 24; }

POSTGRES_PW=$(pw)
MEDUSA_PW=$(pw)
COCINA_PW=$(pw)
LEALTAD_PW=$(pw)

# sellar <nombre-secret> <archivo> -- <args de kubectl create secret generic>
sellar() {
  local nombre=$1 archivo=$2
  shift 3
  kubectl create secret generic "$nombre" -n "$NS" "$@" --dry-run=client -o yaml \
    | kubeseal --controller-namespace kube-system \
               --controller-name sealed-secrets-controller \
               --format yaml \
    > "$DIR/$archivo"
  echo "  -> $DIR/$archivo"
}

echo "Cifrando secretos de $NS..."

sellar postgres-credenciales postgres-credenciales.yaml -- \
  --from-literal=POSTGRES_PASSWORD="$POSTGRES_PW" \
  --from-literal=MEDUSA_DB_PASSWORD="$MEDUSA_PW" \
  --from-literal=COCINA_DB_PASSWORD="$COCINA_PW" \
  --from-literal=LEALTAD_DB_PASSWORD="$LEALTAD_PW"

# sslmode=disable es obligatorio para Medusa: si el host no es localhost y la
# URL no lo trae, activa SSL por su cuenta. El Postgres del clúster no tiene SSL,
# Medusa se traga el error y db:migrate muere con "Timeout acquiring a
# connection". svc-cocina y svc-lealtad usan pg directo, que no hace eso.
sellar svc-tienda-secretos svc-tienda-secretos.yaml -- \
  --from-literal=DATABASE_URL="postgres://medusa:${MEDUSA_PW}@${DB_HOST}/${DB}?sslmode=disable" \
  --from-literal=JWT_SECRET="$(hex 32)" \
  --from-literal=COOKIE_SECRET="$(hex 32)"

sellar svc-cocina-secretos svc-cocina-secretos.yaml -- \
  --from-literal=DATABASE_URL="postgres://cocina:${COCINA_PW}@${DB_HOST}/${DB}"

sellar svc-lealtad-secretos svc-lealtad-secretos.yaml -- \
  --from-literal=DATABASE_URL="postgres://lealtad:${LEALTAD_PW}@${DB_HOST}/${DB}"

unset POSTGRES_PW MEDUSA_PW COCINA_PW LEALTAD_PW
echo "Listo. Revisa con 'git diff' y haz commit + push: Argo CD los aplica (wave -2)."
