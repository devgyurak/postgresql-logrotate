# PostgreSQL Logrotate Docker

PostgreSQL 공식 Docker 이미지를 기반으로 만든 logrotate 이미지입니다. master/replica streaming replication 구성과 단독(standalone) 실행을 모두 지원합니다.

구성 목표는 다음과 같습니다.

- PostgreSQL `19.0` 기반
- master 1대, replica 1대 streaming replication
- replication 없이 단독(standalone) 실행 지원
- app 서버의 HAProxy를 통한 write/read 라우팅
- 매일 00:00 로그 압축
- 365일이 지난 압축 로그 삭제
- 일반 로그, slow query 로그, error 로그 분리
- 64GB RAM, 1TB SSD 서버 기준 튜닝

## 아키텍처

권장 운영 구조입니다.

```text
app server
  └─ HAProxy
      ├─ :5432 write -> master server:5432
      └─ :5433 read  -> replica server:5432

master server
  └─ postgres-master

replica server
  └─ postgres-replica
```

이 프로젝트의 Compose 파일은 로컬 검증을 위해 master와 replica를 함께 띄울 수 있습니다. 운영에서는 master 서버와 replica 서버에서 필요한 서비스 하나만 실행하세요.

## 이미지

- 베이스 이미지: `postgres:19.0`
- 빌드 이미지: `postgresql-logrotate:19.0`
- Docker Hub 태그: PostgreSQL 버전 태그 기준, 예: `19.0`

PostgreSQL은 `19.x.x`가 아니라 `19.0`처럼 `major.minor` 형식의 버전을 사용합니다.

PostgreSQL 18+ 공식 이미지부터 데이터 경로가 바뀌었습니다.

- `PGDATA`: `/var/lib/postgresql/19/docker`
- 볼륨 마운트 위치: `/var/lib/postgresql` (`/var/lib/postgresql/data`가 아님)

## PostgreSQL 구성

- 복제 방식: PostgreSQL streaming replication
- 복제 모드: async
- replica 모드: hot standby read-only
- master healthcheck: PostgreSQL 응답 가능 + `pg_is_in_recovery() = false`
- replica healthcheck: PostgreSQL 응답 가능 + `pg_is_in_recovery() = true`

주요 설정은 [docker/postgres/postgresql.conf](docker/postgres/postgresql.conf)에 있습니다.

## 서버 사양 기준 튜닝

DDR3 64GB RAM, 1TB SSD 단독 PostgreSQL 서버 기준의 보수적인 설정입니다.

- `max_connections = 300`
- `shared_buffers = 16GB`
- `effective_cache_size = 48GB`
- `maintenance_work_mem = 2GB`
- `work_mem = 16MB`
- `wal_keep_size = 16GB`
- `max_wal_size = 16GB`
- `effective_io_concurrency = 200`
- `random_page_cost = 1.1`

DAU 2만 규모를 전제로 한 기본값입니다. 실제 동시 접속 수가 높으면 app 서버 또는 별도 계층에 PgBouncer 같은 커넥션 풀러를 두는 것이 좋습니다.

## 초기 계정

읽기 전용 계정은 선택 사항입니다. `POSTGRES_READONLY_USER`를 지정한 경우에만 초기화 시 생성됩니다.

- 사용자 변수: `POSTGRES_READONLY_USER` (비우면 생성하지 않음, `POSTGRES_USER`와 달라야 함)
- 비밀번호 변수: `POSTGRES_READONLY_PASSWORD` (사용자를 지정하면 필수)
- 권한: `CONNECT`, `public` 스키마 `USAGE`, 기존 및 신규 테이블/시퀀스 `SELECT`

기본 예시는 [.env.example](.env.example)에 들어 있습니다. 운영에서는 모든 비밀번호를 반드시 변경하세요.

## 단독(standalone) 실행: replication 없이 logrotate만 사용

replication 없이 PostgreSQL 1대에 로그 분리와 logrotate만 붙여 쓰려면 `POSTGRES_REPLICATION_MODE=standalone`으로 실행합니다.

- replication 계정(`replicator`)과 pg_hba의 replication 허용 규칙을 만들지 않습니다.
- 읽기 전용 계정(선택), `POSTGRES_ALLOWED_NETWORK` 접속 허용, 튜닝 설정, 로그 분리/logrotate는 master와 동일하게 적용됩니다.

