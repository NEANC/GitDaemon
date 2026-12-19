FROM alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6 AS deps
USER 10001:10001
RUN test "$(id -ru)" = 10001 && test "$(id -u)" = 10001 && mkdir -p /tmp/root /tmp/cache && apk --root /tmp/root --keys-dir /etc/apk/keys --repositories-file /etc/apk/repositories --cache-dir /tmp/cache add --initdb --usermode --scripts=no dnsmasq=2.92_p2-r0 bind-tools=9.20.30-r0 && apk --root /tmp/root info -v
FROM runtime
COPY --from=deps /tmp/root/ /
USER 10001:10001
ENTRYPOINT []
