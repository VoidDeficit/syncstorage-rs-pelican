#!/bin/bash
# Entrypoint for the Pelican Panel syncstorage-rs image.
#
# Starts an optional local PostgreSQL, prepares the Syncserver environment and
# then runs the command Pelican puts in $STARTUP (normally /app/bin/syncserver).
# Everything persistent lives in /home/container, which Wings mounts from the
# server volume.

set -Eeuo pipefail

log() { printf '[syncstorage-pelican] %s\n' "$*"; }
die() { log "ERROR: $*"; exit 1; }

gen_secret() { od -An -tx1 -N32 /dev/urandom | tr -d ' \n'; }

# Pelican normally runs as 999. The image bakes that user in; if the panel is
# configured with another UID, make it resolvable for initdb/postgres.
if ! getent passwd "$(id -u)" >/dev/null 2>&1; then
    if [ -w /etc/passwd ]; then
        echo "container:x:$(id -u):$(id -g)::/home/container:/bin/sh" >> /etc/passwd
    else
        log "WARNING: UID $(id -u) has no passwd entry and /etc/passwd is read-only."
        log "WARNING: PostgreSQL may refuse to start; use UID 999 in Wings or rebuild the image."
    fi
fi

cd /home/container || die "cannot cd to /home/container"

SECRETS_FILE=/home/container/.sync_secrets
if [ ! -s "$SECRETS_FILE" ]; then
    log "Generating master and metrics secrets in .sync_secrets"
    (
        umask 077
        {
            printf 'SYNC_MASTER_SECRET=%s\n' "$(gen_secret)"
            printf 'SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET=%s\n' "$(gen_secret)"
        } > "$SECRETS_FILE"
    )
fi
chmod 600 "$SECRETS_FILE" 2>/dev/null || true

read_secret() {
    sed -n "s/^$1=//p" "$SECRETS_FILE" | head -n 1
}

if [ -z "${SYNC_MASTER_SECRET:-}" ]; then
    SYNC_MASTER_SECRET=$(read_secret SYNC_MASTER_SECRET)
fi
[ -n "$SYNC_MASTER_SECRET" ] || die "SYNC_MASTER_SECRET is empty"

if [ -z "${SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET:-}" ]; then
    SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET=$(read_secret SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET)
fi
[ -n "$SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET" ] || \
    SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET="$SYNC_MASTER_SECRET"

export SYNC_MASTER_SECRET \
       SYNC_TOKENSERVER__FXA_METRICS_HASH_SECRET

# Server basics. SYNC_PORT must be the Pelican allocation port.
: "${SERVER_PORT:=8000}"
: "${SYNC_PORT:=$SERVER_PORT}"
: "${SYNC_HOST:=0.0.0.0}"
: "${SYNC_HUMAN_LOGS:=1}"
: "${SYNC_ENVIRONMENT:=prod}"
: "${RUST_LOG:=info}"
: "${SYNC_TOKENSERVER__ALLOW_NEW_USERS:=true}"
: "${SYNC_TOKENSERVER__FXA_EMAIL_DOMAIN:=api.accounts.firefox.com}"
: "${SYNC_TOKENSERVER__FXA_OAUTH_SERVER_URL:=https://oauth.accounts.firefox.com}"

export SERVER_PORT SYNC_PORT SYNC_HOST SYNC_HUMAN_LOGS SYNC_ENVIRONMENT RUST_LOG \
       SYNC_TOKENSERVER__ALLOW_NEW_USERS \
       SYNC_TOKENSERVER__FXA_EMAIL_DOMAIN \
       SYNC_TOKENSERVER__FXA_OAUTH_SERVER_URL

# The URL Firefox uses. Set this before the first start: the tokenserver writes
# it into the nodes table and existing users keep the node they were assigned.
SYNC_PUBLIC_URL="${SYNC_PUBLIC_URL:-}"
SYNC_PUBLIC_URL="${SYNC_PUBLIC_URL%/}"
if [ -z "$SYNC_PUBLIC_URL" ]; then
    SYNC_PUBLIC_URL="http://127.0.0.1:${SYNC_PORT}"
    log "WARNING: SYNC_PUBLIC_URL is empty; using $SYNC_PUBLIC_URL."
    log "WARNING: Firefox needs the public HTTPS URL, e.g. https://sync.example.com."
fi
case "$SYNC_PUBLIC_URL" in
    http://*|https://*) ;;
    *) die "SYNC_PUBLIC_URL must start with http:// or https:// (got: $SYNC_PUBLIC_URL)" ;;
esac
# Tokenserver stores this in nodes.node, which is VARCHAR(64).
if [ "${#SYNC_PUBLIC_URL}" -gt 64 ]; then
    die "SYNC_PUBLIC_URL must be 64 characters or fewer (got ${#SYNC_PUBLIC_URL}): $SYNC_PUBLIC_URL"
