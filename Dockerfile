# ========================================================
# Stage: Builder
# ========================================================
FROM golang:1.26-alpine AS builder
WORKDIR /app
ARG TARGETARCH

RUN apk --no-cache --update add \
  build-base \
  gcc \
  curl \
  unzip

COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download

COPY . .

ENV CGO_ENABLED=1
ENV CGO_CFLAGS="-D_LARGEFILE64_SOURCE"
# Low-memory build guards: small VPS (1-2 GB RAM) otherwise OOM-kills the
# Go compiler on a cold build. Serial package compilation + tighter GC.
ENV GOFLAGS="-p=1"
ENV GOGC=40
ENV GOMEMLIMIT=1600MiB
RUN --mount=type=cache,target=/root/.cache/go-build --mount=type=cache,target=/go/pkg/mod go build -ldflags "-w -s" -o build/x-ui main.go
RUN ./DockerInit.sh "$TARGETARCH"

# ========================================================
# Stage: Final Image of X-MILI
# ========================================================
FROM alpine
ENV TZ=Asia/Tehran
WORKDIR /app

RUN apk add --no-cache --update \
  ca-certificates \
  tzdata \
  fail2ban \
  bash \
  curl \
  iproute2 \
  openvpn \
  openssl

COPY --from=builder /app/build/ /app/
# Official Hysteria2 binary, managed by the panel HY2 page (xray's
# built-in hysteria inbound does not interoperate with Clash/mihomo).
ARG TARGETARCH
RUN case "$TARGETARCH" in \
      amd64) asset="hysteria-linux-amd64" ;; \
      arm64) asset="hysteria-linux-arm64" ;; \
      arm) asset="hysteria-linux-armv7" ;; \
      *) asset="" ;; \
    esac; \
    if [ -n "$asset" ]; then \
      curl -fsSL "https://github.com/apernet/hysteria/releases/latest/download/$asset" -o /app/hysteria \
      && chmod +x /app/hysteria; \
    fi
COPY --from=builder /app/DockerEntrypoint.sh /app/
COPY --from=builder /app/x-ui.sh /usr/bin/x-ui
COPY --from=builder /app/x-ui.sh /usr/bin/ml


# Configure fail2ban
RUN rm -f /etc/fail2ban/jail.d/alpine-ssh.conf \
  && cp /etc/fail2ban/jail.conf /etc/fail2ban/jail.local \
  && sed -i "s/^\[ssh\]$/&\nenabled = false/" /etc/fail2ban/jail.local \
  && sed -i "s/^\[sshd\]$/&\nenabled = false/" /etc/fail2ban/jail.local \
  && sed -i "s/#allowipv6 = auto/allowipv6 = auto/g" /etc/fail2ban/fail2ban.conf

RUN chmod +x \
  /app/DockerEntrypoint.sh \
  /app/x-ui \
  /app/hysteria 2>/dev/null; chmod +x \
  /usr/bin/x-ui \
  /usr/bin/ml

ENV XUI_ENABLE_FAIL2BAN="false"
EXPOSE 2053
VOLUME [ "/etc/x-ui" ]
CMD [ "./x-ui" ]
ENTRYPOINT [ "/app/DockerEntrypoint.sh" ]
