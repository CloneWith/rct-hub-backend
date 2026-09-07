# syntax=docker/dockerfile:1.7
# ---------- build stage ----------
FROM golang:1.26-alpine AS build
WORKDIR /src

# Toolchain cache lives in its own layer
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    go mod download

COPY . .

# Static, stripped binary. CGO=0 so we can ship a pure-Go image with no glibc.
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags="-s -w -buildid=" \
        -o /out/server ./cmd/server && \
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags="-s -w -buildid=" \
        -o /out/initdb ./cmd/initdb

# ---------- runtime stage ----------
# distroless/static: minimal attack surface, runs as nonroot, has ca-certs.
FROM gcr.io/distroless/static-debian12:nonroot AS runtime

# Distroless lacks /etc/passwd entries beyond nonroot; copy timezone data is
# unnecessary since we rely on UTC + env TZ if needed (zap uses fixed format).
COPY --from=build /out/server /usr/local/bin/server
COPY --from=build /out/initdb /usr/local/bin/initdb

# Project-level healthcheck & mongodb assets are useful for ops/debug only.
# Copy them read-only so an exec'd shell can still see them.
COPY --from=build /src/deploy/mongodb/healthcheck.js /opt/rcthub/healthcheck.js
COPY --from=build /src/deploy/scripts/wait-for-it.sh /opt/rcthub/wait-for-it.sh

ENV APP_ENV=production \
    PORT=8080 \
    GIN_MODE=release \
    LOG_DIR=/var/log/rcthub \
    LOG_SUPPRESS=network \
    PATH=/usr/local/bin:/usr/bin:/bin

EXPOSE 8080

# Optional filesystem layout — run as nonroot (uid 65532) and write logs to a
# bind-mounted volume. Distroless has no shell, so we create the dir at build.
USER nonroot:nonroot

# Healthcheck runs against the in-process /health. distroless lacks curl; use
# a tiny Go binary. For now we rely on the orchestrator's HTTP probe.
HEALTHCHECK NONE

ENTRYPOINT ["/usr/local/bin/server"]