fi
export SYNC_PUBLIC_URL
export SYNC_TOKENSERVER__INIT_NODE_URL="$SYNC_PUBLIC_URL"
export SYNC_TOKENSERVER__ENABLED=true
export SYNC_TOKENSERVER__NODE_TYPE=postgres
export SYNC_TOKENSERVER__RUN_MIGRATIONS=true

LOCAL_PG=0
PGDATA=/home/container/postgres
PGPORT=5432
PGUSER=sync
PGDB=syncserver
PGPASS_FILE=/home/container/.pgpass_sync
PGLOG=/home/container/postgres.log

if [ -n "${SYNC_EXTERNAL_DATABASE_URL:-}" ]; then
    log "Using external PostgreSQL database; the bundled server is disabled"
    export SYNC_SYNCSTORAGE__DATABASE_URL="$SYNC_EXTERNAL_DATABASE_URL"
    export SYNC_TOKENSERVER__DATABASE_URL="$SYNC_EXTERNAL_DATABASE_URL"
else
    LOCAL_PG=1
    mkdir -p "$PGDATA"

    if [ ! -s "$PGPASS_FILE" ]; then
        (
            umask 077
            gen_secret > "$PGPASS_FILE"
        )
    fi
    PGPASSWORD_LOCAL=$(cat "$PGPASS_FILE")
    [ -n "$PGPASSWORD_LOCAL" ] || die "could not read $PGPASS_FILE"

    if [ ! -s "$PGDATA/PG_VERSION" ]; then
        log "Initialising PostgreSQL in $PGDATA"
        printf '%s\n' "$PGPASSWORD_LOCAL" > /tmp/pgpass_init
        if ! initdb -D "$PGDATA" -U "$PGUSER" --pwfile=/tmp/pgpass_init \
                --auth=scram-sha-256 --encoding=UTF8 --locale=C >>"$PGLOG" 2>&1; then
            rm -f /tmp/pgpass_init
            tail -n 50 "$PGLOG" || true
            die "initdb failed"
        fi
        rm -f /tmp/pgpass_init
    fi

    # A crashed container can leave a pid file that matches a new PID.
    rm -f "$PGDATA/postmaster.pid"

    log "Starting PostgreSQL on 127.0.0.1:$PGPORT"
    if ! pg_ctl -D "$PGDATA" -l "$PGLOG" -w \
            -o "-c listen_addresses=127.0.0.1 -p $PGPORT -k /tmp" start; then
        tail -n 50 "$PGLOG" || true
        die "PostgreSQL failed to start"
    fi

    ready=0
    for _ in $(seq 1 60); do
        if pg_isready -q -h 127.0.0.1 -p "$PGPORT" -U "$PGUSER"; then
            ready=1
            break
        fi
        sleep 1
    done
    [ "$ready" = 1 ] || { tail -n 50 "$PGLOG" || true; die "PostgreSQL did not become ready"; }

    if ! PGPASSWORD="$PGPASSWORD_LOCAL" psql -h 127.0.0.1 -p "$PGPORT" -U "$PGUSER" \
            -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$PGDB'" | grep -qx 1; then
        log "Creating database $PGDB"
        PGPASSWORD="$PGPASSWORD_LOCAL" createdb -h 127.0.0.1 -p "$PGPORT" -U "$PGUSER" "$PGDB"
    fi

    DB_URL="postgres://${PGUSER}:${PGPASSWORD_LOCAL}@127.0.0.1:${PGPORT}/${PGDB}"
    export SYNC_SYNCSTORAGE__DATABASE_URL="$DB_URL"
    export SYNC_TOKENSERVER__DATABASE_URL="$DB_URL"
fi

cleanup() {
    trap - EXIT TERM INT
    if [ -n "${CHILD:-}" ] && kill -0 "$CHILD" 2>/dev/null; then
        kill -TERM "$CHILD" 2>/dev/null || true
        wait "$CHILD" 2>/dev/null || true
    fi
    if [ "$LOCAL_PG" = 1 ]; then
        pg_ctl -D "$PGDATA" -m fast -w stop >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT TERM INT

STARTUP="${STARTUP:-/app/bin/syncserver}"
# Pelican may pass {{VAR}} placeholders in the startup command.
STARTUP=$(printf '%s' "$STARTUP" | sed -e 's/{{/${/g' -e 's/}}/}/g')

log "Public URL: $SYNC_PUBLIC_URL"
log "Listening on $SYNC_HOST:$SYNC_PORT"
log "Starting: $STARTUP"

# exec inside the background shell so $! is the server process, not a wrapper.
bash -c "exec $STARTUP" &
CHILD=$!

set +e
wait "$CHILD"
code=$?
set -e
exit "$code"
