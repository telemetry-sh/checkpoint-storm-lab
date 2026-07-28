FROM mcr.microsoft.com/powershell:7.5-alpine-3.20

USER root
RUN apk add --no-cache curl && \
    addgroup -S lab && \
    adduser -S -G lab -h /app lab

WORKDIR /app
COPY --chown=lab:lab src /app/src
COPY --chown=lab:lab public /app/public

USER lab
ENV PORT=8080 \
    PUBLIC_DIR=/app/public
EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=3s --start-period=10s --retries=3 \
  CMD curl --fail --silent http://127.0.0.1:8080/health >/dev/null || exit 1

ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/app/src/server.ps1"]
