#!/bin/bash
# initdb de PostgreSQL 16: 1 servidor, 1 base "pollos", 3 esquemas, 3 usuarios.
# Cada usuario solo tiene permisos sobre su propio esquema (AGENTS.md §7).
#
# Lo ejecuta la imagen oficial de postgres UNA sola vez, cuando el volumen está
# vacío. Las contraseñas llegan como variables de entorno desde el Secret
# "postgres-credenciales" (SealedSecret en sealed-secrets/tienda/); aquí no hay
# ninguna contraseña escrita.
set -euo pipefail

: "${MEDUSA_DB_PASSWORD:?Falta MEDUSA_DB_PASSWORD}"
: "${COCINA_DB_PASSWORD:?Falta COCINA_DB_PASSWORD}"
: "${LEALTAD_DB_PASSWORD:?Falta LEALTAD_DB_PASSWORD}"

psql -v ON_ERROR_STOP=1 \
  --username "$POSTGRES_USER" \
  --dbname "$POSTGRES_DB" \
  -v medusa_pw="$MEDUSA_DB_PASSWORD" \
  -v cocina_pw="$COCINA_DB_PASSWORD" \
  -v lealtad_pw="$LEALTAD_DB_PASSWORD" \
  -v db="$POSTGRES_DB" <<'EOSQL'
-- Nadie más que los 3 usuarios del proyecto se conecta a la base.
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;

CREATE ROLE medusa  LOGIN PASSWORD :'medusa_pw';
CREATE ROLE cocina  LOGIN PASSWORD :'cocina_pw';
CREATE ROLE lealtad LOGIN PASSWORD :'lealtad_pw';

GRANT CONNECT, TEMPORARY ON DATABASE :"db" TO medusa, cocina, lealtad;

-- Medusa necesita CREATE sobre la BASE, no solo sobre su esquema: el paso que
-- crea las tablas de enlace (region_payment_provider, product_sales_channel...)
-- ejecuta antes un CREATE SCHEMA IF NOT EXISTS. Sin este permiso falla en
-- silencio y el error aparece al sembrar:
--   relation "medusa.region_payment_provider" does not exist
-- Misma regla que pollos-app/dev/initdb/01-esquemas.sh (compose local).
GRANT CREATE ON DATABASE :"db" TO medusa;

-- Cada esquema pertenece a su usuario: puede crear y migrar sus tablas,
-- pero no ve ni toca los esquemas de los demás.
CREATE SCHEMA medusa  AUTHORIZATION medusa;
CREATE SCHEMA cocina  AUTHORIZATION cocina;
CREATE SCHEMA lealtad AUTHORIZATION lealtad;

-- Sin calificar el esquema, cada usuario trabaja en el suyo.
ALTER ROLE medusa  SET search_path = medusa;
ALTER ROLE cocina  SET search_path = cocina;
ALTER ROLE lealtad SET search_path = lealtad;
EOSQL

echo "initdb: esquemas medusa, cocina y lealtad creados en la base ${POSTGRES_DB}"
