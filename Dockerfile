# syntax=docker/dockerfile:1
#
# Build from the folder that holds both AtticAPI/ and Server/:
#   docker build -f Server/Dockerfile -t attic .

# ---- Server ----
FROM swift:6.2-noble AS build
WORKDIR /src
COPY AtticAPI ./AtticAPI
COPY Server/Package.swift Server/Package.resolved* ./Server/
RUN cd Server && swift package resolve
COPY Server ./Server
RUN cd Server \
    && swift build -c release --static-swift-stdlib --product attic \
    && mkdir -p /staging \
    && cp "$(swift build -c release --show-bin-path)/attic" /staging/attic \
    && cp -R Resources /staging/Resources

# ---- Caddy with the Cloudflare DNS module (for a Let's Encrypt certificate at home) ----
FROM caddy:2-builder AS caddy
RUN xcaddy build --with github.com/caddy-dns/cloudflare

# ---- Runtime ----
FROM ubuntu:noble
ARG TARGETARCH
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata curl gnupg libcap2-bin libsqlite3-0 \
    # cloudflared
    && curl -fsSL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${TARGETARCH}" \
        -o /usr/local/bin/cloudflared \
    && chmod +x /usr/local/bin/cloudflared \
    # Tailscale (userspace networking, no extra privileges)
    && curl -fsSL https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg -o /usr/share/keyrings/tailscale.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/tailscale.gpg] https://pkgs.tailscale.com/stable/ubuntu noble main" \
        > /etc/apt/sources.list.d/tailscale.list \
    && apt-get update && apt-get install -y --no-install-recommends tailscale \
    && apt-get purge -y gnupg && apt-get autoremove -y && rm -rf /var/lib/apt/lists/*

COPY --from=caddy /usr/bin/caddy /usr/bin/caddy
# Lets Caddy bind 443 without running as root.
RUN setcap cap_net_bind_service=+ep /usr/bin/caddy
COPY --from=build /staging/attic /usr/local/bin/attic
COPY --from=build /staging/Resources /opt/attic/Resources
# Starts Attic as the owner of the files folder (see the script).
COPY Server/deploy/attic-start.sh /usr/local/bin/attic-start

# Ubuntu 24.04 images come with an "ubuntu" user on UID 1000; nothing needs it.
RUN (userdel --remove ubuntu 2>/dev/null || true) && mkdir -p /data

# One folder is all an install needs: the index lives in /data/.attic/system unless a
# separate folder is mounted at /system. The HTTPS port is found by the setup wizard
# (443, or 8443 when the NAS uses 443); ATTIC_HTTPS_PORT still sets it for port mapping.
ENV ATTIC_RESOURCES=/opt/attic/Resources \
    ATTIC_DATA_PATH=/data
VOLUME ["/data"]
# 8080: setup wizard and HTTP. 443 or 8443: HTTPS through the built-in Caddy.
EXPOSE 8080 443 8443
HEALTHCHECK --interval=30s --timeout=5s CMD curl -fs http://127.0.0.1:8080/api/v1/health || exit 1
ENTRYPOINT ["/usr/local/bin/attic-start"]
CMD ["serve", "--env", "production"]
