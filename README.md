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
> For production use the [Helm chart](https://github.com/IRMy-tech/helm/pkgs/container/charts%2Firmy) with your own, properly operated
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
| `redis` | Valkey 9.2 (Redis-compatible), no authentication | `REDIS_HOST`, `REDIS_PORT`, and `REDIS_USER` / `REDIS_PASSWORD` if it has authentication |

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

One port is enough, as with the chart's one host: everything is served on
port `8080` (on **this machine only** by default), each part under its own path:

| Path | What | Reached by |
|---|---|---|
| `/` | The UI and every backend API under its prefix (`/application_management/`, …) | Your users |
| `/alert_listener/` | Webhooks: `http://<app>/alert_listener/alerts/<connection id>` | Your monitoring tools |
| `/api/interface/` | Plugin callbacks — OAuth redirects, incoming webhooks | Third-party services |
| `/public-api/` | API for service accounts (CI, scripts, Terraform), and `/public-api/mcp` | Automation, AI assistants |

Plugin callbacks on the app port are served sandboxed
(`Content-Security-Policy: sandbox`): a plugin page cannot run scripts on the
UI's origin. The bundled RabbitMQ management UI is on `127.0.0.1:15672`.

To use IRMy from another machine, or to receive webhooks, set in `.env`:

```bash
BIND_ADDRESS=0.0.0.0
APP_HOST=irmy.example.com:8080          # as host[:port], no scheme
```

`APP_HOST` is only what IRMy shows and builds links from (the webhook URL to
copy, plugin callback URLs, links in notifications): it does not change where
anything listens. It has to be the address people actually use. Plugins that
call back from the internet (Slack, Jira, …) need it reachable from there.

### A port of its own

Like a part with a host of its own in the chart, webhooks, plugin callbacks and
the API can each be given a port of their own — for example to expose only the
plugin callbacks to the internet while the UI stays internal:

| Port | What | Set in `.env` |
|---|---|---|
| `8081` | Webhooks, at `/` | `ALERTS_HOST` |
| `8082` | Plugin callbacks, only `/api/interface/` | `PLUGINS_HOST` |
| `8083` | API for service accounts at `/`, and `/mcp` | `API_HOST` |

Setting a part's `*_HOST` (as host[:port], the address its port is reached on)
moves the part to its port: it is no longer served on the app port, and IRMy
shows and builds that part's URLs from it. Until then the port answers 404. The
ports are changed with `PORT_ALERTS`, `PORT_PLUGINS` and `PORT_API`.

There is no TLS. To serve HTTPS, put your own reverse proxy in front of the
ports and set `EXTERNAL_PROTOCOL=https`; the proxy passes on its
`X-Forwarded-Proto`.

## Operating

```bash
docker compose up -d                      # start / apply .env changes
git pull && docker compose up -d          # new release: new images, migrations run first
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
`http://localhost:8080/public-api/mcp` (or `/mcp` on the API's own port), for AI assistants authenticated with a service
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
| `.gitattributes` | Keeps LF line endings on every OS |

Each service is named as in the chart (`user-management`, `application-management`,
…). `proxy` (nginx) routes the UI and the backend APIs; `db-migrator` replaces the
chart's migration hook.
