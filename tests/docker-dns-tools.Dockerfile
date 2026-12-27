FROM alpine:latest AS deps
USER 10001:10001
RUN test "$(id -ru)" = 10001 && test "$(id -u)" = 10001 && mkdir -p /tmp/root /tmp/cache && apk --root /tmp/root --keys-dir /etc/apk/keys --repositories-file /etc/apk/repositories --cache-dir /tmp/cache add --initdb --usermode --scripts=no dnsmasq bind-tools && apk --root /tmp/root info -v
FROM runtime
COPY --from=deps /tmp/root/ /
USER 10001:10001
ENTRYPOINT []
