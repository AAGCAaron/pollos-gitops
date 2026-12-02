#!/usr/bin/env sh
# Copia el script canónico de pollos-app/loadtest/pedido.js a esta carpeta.
# Kustomize no puede leer archivos fuera de su directorio (y en producción son
# repos distintos), por eso se versiona una copia aquí.
#
# Uso (con ambos repos clonados lado a lado):
#   ./sync-desde-app.sh            # copia
#   ./sync-desde-app.sh --check    # solo verifica; sale con 1 si difieren
set -eu
AQUI=$(cd "$(dirname "$0")" && pwd)
APP=${POLLOS_APP_DIR:-"$AQUI/../../../../pollos-app"}
ORIGEN="$APP/loadtest/pedido.js"
DESTINO="$AQUI/pedido.js"

[ -f "$ORIGEN" ] || { echo "No existe $ORIGEN (define POLLOS_APP_DIR)" >&2; exit 2; }

if [ "${1:-}" = "--check" ]; then
  if cmp -s "$ORIGEN" "$DESTINO"; then
    echo "OK: pedido.js sincronizado"
  else
    echo "DIFIEREN: corre ./sync-desde-app.sh y haz commit en pollos-gitops" >&2
    exit 1
  fi
else
  cp "$ORIGEN" "$DESTINO"
  echo "Copiado $ORIGEN -> $DESTINO"
fi
