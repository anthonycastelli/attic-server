# syntax=docker/dockerfile:1
#
# Build from the folder that holds both AtticAPI/ and Server/:
#   docker build -f Server/Dockerfile -t attic .
#
# Both compilers run on the build machine's own CPU and cross-compile for the target
# (amd64 or arm64), so a multi-arch build never compiles under emulation.

# ---- Server: a fully static binary from Swift's static Linux SDK (musl) ----
# The SDK must match the toolchain exactly; bump both together.
FROM --platform=$BUILDPLATFORM swift:6.2.4-noble AS build
ARG TARGETARCH
RUN swift sdk install \
    https://download.swift.org/swift-6.2.4-release/static-sdk/swift-6.2.4-RELEASE/swift-6.2.4-RELEASE_static-linux-0.1.0.artifactbundle.tar.gz \
    --checksum 24bdf84495dd31a6de2eb679647c1982b747bfbfe1a2060c779d84dcecd902a4
WORKDIR /src
COPY AtticAPI ./AtticAPI
COPY Server ./Server
# .build lives in a cache mount, one per architecture, so the dependencies (Vapor, NIO,
# swift-crypto: about 950 of the ~1000 modules) compile once and later builds only
# recompile Attic's own code. CI saves and restores the mount between runs (server.yml).
# The id must match the cache-map there.
RUN --mount=type=cache,id=attic-swift-build-${TARGETARCH},target=/src/Server/.build,sharing=locked \
    case "$TARGETARCH" in \
        amd64) sdk=x86_64-swift-linux-musl ;; \
        arm64) sdk=aarch64-swift-linux-musl ;; \
        *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && cd Server \
    && swift build -c release --swift-sdk "$sdk" --product attic -Xlinker -s \
    && mkdir -p /staging \
    && cp "$(swift build -c release --swift-sdk "$sdk" --show-bin-path)/attic" /staging/attic \
    && cp -R Resources /staging/Resources

# ---- The web app: React, built with Vite into Resources/Web ----
# The output is the same on every architecture, so it builds once, on the build machine.
FROM --platform=$BUILDPLATFORM node:24-alpine AS web
WORKDIR /src/Server/web
COPY Server/web/package.json Server/web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY Server/web ./
# Vite reads the icons and logos from Resources/Public (it doesn't copy them: Vapor serves them).
COPY Server/Resources/Public /src/Server/Resources/Public
RUN npm run build

# ---- Caddy with the Cloudflare DNS module (for a Let's Encrypt certificate at home) ----
FROM --platform=$BUILDPLATFORM caddy:2-builder AS caddy
ARG TARGETOS TARGETARCH
RUN GOOS=$TARGETOS GOARCH=$TARGETARCH CGO_ENABLED=0 \
    xcaddy build --with github.com/caddy-dns/cloudflare --output /out/caddy

# ---- Runtime ----
FROM alpine:3
ARG TARGETARCH
# setpriv (util-linux, not the BusyBox one) drops root in attic-start; setcap lets Caddy bind 443 unprivileged.
# ffmpeg decodes audio for the players' waveforms.
RUN apk add --no-cache ca-certificates tzdata curl tailscale setpriv libcap-setcap ffmpeg \
    && curl -fsSL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${TARGETARCH}" \
        -o /usr/local/bin/cloudflared \
    && chmod +x /usr/local/bin/cloudflared
# Share-link pictures for iMessage and other apps (about 77 MB, plus ffmpeg's 87 MB above):
# vips draws photos (with HEIC and AVIF), PDF first pages and the branded card in Inter;
# ffmpeg pulls a video's frame or a song's cover art. The server runs them without a
# shell, with time limits.
RUN apk add --no-cache vips-tools vips-heif vips-poppler font-inter \
    && fc-cache -f
# Search inside files: pdftotext for PDFs, unzip for Word, Excel, PowerPoint and
# OpenDocument files, and Tesseract (English) for writing in photos. About 40 MB.
RUN apk add --no-cache poppler-utils unzip tesseract-ocr tesseract-ocr-data-eng

COPY --from=caddy /out/caddy /usr/bin/caddy
RUN setcap cap_net_bind_service=+ep /usr/bin/caddy
COPY --from=build /staging/attic /usr/local/bin/attic
COPY --from=build /staging/Resources /opt/attic/Resources
COPY --from=web /src/Server/Resources/Web /opt/attic/Resources/Web
# Starts Attic as the owner of the files folder (see the script).
COPY Server/deploy/attic-start.sh /usr/local/bin/attic-start
# Installing updates from Server › Update: Attic starts a helper container from this image
# that runs upgrade.sh with the Docker CLI, when Docker's socket is shared with it. Keep
# both in every release, or the release after it can't be installed from the page.
RUN apk add --no-cache docker-cli
COPY Server/deploy/upgrade.sh /opt/attic/upgrade.sh
RUN mkdir -p /data

# One folder is all an install needs: the index lives in /data/.attic/system unless a
# separate folder is mounted at /system. The HTTPS port is found by the setup wizard
# (443, or 8443 when the NAS uses 443); ATTIC_HTTPS_PORT still sets it for port mapping.
ENV ATTIC_RESOURCES=/opt/attic/Resources \
    ATTIC_DATA_PATH=/data
VOLUME ["/data"]
# The release version, which the server shows in its pages and API. The publish workflow
# passes it in; a hand-made build is "dev". It's last, so a new version rebuilds nothing.
ARG ATTIC_VERSION=dev
ENV ATTIC_VERSION=$ATTIC_VERSION
LABEL org.opencontainers.image.version=$ATTIC_VERSION
# 8080: setup wizard and HTTP. 443 or 8443: HTTPS through the built-in Caddy.
EXPOSE 8080 443 8443
HEALTHCHECK --interval=30s --timeout=5s CMD curl -fs http://127.0.0.1:8080/api/v1/health || exit 1
ENTRYPOINT ["/usr/local/bin/attic-start"]
CMD ["serve", "--env", "production"]
