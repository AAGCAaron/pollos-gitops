#!/usr/bin/env bash
# Cifra los secretos de CI del namespace "tekton-pipelines" (Rol A).
#
#   ssh -t root@<IP_MASTER> "bash /root/pollos-gitops/sealed-secrets/generar-secretos-tekton.sh"
#
# Pide en la terminal, sin mostrarlos:
#   - usuario y access token de Docker Hub (Read & Write)
#         -> Secret dockerhub-config (type dockerconfigjson, key .dockerconfigjson)
#   - PAT fine-grained de GitHub con Contents: Read and write SOLO en pollos-gitops
#         -> Secret github-gitops-token (key: token)
# github-webhook-secret se genera aparte (va también en el webhook de GitHub).
#
# Los valores viven solo en variables de este proceso; quedan únicamente los
# SealedSecret en sealed-secrets/tekton-pipelines/.
#
# Requisitos: kubectl, kubeseal y el controller "sealed-secrets-controller" en
# kube-system. Sin clúster: KUBESEAL_CERT=pub-cert.pem.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)/tekton-pipelines"
NS=tekton-pipelines

command -v kubeseal >/dev/null || { echo "Falta kubeseal" >&2; exit 1; }
command -v kubectl  >/dev/null || { echo "Falta kubectl"  >&2; exit 1; }
[[ -t 0 ]] || { echo "Necesita una terminal interactiva (usa ssh -t)." >&2; exit 1; }
mkdir -p "$DIR"

if [[ -n "${KUBESEAL_CERT:-}" ]]; then
  KUBESEAL_ARGS=(--cert "$KUBESEAL_CERT")
else
  KUBESEAL_ARGS=(--controller-namespace kube-system --controller-name sealed-secrets-controller)
fi

# leer <variable> <mensaje> [visible]: no acepta vacío; sin eco salvo "visible".
leer() {
  local valor="" flags=-rsp
  [[ "${3:-}" == visible ]] && flags=-rp
  while [[ -z "$valor" ]]; do
    read $flags "$2: " valor
    [[ "${3:-}" == visible ]] || echo >&2
  done
  printf -v "$1" '%s' "$valor"
}

sellar() {
  kubeseal "${KUBESEAL_ARGS[@]}" --format yaml > "$DIR/$1"
  echo "  -> $DIR/$1"
}

if [[ ! -f "$DIR/dockerhub-config.yaml" || "${1:-}" == "--force" ]]; then
  leer DH_USER "Usuario de Docker Hub" visible
  [[ "$DH_USER" =~ ^[a-z0-9]{4,30}$ ]] || { echo "Usuario de Docker Hub inválido." >&2; exit 1; }
  leer DH_TOKEN "Access token de Docker Hub (Read & Write)"
  # kaniko busca la llave https://index.docker.io/v1/ en config.json.
  kubectl create secret docker-registry dockerhub-config -n "$NS" \
    --docker-server=https://index.docker.io/v1/ \
    --docker-username="$DH_USER" --docker-password="$DH_TOKEN" \
    --dry-run=client -o yaml | sellar dockerhub-config.yaml
  unset DH_TOKEN
  echo "  Usuario de Docker Hub para los manifiestos: $DH_USER"
else
  echo "dockerhub-config.yaml ya existe (usa --force para regenerarlo)."
fi

if [[ ! -f "$DIR/github-gitops-token.yaml" || "${1:-}" == "--force" ]]; then
  leer PAT "PAT de GitHub (solo pollos-gitops, Contents: Read and write)"
  [[ "$PAT" =~ ^(github_pat_|ghp_)[A-Za-z0-9_]{20,}$ ]] || { echo "Ese no parece un PAT de GitHub." >&2; exit 1; }
  kubectl create secret generic github-gitops-token -n "$NS" \
    --from-literal=token="$PAT" --dry-run=client -o yaml | sellar github-gitops-token.yaml
  unset PAT
else
  echo "github-gitops-token.yaml ya existe (usa --force para regenerarlo)."
fi

echo "Listo. Solo quedaron los SealedSecret cifrados en $DIR."
