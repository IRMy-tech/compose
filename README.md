# IRMy — Docker Compose

> ## ⚠️ For evaluation only — not for production
>
> This installation is for **trying IRMy out**. We do not recommend it for
> production, and the bundled PostgreSQL, RabbitMQ and Redis even less so:
>
> - **One replica of everything.** No high availability; a restart is downtime.
> - **No backups.** All data lives in local Docker volumes.
> - **The bundled PostgreSQL, RabbitMQ and Redis are untuned and unhardened.**
>   Redis runs without authentication. Passwords are generated for you and kept
>   in a Docker volume.
> - **No TLS.** Plain HTTP on the ports below.
> - **Upgrades are not rehearsed** on this setup.
>
> For production use the [Helm chart](../helm) with your own, properly operated
> PostgreSQL and RabbitMQ.

[IRMy](https://irmy.tech) is an open-source, self-hosted incident response
management platform. This directory runs all of it — the same services and
configuration as the Helm chart — on one machine with Docker Compose.

## Requirements

| | Version |
|---|---|
| Docker Compose | **2.23.1+** (inline `configs` content) |
| Memory | about **4 GiB** free for IRMy, plus what PostgreSQL / RabbitMQ / Redis take |

## Quick start

```bash
docker login <registry hostname>
cp .env.example .env
docker compose up -d
```

`.env.example` switches on the bundled PostgreSQL, RabbitMQ and Redis
(`COMPOSE_PROFILES=postgres,rabbitmq,redis`), so that is all. The first start
creates the secrets, applies the database migrations and then starts the
services; give it a minute.

Open **http://localhost:8080**. The first user you create becomes the
organisation's Owner.

```bash
docker compose ps -a       # everything should be running; db-migrator and secrets-init exit 0
docker compose logs -f     # or name a service: docker compose logs -f application-management
```

### Images

Images are `<IRMY_REGISTRY>/<repository>:<tag>`, with the registry
`docker.io/irmy` by default. The tags in `compose.yaml` are the **current dev
builds**; to pin a release, set the `*_TAG` variables in `.env`. If your registry
needs credentials, `docker login <registry>` first. To use a mirror or a private
registry, set `IRMY_REGISTRY`.

### Services crash with exit code 132

`docker compose ps` shows Python services restarting with `Restarting (132)` and
`docker compose logs` is empty: the process died with *Illegal instruction*
before it could log anything. This is an arm64 host problem (Apple Silicon): older
Docker Desktop VMs (engine 27.x, Desktop 4.38) advertise the SVE2 CPU feature
without SVE, and the OpenSSL bundled in `cryptography` 47+ trusts that and runs an
SVE instruction when it is imported ([pyca/cryptography#14733](https://github.com/pyca/cryptography/issues/14733)).

**The fix is to update Docker Desktop.** Until then `compose.yaml` sets
`OPENSSL_armcap=0` on the services, which makes OpenSSL skip its CPU feature
detection: they run natively, with only OpenSSL's ARM crypto acceleration off.
It does nothing on amd64 hosts. Once Docker Desktop is current, delete the two
`OPENSSL_armcap` lines in `compose.yaml`.

## Choosing dependencies

IRMy needs PostgreSQL, RabbitMQ and Redis. `COMPOSE_PROFILES` in `.env` decides
which of them this stack runs for you:

| Profile | Runs | Without it, set in `.env` |
|---|---|---|
| `postgres` | PostgreSQL 17 | `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| `rabbitmq` | RabbitMQ 4 | `RABBITMQ_HOST`, `RABBITMQ_PORT`, `RABBITMQ_VHOST`, `RABBITMQ_USER`, `RABBITMQ_PASSWORD` |
| `redis` | Redis 7.4, no authentication | `REDIS_HOST`, `REDIS_PORT`, and `REDIS_USER` / `REDIS_PASSWORD` if it has authentication |

Any combination works, for example `COMPOSE_PROFILES=redis` to use your own
PostgreSQL and RabbitMQ. Versions IRMy needs: PostgreSQL 16+ (the database must
already exist; the migrator creates the tables), RabbitMQ 4+ (the user must be
allowed to declare exchanges and queues in the vhost, which may contain only
letters, digits and underscores — `irmy` by default, not `/`), Redis 7+ when
authenticated.

With your own PostgreSQL or RabbitMQ the password is **required** in `.env`;
otherwise a random one is generated and it will not match yours.

The bundled PostgreSQL and RabbitMQ take their user and password only the first
time their data volume is created.

## How you reach it

Four ports are published, on **this machine only** by default:

| Port | What | Chart equivalent |
|---|---|---|
| `8080` | The UI and every backend API under its prefix (`/application_management/`, …) | `appHost` |
| `8081` | Webhooks from monitoring systems (alert-listener) | `alertsHost` |
| `8082` | Plugin callbacks — OAuth redirects, incoming webhooks (only `/api/interface`) | `pluginsHost` |
| `8083` | API for service accounts (CI, scripts, Terraform), and `/mcp` | `apiHost` |

The bundled RabbitMQ management UI is on `127.0.0.1:15672`.

To use IRMy from another machine, or to receive webhooks, set in `.env`:

```bash
BIND_ADDRESS=0.0.0.0
APP_HOST=irmy.example.com:8080          # as host[:port], no scheme
ALERTS_HOST=irmy.example.com:8081
PLUGINS_HOST=irmy.example.com:8082
```

`*_HOST` is only what IRMy shows and builds links from (the webhook URL to copy,
plugin callback URLs, links in notifications): it does not change where anything
listens. It has to be the address people actually use. Plugins that call back
from the internet (Slack, Jira, …) need `PLUGINS_HOST` to be reachable from there.

There is no TLS. To serve HTTPS, put your own reverse proxy in front of the four
ports and set `EXTERNAL_PROTOCOL=https`.

## Operating

```bash
docker compose up -d                      # start / apply .env changes
docker compose pull && docker compose up -d   # new image tags: migrations run first
docker compose down                       # stop; data stays in the volumes
docker compose down -v                    # stop and DELETE all data and secrets
```

A change in `.env` is applied by `docker compose up -d`, which recreates the
services whose configuration changed. A changed secret does not count as such
a change: add `--force-recreate` so the services read it. The database migrations run
as the `db-migrator` service before the services start; if they fail, nothing
else starts — see `docker compose logs db-migrator`.

### Secrets

`secrets-init` generates the JWT key pair, the HMAC secret and the encryption key
on the first start, plus the passwords of the bundled dependencies, and keeps
them in Docker volumes, one per service. Each service gets only the secrets it needs, as
files, exactly as with the chart. To use your own, set `HMAC_SECRET` and
`ENCRYPTION_KEY` in `.env` (alphanumeric, 33–63 and 43–63 characters) before the
first start.

`docker compose down -v` removes the secrets together with the database, so a
fresh start generates new ones. Do not change `ENCRYPTION_KEY` once data exists:
what was encrypted with the old key becomes unreadable.

### Data retention

`GARBAGE_COLLECTION_ENABLED=true` makes the services delete, every night at
`GARBAGE_COLLECTION_SCHEDULE` (cron, UTC), what is older than the
`GARBAGE_COLLECTION_*_MONTHS` retention: closed alerts, closed incidents without open
action items, the audit log, and ended on-call shifts, overrides and rotations. Off by
default: nothing is deleted.

### MCP server

`API_MCP_ENABLED=true` turns on the read-only MCP endpoint at
`http://localhost:8083/mcp`, for AI assistants authenticated with a service
account key. Off by default: with it, IRMy data reaches the AI model provider of
whoever connects.

`API_MCP_WRITE_ENABLED=true` adds tools that create and change data, and
`API_MCP_DESTRUCTIVE_ENABLED=true` also those that delete it (api 0.5.0+). Each
needs the switch before it, or api does not start. The agent acts with the service
account's permissions: give it a dedicated account whose role allows only what it
should do.

## What is where

| File | What |
|---|---|
| `compose.yaml` | The stack. Mirrors the chart: same services, config keys and per-service secrets |
| `.env.example` | Every setting, documented. Copy to `.env` |
| `secrets-init.sh` | Creates the secrets (run by the `secrets-init` service) |

Each service is named as in the chart (`user-management`, `application-management`,
…). `proxy` (nginx) routes the UI and the backend APIs; `db-migrator` replaces the
chart's migration hook.