`docker run` 예시:

```bash
docker run -d --name postgres \
  --restart unless-stopped \
  -p 5432:5432 \
  -e TZ=Asia/Seoul \
  -e POSTGRES_REPLICATION_MODE=standalone \
  -e POSTGRES_DB=app \
  -e POSTGRES_PASSWORD=<change-password> \
  -v postgres-data:/var/lib/postgresql \
  -v postgres-logs:/var/log/postgresql \
  <DOCKERHUB_USERNAME>/postgresql-logrotate:19.0
```

Compose 예시:

```yaml
services:
  postgres:
    image: <DOCKERHUB_USERNAME>/postgresql-logrotate:19.0
    restart: unless-stopped
    environment:
      TZ: Asia/Seoul
      POSTGRES_REPLICATION_MODE: standalone
      POSTGRES_DB: app
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?required}
      # 읽기 전용 계정이 필요할 때만 지정
      POSTGRES_READONLY_USER: ${POSTGRES_READONLY_USER:-}
      POSTGRES_READONLY_PASSWORD: ${POSTGRES_READONLY_PASSWORD:-}
      POSTGRES_ALLOWED_NETWORK: ${POSTGRES_ALLOWED_NETWORK:-0.0.0.0/0}
      POSTGRES_SLOW_QUERY_MS: ${POSTGRES_SLOW_QUERY_MS:-500}
    ports:
      - "5432:5432"
    volumes:
      - postgres-data:/var/lib/postgresql
      - postgres-logs:/var/log/postgresql

volumes:
  postgres-data:
  postgres-logs:
```

`shared_buffers = 16GB` 등 튜닝 값은 64GB RAM 서버 기준입니다. 메모리가 작은 서버라면 [docker/postgres/postgresql.conf](docker/postgres/postgresql.conf)를 조정하세요.

## 로그 관리

로그는 rsyslog로 분리 저장됩니다.

| 종류 | 파일 |
| --- | --- |
| 일반 로그 | `/var/log/postgresql/postgresql.log` |
| slow query 로그 | `/var/log/postgresql/postgresql-slow.log` |
| error 로그 | `/var/log/postgresql/postgresql-error.log` |

기본 slow query 기준은 500ms입니다.

```env
POSTGRES_SLOW_QUERY_MS=500
```

1초 이상 쿼리만 기록하려면 아래처럼 바꿉니다.

```env
POSTGRES_SLOW_QUERY_MS=1000
```

logrotate는 세 로그 파일을 모두 관리합니다.

- 실행 시각: 매일 00:00, 컨테이너 로컬 시간 기준
- 압축: gzip
- 보관: 최대 365개, 365일 초과 파일 삭제
- 예시 파일명: `postgresql.log-20260523.gz`

## 환경 변수

주요 환경 변수입니다.

| 변수 | 설명 | 예시 |
| --- | --- | --- |
| `POSTGRES_VERSION` | 사용할 PostgreSQL 버전 | `19.0` |
| `IMAGE_NAME` | 로컬 이미지 이름 | `postgresql-logrotate` |
| `TZ` | 컨테이너 시간대 | `Asia/Seoul` |
| `POSTGRES_DB` | 초기 DB 이름 | `app` |
| `POSTGRES_REPLICATION_MODE` | `master`, `replica`, `standalone` 중 하나. 기본값 `master` | `master` |
| `POSTGRES_USER` | superuser 이름 | `postgres` |
| `POSTGRES_PASSWORD` | superuser 비밀번호 | 변경 필요 |
| `POSTGRES_MASTER_PORT` | master 서버 외부 포트 | `5432` |
| `POSTGRES_REPLICA_PORT` | replica 서버 외부 포트 | `5433` |
| `POSTGRES_REPLICATION_USER` | replication 사용자 | `replicator` |
| `POSTGRES_REPLICATION_PASSWORD` | replication 비밀번호 | 변경 필요 |
| `POSTGRES_PRIMARY_HOST` | replica가 접속할 master 주소 | `10.0.0.10` |
| `POSTGRES_PRIMARY_PORT` | replica가 접속할 master 포트 | `5432` |
| `POSTGRES_REPLICATION_NETWORK` | master가 허용할 replica IP 대역 | `10.0.0.20/32` |
| `POSTGRES_ALLOWED_NETWORK` | client 접속 허용 대역 | `10.0.0.30/32` |
| `POSTGRES_READONLY_USER` | 읽기 전용 사용자(선택). 비우면 생성 안 함. `POSTGRES_USER`와 달라야 함 | `devgyurak` |
| `POSTGRES_READONLY_PASSWORD` | 읽기 전용 사용자 비밀번호. 사용자를 지정하면 필수 | 변경 필요 |
| `POSTGRES_SLOW_QUERY_MS` | slow query 기준 ms | `500` |

