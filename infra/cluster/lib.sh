# Funciones comunes. Lo cargan los demás scripts con: source "$(dirname "$0")/lib.sh"
# shellcheck shell=bash

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()    { printf '  \033[32mOK\033[0m  %s\n' "$*"; }
aviso() { printf '  \033[33m!!\033[0m  %s\n' "$*"; }
falla() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# requiere VAR1 VAR2 ...: cada variable debe estar llena y sin REEMPLAZAR.
requiere() {
  local v
  for v in "$@"; do
    [[ -n "${!v:-}" && "${!v}" != REEMPLAZAR* ]] || falla "Llena $v en $DIR/cluster.env"
  done
}

[[ $EUID -eq 0 ]] || falla "Corre este script como root"
[[ -f "$DIR/cluster.env" ]] || falla "Falta $DIR/cluster.env (cp cluster.env.example cluster.env y llénalo)"
# tr: tolera cluster.env guardado en Windows (CRLF).
# shellcheck source=/dev/null
source <(tr -d '\r' < "$DIR/cluster.env")
