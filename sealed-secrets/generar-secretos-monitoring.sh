#!/usr/bin/env bash
# Cifra los secretos del namespace "monitoring" (Rol C).
#
#   ssh -t root@<IP_MASTER> "bash /root/pollos-gitops/sealed-secrets/generar-secretos-monitoring.sh"
#
# Pide en la terminal, sin mostrarlos:
#   - el token del bot de Telegram (@BotFather) -> Secret telegram-bot (key: token)
#   - la contraseña de Grafana (dos veces)      -> Secret grafana-admin
#                                                  (keys: admin-user, admin-password)
# Los valores viven solo en variables de este proceso: el texto plano no se
# escribe en disco ni en el historial, y solo quedan los SealedSecret en
# sealed-secrets/monitoring/.
#
# Requisitos: kubectl con acceso al clúster, kubeseal y el controller
# "sealed-secrets-controller" en kube-system. Sin clúster: KUBESEAL_CERT=pub-cert.pem.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)/monitoring"
NS=monitoring
GRAFANA_USER=${GRAFANA_USER:-admin}

command -v kubeseal >/dev/null || { echo "Falta kubeseal" >&2; exit 1; }
command -v kubectl  >/dev/null || { echo "Falta kubectl"  >&2; exit 1; }
[[ -t 0 ]] || { echo "Necesita una terminal interactiva (usa ssh -t)." >&2; exit 1; }
mkdir -p "$DIR"

if [[ -n "${KUBESEAL_CERT:-}" ]]; then
  KUBESEAL_ARGS=(--cert "$KUBESEAL_CERT")
else
  KUBESEAL_ARGS=(--controller-namespace kube-system --controller-name sealed-secrets-controller)
fi

# leer <variable> <mensaje>: lee sin eco y no acepta vacío.
leer() {
  local valor=""
  while [[ -z "$valor" ]]; do
    read -rsp "$2: " valor; echo >&2
  done
  printf -v "$1" '%s' "$valor"
}

# sellar <nombre-secret> <archivo>: lee el Secret de stdin y lo cifra.
sellar() {
  kubeseal "${KUBESEAL_ARGS[@]}" --format yaml > "$DIR/$2"
  echo "  -> $DIR/$2"
}

if [[ ! -f "$DIR/telegram-bot.yaml" || "${1:-}" == "--force" ]]; then
  leer TOKEN "Token del bot de Telegram"
  [[ "$TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]{30,}$ ]] || { echo "Ese no parece un token de bot (<número>:<texto>)." >&2; exit 1; }
  kubectl create secret generic telegram-bot -n "$NS" \
    --from-literal=token="$TOKEN" --dry-run=client -o yaml | sellar telegram-bot telegram-bot.yaml
  unset TOKEN
else
  echo "telegram-bot.yaml ya existe (usa --force para regenerarlo)."
fi

if [[ ! -f "$DIR/grafana-admin.yaml" || "${1:-}" == "--force" ]]; then
  leer PW1 "Contraseña de Grafana (usuario $GRAFANA_USER)"
  leer PW2 "Repítela"
  [[ "$PW1" == "$PW2" ]] || { echo "No coinciden." >&2; exit 1; }
  (( ${#PW1} >= 8 )) || { echo "Usa al menos 8 caracteres." >&2; exit 1; }
  kubectl create secret generic grafana-admin -n "$NS" \
    --from-literal=admin-user="$GRAFANA_USER" --from-literal=admin-password="$PW1" \
    --dry-run=client -o yaml | sellar grafana-admin grafana-admin.yaml
  unset PW1 PW2
else
  echo "grafana-admin.yaml ya existe (usa --force para regenerarlo)."
fi

echo "Listo. Solo quedaron los SealedSecret cifrados en $DIR."
