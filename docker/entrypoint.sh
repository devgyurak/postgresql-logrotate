#!/usr/bin/env bash
set -Eeo pipefail

setup_timezone() {
    if [ -n "${TZ:-}" ] && [ -f "/usr/share/zoneinfo/${TZ}" ]; then
        ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime
        echo "${TZ}" > /etc/timezone
        {
            printf "timezone = '%s'\n" "${TZ}"
            printf "log_timezone = '%s'\n" "${TZ}"
        } > /etc/postgresql/timezone.conf
    fi
}

setup_runtime_postgres_config() {
    : "${POSTGRES_SLOW_QUERY_MS:=500}"

    {
        printf "log_min_duration_statement = %s\n" "${POSTGRES_SLOW_QUERY_MS}"
    } > /etc/postgresql/runtime.conf
}

setup_log_directory() {
    mkdir -p /var/log/postgresql /var/lib/logrotate
    touch \
        /var/log/postgresql/postgresql.log \
        /var/log/postgresql/postgresql-slow.log \
        /var/log/postgresql/postgresql-error.log
    chown postgres:postgres /var/log/postgresql /var/lib/logrotate
    chown postgres:postgres \
        /var/log/postgresql/postgresql.log \
        /var/log/postgresql/postgresql-slow.log \
        /var/log/postgresql/postgresql-error.log
    chmod 0750 /var/log/postgresql
    chmod 0640 \
        /var/log/postgresql/postgresql.log \
        /var/log/postgresql/postgresql-slow.log \
        /var/log/postgresql/postgresql-error.log
}

start_rsyslog() {
    if command -v rsyslogd >/dev/null 2>&1; then
        mkdir -p /run/rsyslogd
        rsyslogd
    fi
}

start_cron() {
    if command -v cron >/dev/null 2>&1; then
        cron
    fi
}

is_postgres_command() {
    [ "${1:-}" = "postgres" ] || [ "${1:-}" = "" ]
}

validate_replication_mode() {
    case "${POSTGRES_REPLICATION_MODE:=master}" in
        master | replica | standalone) ;;
        *)
            echo "POSTGRES_REPLICATION_MODE must be one of: master, replica, standalone (got: ${POSTGRES_REPLICATION_MODE})." >&2
            exit 1
            ;;
    esac
    export POSTGRES_REPLICATION_MODE
}

validate_init_users() {
    # Only matters before initdb runs; replicas are cloned and never run init scripts.
    if [ "${POSTGRES_REPLICATION_MODE}" = "replica" ] || [ -s "${PGDATA}/PG_VERSION" ]; then
        return
    fi

    local superuser="${POSTGRES_USER:-postgres}"
    local readonly_user="${POSTGRES_READONLY_USER:-}"

    # The read-only role is optional.
    if [ -z "${readonly_user}" ]; then
        return
    fi

    if [ -z "${POSTGRES_READONLY_PASSWORD:-}" ]; then
        echo "POSTGRES_READONLY_PASSWORD is required when POSTGRES_READONLY_USER is set." >&2
        exit 1
    fi

    if [ "${superuser}" = "${readonly_user}" ]; then
        echo "POSTGRES_USER and POSTGRES_READONLY_USER must be different (both are '${superuser}')." >&2
        echo "The read-only role is created with NOSUPERUSER, which cannot be applied to the bootstrap superuser." >&2
        exit 1
    fi
}

bootstrap_replica() {
    if [ "${POSTGRES_REPLICATION_MODE:-master}" != "replica" ] || ! is_postgres_command "$@"; then
        return
    fi

    : "${POSTGRES_PRIMARY_HOST:=postgres-master}"
    : "${POSTGRES_PRIMARY_PORT:=5432}"
    : "${POSTGRES_REPLICATION_USER:=replicator}"
    : "${POSTGRES_REPLICATION_PASSWORD:=replicator-password}"

    mkdir -p "${PGDATA}"
    # 18+ images keep PGDATA under /var/lib/postgresql/<major>/docker.
    chown postgres:postgres "$(dirname "${PGDATA}")"
    chown -R postgres:postgres "${PGDATA}"
    chmod 0700 "${PGDATA}"

    if [ -s "${PGDATA}/PG_VERSION" ]; then
        return
    fi

    # Refuse to clone next to data from another major version (e.g. a 17.x volume).
    local old_dir
    for old_dir in /var/lib/postgresql /var/lib/postgresql/data /var/lib/postgresql/*/docker; do
        if [ "${old_dir}" != "${PGDATA}" ] && [ -s "${old_dir}/PG_VERSION" ]; then
            echo "Found PostgreSQL $(cat "${old_dir}/PG_VERSION") data in ${old_dir}." >&2
            echo "A replica is rebuilt from the primary: remove the replica data volume and start again." >&2
            exit 1
        fi
    done

    echo "Waiting for primary PostgreSQL at ${POSTGRES_PRIMARY_HOST}:${POSTGRES_PRIMARY_PORT}..."
    until PGPASSWORD="${POSTGRES_REPLICATION_PASSWORD}" pg_isready \
        -h "${POSTGRES_PRIMARY_HOST}" \
        -p "${POSTGRES_PRIMARY_PORT}" \
        -U "${POSTGRES_REPLICATION_USER}" \
        -d postgres >/dev/null 2>&1; do
        sleep 2
    done

    echo "Bootstrapping replica from primary..."
    rm -rf "${PGDATA:?}/"*
    PGPASSWORD="${POSTGRES_REPLICATION_PASSWORD}" gosu postgres pg_basebackup \
        -D "${PGDATA}" \
        -R \
        -X stream \
        -h "${POSTGRES_PRIMARY_HOST}" \
        -p "${POSTGRES_PRIMARY_PORT}" \
        -U "${POSTGRES_REPLICATION_USER}"
}

validate_replication_mode
validate_init_users

if [ "$(id -u)" = "0" ]; then
    setup_timezone
    setup_runtime_postgres_config
    setup_log_directory
    start_rsyslog
    bootstrap_replica "$@"
    start_cron
fi

exec docker-entrypoint.sh "$@"
