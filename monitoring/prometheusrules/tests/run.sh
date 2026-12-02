#!/usr/bin/env sh
# Valida las alertas con promtool (sin clúster):
#   1. extrae spec.groups del PrometheusRule a un archivo de reglas plano,
#   2. promtool check rules,
#   3. promtool test rules (simula cada falla y verifica etiquetas y tiempos).
# Requiere: promtool (Prometheus 2.x) y python3 con PyYAML.
#   PYTHON=python ./run.sh   # en Windows, donde el binario se llama python
set -eu
AQUI=$(cd "$(dirname "$0")" && pwd)
PY=${PYTHON:-python3}

"$PY" -c '
import sys, yaml
spec = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["spec"]
with open(sys.argv[2], "w", encoding="utf-8") as f:
    yaml.safe_dump({"groups": spec["groups"]}, f, allow_unicode=True, sort_keys=False)
' "$AQUI/../alertas-pollos.yaml" "$AQUI/alertas-pollos.rules.yaml"

cd "$AQUI"
trap 'rm -f alertas-pollos.rules.yaml' EXIT
promtool check rules alertas-pollos.rules.yaml
promtool test rules alertas-pollos.test.yaml
