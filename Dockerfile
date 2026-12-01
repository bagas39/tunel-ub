FROM gogost/gost:latest AS gost

FROM caddy:2-alpine

COPY --from=gost /bin/gost /usr/local/bin/gost

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh && chmod +x /usr/local/bin/entrypoint.sh

ENV PORT=10000 \
    RELAY_PATH=/sync \
    WS_PATH=/ws \
    LOG_LEVEL=warn \
    XDG_DATA_HOME=/tmp/caddy/data \
    XDG_CONFIG_HOME=/tmp/caddy/config

EXPOSE 10000

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
