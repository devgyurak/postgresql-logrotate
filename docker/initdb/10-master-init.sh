#!/usr/bin/env bash
set -Eeuo pipefail

# master: replication role + replication pg_hba + optional read-only role
# standalone: optional read-only role only (no replication access)
# replica: data comes from pg_basebackup, so initdb scripts never run there
MODE="${POSTGRES_REPLICATION_MODE:-master}"

if [ "${MODE}" != "master" ] && [ "${MODE}" != "standalone" ]; then
    exit 0
fi

: "${POSTGRES_REPLICATION_USER:=replicator}"
: "${POSTGRES_REPLICATION_PASSWORD:=replicator-password}"
: "${POSTGRES_REPLICATION_NETWORK:=0.0.0.0/0}"
: "${POSTGRES_ALLOWED_NETWORK:=0.0.0.0/0}"
: "${POSTGRES_READONLY_USER:=}"
: "${POSTGRES_READONLY_PASSWORD:=}"

{
    echo
    echo "# Client access."
    echo "host all all ${POSTGRES_ALLOWED_NETWORK} scram-sha-256"
    if [ "${MODE}" = "master" ]; then
        echo "# Streaming replication."
        echo "host replication ${POSTGRES_REPLICATION_USER} ${POSTGRES_REPLICATION_NETWORK} scram-sha-256"
    fi
} >> "${PGDATA}/pg_hba.conf"

if [ "${MODE}" = "master" ]; then
    psql -v ON_ERROR_STOP=1 \
        --username "${POSTGRES_USER}" \
        --dbname "${POSTGRES_DB}" \
        -v replication_user="${POSTGRES_REPLICATION_USER}" \
        -v replication_password="${POSTGRES_REPLICATION_PASSWORD}" <<'EOSQL'
SELECT format('CREATE ROLE %I WITH REPLICATION LOGIN PASSWORD %L', :'replication_user', :'replication_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'replication_user') \gexec

SELECT format('ALTER ROLE %I WITH REPLICATION LOGIN PASSWORD %L', :'replication_user', :'replication_password') \gexec
EOSQL
fi

# The read-only role is optional.
if [ -z "${POSTGRES_READONLY_USER}" ]; then
    exit 0
fi

psql -v ON_ERROR_STOP=1 \
    --username "${POSTGRES_USER}" \
    --dbname "${POSTGRES_DB}" \
    -v readonly_user="${POSTGRES_READONLY_USER}" \
    -v readonly_password="${POSTGRES_READONLY_PASSWORD}" <<'EOSQL'
SELECT format('CREATE ROLE %I WITH LOGIN PASSWORD %L', :'readonly_user', :'readonly_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'readonly_user') \gexec

SELECT format(
    'ALTER ROLE %I WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION',
    :'readonly_user',
    :'readonly_password'
) \gexec

SELECT format('GRANT CONNECT ON DATABASE %I TO %I', current_database(), :'readonly_user') \gexec
SELECT format('GRANT USAGE ON SCHEMA public TO %I', :'readonly_user') \gexec
SELECT format('GRANT SELECT ON ALL TABLES IN SCHEMA public TO %I', :'readonly_user') \gexec
SELECT format('GRANT SELECT ON ALL SEQUENCES IN SCHEMA public TO %I', :'readonly_user') \gexec
SELECT format('ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO %I', :'readonly_user') \gexec
SELECT format('ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON SEQUENCES TO %I', :'readonly_user') \gexec
EOSQL
