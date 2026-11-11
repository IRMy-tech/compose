#!/bin/sh
# IRMy evaluation stack — creates the secrets the services read as files.
#
# Runs as the one-shot `secrets-init` service, before anything else. Safe to run
# on every `docker compose up`: a secret that already exists is kept, so
# passwords and keys stay stable for the life of the volume. A value set in .env
# (POSTGRES_PASSWORD, ...) wins over a generated one.
#
# Layout under /secrets (one Docker volume each, so a service can be given its
# own and nothing else — a subdirectory of one volume cannot be mounted before
# it exists, and Compose creates the containers before this runs):
#   .state/<name>        the resolved value of each secret (mounted nowhere else)
#   <service>/<name>     the subset that service needs — the same subset the Helm
#                        chart mounts into it. The service mounts its volume at
#                        /etc/irmy/secrets.
#
# EVALUATION ONLY: see README.md.
set -eu

ROOT=/secrets
STATE=$ROOT/.state

umask 077
mkdir -p "$STATE"

# Hex keeps generated values alphanumeric, which the platform requires of the
# HMAC (33-63 chars) and encryption (43-63 chars) keys. No trailing newline:
# not every service trims secret files.
generate() { openssl rand -hex "$1" | tr -d '\n'; }

# keep NAME VALUE BYTES — VALUE from .env if set, else the value kept from an
# earlier run, else BYTES random bytes.
keep() {
    if [ -n "$2" ]; then
        printf '%s' "$2" > "$STATE/$1"
    elif [ ! -s "$STATE/$1" ]; then
        generate "$3" > "$STATE/$1"
    fi
}

# optional NAME VALUE — no generated fallback: unset means the secret does not
# exist (Redis without authentication).
optional() {
    if [ -n "$2" ]; then
        printf '%s' "$2" > "$STATE/$1"
    else
        rm -f "$STATE/$1"
    fi
}

keep postgreSQLUser     "${POSTGRES_USER:-}"      0
keep postgreSQLPassword "${POSTGRES_PASSWORD:-}" 16
keep rabbitUser         "${RABBITMQ_USER:-}"      0
keep rabbitPassword     "${RABBITMQ_PASSWORD:-}" 16
keep hmacSecret         "${HMAC_SECRET:-}"       24
keep encryptionKey      "${ENCRYPTION_KEY:-}"    24
optional redisUser      "${REDIS_USER:-}"
optional redisPassword  "${REDIS_PASSWORD:-}"

# The user names have no sensible random value; the compose file defaults them.
for name in postgreSQLUser rabbitUser; do
    [ -s "$STATE/$name" ] || { echo "secrets-init: $name is empty" >&2; exit 1; }
done

# RS256 pair: user-management signs tokens, every other service verifies them.
if [ ! -s "$STATE/jwtPrivateKey" ] || [ ! -s "$STATE/jwtPublicKey" ]; then
    openssl genrsa -out "$STATE/jwtPrivateKey" 2048 2>/dev/null
    openssl rsa -in "$STATE/jwtPrivateKey" -pubout -out "$STATE/jwtPublicKey" 2>/dev/null
fi

ALL="postgreSQLUser postgreSQLPassword rabbitUser rabbitPassword redisUser redisPassword
     hmacSecret encryptionKey jwtPrivateKey jwtPublicKey"

# publish SERVICE NAME... — copy the named secrets into SERVICE's directory and
# remove everything else from it. Files are overwritten in place (never the
# directory), so a container that already mounted it keeps seeing it.
# 0444, like the chart: the images run as a non-root user of their own choosing.
publish() {
    dir=$ROOT/$1
    shift
    mkdir -p "$dir"
    chmod 755 "$dir"
    for name in $ALL; do
        case " $* " in
            *" $name "*)
                if [ -s "$STATE/$name" ]; then cp "$STATE/$name" "$dir/$name"; else rm -f "$dir/$name"; fi ;;
            *) rm -f "$dir/$name" ;;
        esac
    done
    find "$dir" -type f -exec chmod 644 {} +
}

PG="postgreSQLUser postgreSQLPassword"
MQ="rabbitUser rabbitPassword"
REDIS="redisUser redisPassword"

# The subsets below are the `secrets` lists of the chart's deployments.
publish user-management        $PG $MQ $REDIS hmacSecret jwtPublicKey jwtPrivateKey encryptionKey
publish application-management $PG $MQ $REDIS hmacSecret jwtPublicKey
publish connection-management  $PG $MQ hmacSecret jwtPublicKey
publish incident-management    $PG $MQ $REDIS hmacSecret jwtPublicKey
publish plugin-management      $PG $MQ $REDIS hmacSecret encryptionKey jwtPublicKey
publish analytics              $PG $REDIS jwtPublicKey
publish audit-log              $PG $MQ $REDIS hmacSecret jwtPublicKey
publish scheduler              $PG $MQ hmacSecret
publish alert-listener         $PG $MQ $REDIS hmacSecret jwtPublicKey
publish db-migrator            $PG

# The bundled dependencies read their credentials from the same place
# (POSTGRES_*_FILE, RABBITMQ_DEFAULT_*_FILE).
publish postgres               $PG
publish rabbitmq               $MQ

echo "secrets-init: done"
