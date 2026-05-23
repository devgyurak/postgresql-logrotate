ARG POSTGRES_IMAGE=postgres:17.10
FROM ${POSTGRES_IMAGE}

RUN apt-get update \
    && apt-get install -y --no-install-recommends cron logrotate rsyslog tzdata \
    && sed -i 's/^module(load="imklog")/# module(load="imklog")/' /etc/rsyslog.conf \
    && rm -rf /var/lib/apt/lists/*

COPY docker/postgres/postgresql.conf /etc/postgresql/postgresql.conf
COPY docker/logrotate/postgresql /etc/logrotate.d/postgresql
COPY docker/cron/postgresql-logrotate /etc/cron.d/postgresql-logrotate
COPY docker/rsyslog/postgresql.conf /etc/rsyslog.d/49-postgresql.conf
COPY docker/initdb/10-master-init.sh /docker-entrypoint-initdb.d/10-master-init.sh
COPY docker/entrypoint.sh /usr/local/bin/postgres-logrotate-entrypoint.sh

RUN chmod 0644 /etc/postgresql/postgresql.conf \
    && chmod 0644 /etc/logrotate.d/postgresql \
    && chmod 0644 /etc/cron.d/postgresql-logrotate \
    && chmod 0644 /etc/rsyslog.d/49-postgresql.conf \
    && chmod 0755 /docker-entrypoint-initdb.d/10-master-init.sh \
    && chmod 0755 /usr/local/bin/postgres-logrotate-entrypoint.sh

ENTRYPOINT ["postgres-logrotate-entrypoint.sh"]
CMD ["postgres", "-c", "config_file=/etc/postgresql/postgresql.conf"]