## 운영 배포

먼저 각 서버에 `.env`를 준비합니다.

```bash
cp .env.example .env
```

운영에서는 아래 값들을 반드시 실제 값으로 바꾸세요.

- `POSTGRES_PASSWORD`
- `POSTGRES_REPLICATION_PASSWORD`
- `POSTGRES_READONLY_PASSWORD` (읽기 전용 계정을 쓰는 경우)
- `POSTGRES_REPLICATION_NETWORK`
- `POSTGRES_ALLOWED_NETWORK`

### Master 서버

예시 IP:

- master server: `10.0.0.10`
- replica server: `10.0.0.20`
- app server: `10.0.0.30`

master 서버의 `.env` 예시입니다.

```env
POSTGRES_VERSION=19.0
IMAGE_NAME=postgresql-logrotate
TZ=Asia/Seoul

POSTGRES_DB=app
POSTGRES_USER=postgres
POSTGRES_PASSWORD=change-master-password
POSTGRES_MASTER_PORT=5432

POSTGRES_REPLICATION_USER=replicator
POSTGRES_REPLICATION_PASSWORD=change-replication-password
POSTGRES_REPLICATION_NETWORK=10.0.0.20/32
POSTGRES_ALLOWED_NETWORK=10.0.0.30/32

# 읽기 전용 계정이 필요 없으면 두 값을 비워 두세요.
POSTGRES_READONLY_USER=devgyurak
POSTGRES_READONLY_PASSWORD=change-readonly-password
POSTGRES_SLOW_QUERY_MS=500
```

master만 실행합니다.

```bash
docker compose up -d --build postgres-master
```

### Replica 서버

replica 서버의 `.env` 예시입니다.

```env
POSTGRES_VERSION=19.0
IMAGE_NAME=postgresql-logrotate
TZ=Asia/Seoul

POSTGRES_REPLICA_PORT=5432

POSTGRES_PRIMARY_HOST=10.0.0.10
POSTGRES_PRIMARY_PORT=5432
POSTGRES_REPLICATION_USER=replicator
POSTGRES_REPLICATION_PASSWORD=change-replication-password

POSTGRES_SLOW_QUERY_MS=500
```

replica만 실행합니다.

```bash
docker compose up -d --build postgres-replica
```

replica 데이터 디렉터리가 비어 있으면 master가 준비될 때까지 기다린 뒤 `pg_basebackup -R -X stream`으로 자동 초기화됩니다.

## App 서버 HAProxy 예시

app 서버에 HAProxy를 두고 애플리케이션은 HAProxy로 접속합니다.

- write endpoint: `app-server:5432`
- read endpoint: `app-server:5433`

`/etc/haproxy/haproxy.cfg` 예시입니다.

```cfg
global
    log stdout format raw local0
    maxconn 4096

defaults
    log global
    mode tcp
    option tcplog
    timeout connect 5s
    timeout client 1m
    timeout server 1m

frontend postgres_write
    bind *:5432
    default_backend postgres_master

backend postgres_master
    option tcp-check
    tcp-check connect
    server master 10.0.0.10:5432 check

frontend postgres_read
    bind *:5433
    default_backend postgres_replica

backend postgres_replica
    option tcp-check
    tcp-check connect
    server replica 10.0.0.20:5432 check
```

애플리케이션에서는 쓰기 쿼리와 읽기 쿼리의 커넥션을 분리하세요.

```text
DATABASE_WRITE_URL=postgresql://postgres:<password>@app-server:5432/app
DATABASE_READ_URL=postgresql://<readonly-user>:<password>@app-server:5433/app
```

이 HAProxy 예시는 TCP 생존 확인만 합니다. 더 엄격하게 master/replica 역할까지 확인하려면 HAProxy의 `external-check` 스크립트나 별도 HTTP health exporter를 붙여 `pg_is_in_recovery()` 결과를 검사하세요.

