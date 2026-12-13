# Pelican Panel image for syncstorage-rs (Firefox Sync).
#
# The upstream project publishes a PostgreSQL build of the combined
# Syncstorage + Tokenserver binary. This image adds a local PostgreSQL server
# and a small entrypoint so one Pelican server is a complete, self-contained
# Sync deployment.
#
# Build:
#   docker build -f pelican/Dockerfile -t ghcr.io/voiddeficit/syncstorage-rs-pelican:latest pelican
#
# The base image is linux/amd64 only. See PELICAN.md for details.

ARG BASE_IMAGE=ghcr.io/mozilla-services/syncstorage-rs/syncserver-postgres:0.25.2
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.source="https://github.com/VoidDeficit/syncstorage-rs-pelican" \
      org.opencontainers.image.description="syncstorage-rs (Firefox Sync) with a bundled PostgreSQL server for Pelican Panel" \
      org.opencontainers.image.licenses="MPL-2.0"

USER root

# PostgreSQL 17 is the default in Debian 13 (trixie). We only need the server
# binaries: the data directory lives in the Pelican server volume.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends postgresql-17 postgresql-client-17 tini; \
    rm -rf /var/lib/apt/lists/* /var/lib/postgresql /var/cache/apt/archives/*; \
    for bin in /usr/lib/postgresql/17/bin/*; do ln -sf "$bin" /usr/local/bin/; done; \
    # Pelican/Wings runs containers as UID 999 (GID 987) with a read-only root.
    # Bake a passwd entry so initdb/postgres can resolve the user, and leave
    # /etc/passwd writable in case the panel uses a different UID.
    echo 'container:x:999:987::/home/container:/bin/sh' >> /etc/passwd; \
    echo 'container:x:987:' >> /etc/group; \
    chmod 666 /etc/passwd; \
    mkdir -p /home/container; \
    chown 999:987 /home/container; \
    chmod 755 /home/container

COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh

ENV HOME=/home/container \
    PATH=/usr/local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

WORKDIR /home/container
STOPSIGNAL SIGINT
USER 999:987
ENTRYPOINT ["/usr/bin/tini", "--", "/entrypoint.sh"]