## 상태 확인

컨테이너 상태 확인:

```bash
docker compose ps
```

master에서 replication 연결 상태 확인:

```bash
docker compose exec postgres-master psql -U postgres -d app -c "select application_name, state, sync_state from pg_stat_replication;"
```

replica가 recovery 상태인지 확인:

```bash
docker compose exec postgres-replica psql -U postgres -d app -c "select pg_is_in_recovery();"
```

로그 확인:

```bash
docker compose exec postgres-master ls -lh /var/log/postgresql
docker compose exec postgres-master tail -f /var/log/postgresql/postgresql.log
docker compose exec postgres-master tail -f /var/log/postgresql/postgresql-slow.log
docker compose exec postgres-master tail -f /var/log/postgresql/postgresql-error.log
```

수동 logrotate 테스트:

```bash
docker compose exec postgres-master logrotate -f -s /var/lib/logrotate/status /etc/logrotate.d/postgresql
docker compose exec postgres-master ls -lh /var/log/postgresql
```

## 로컬 검증

한 머신에서 master와 replica를 같이 띄워볼 수 있습니다.

```bash
cp .env.example .env
docker compose up -d --build
docker compose ps
```

로컬에서 master는 기본 `5432`, replica는 기본 `5433`으로 노출됩니다.

이미 같은 포트를 쓰고 있다면 임시 포트를 지정하세요.

```bash
POSTGRES_MASTER_PORT=15432 POSTGRES_REPLICA_PORT=15433 docker compose up -d --build
```

## Docker Hub 자동 배포

`main` 브랜치에 push하면 GitHub Actions가 이미지를 빌드하고 Docker Hub에 push합니다.

GitHub 저장소의 `Settings > Secrets and variables > Actions`에 아래 시크릿을 등록하세요.

- `DOCKERHUB_USERNAME`: Docker Hub 사용자명
- `DOCKERHUB_TOKEN`: Docker Hub Access Token

PostgreSQL 버전을 바꿔 배포하려면 GitHub Actions variable에 아래 값을 등록하거나 수정하세요. 없으면 기본값 `19.0`을 사용합니다.

```text
POSTGRES_VERSION=19.0
```

기본 Docker Hub 이미지 이름은 아래와 같습니다.

```text
DOCKERHUB_USERNAME/postgresql-logrotate
```

push되는 태그는 실제 사용할 PostgreSQL 버전을 기준으로 생성됩니다.

- `19.0`
- `sha-<커밋 SHA>`

## 운영 주의 사항

- 기본 `.env.example`의 비밀번호는 예시입니다. 운영에서는 반드시 변경하세요.
- `POSTGRES_REPLICATION_NETWORK`는 replica 서버 IP로 제한하세요.
- `POSTGRES_ALLOWED_NETWORK`는 app 서버 또는 HAProxy 서버 IP로 제한하세요.
- replica는 읽기 전용입니다. 쓰기 트래픽은 반드시 master endpoint로 보내세요.
- async replication이므로 master 장애 직전의 일부 WAL이 replica에 반영되지 않았을 수 있습니다.
- failover 자동 승격은 이 프로젝트 범위에 포함되어 있지 않습니다. 자동 failover가 필요하면 Patroni, repmgr 같은 관리 계층을 추가하세요.
- PostgreSQL 컨테이너의 `/var/lib/postgresql`와 `/var/log/postgresql` 볼륨은 서버 디스크 백업 정책에 포함하세요.
- `17.x` 데이터 볼륨은 `19.0` 이미지로 바로 띄울 수 없습니다. 메이저 버전 간 데이터 형식이 달라 `pg_dump`/`pg_restore` 또는 `pg_upgrade`로 이전해야 합니다.
  - 17 볼륨을 그대로 붙이면 master/standalone은 공식 entrypoint가, replica는 이 이미지의 entrypoint가 오류를 내고 기동을 중단합니다. 빈 DB로 새로 뜨지 않습니다.
  - 권장 순서: 17 master에서 `pg_dumpall`로 백업 → 새 볼륨으로 19 master 실행 후 복원 → replica는 기존 볼륨을 지우고 다시 실행해 `pg_basebackup`으로 재구성.
