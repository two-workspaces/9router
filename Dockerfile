# Upstream's official 9Router image, pinned to a release. `latest` moves every week.
FROM decolua/9router:0.5.123

# The start script keeps the server running (see its header); the preload turns off the
# in-app update prompt, which can't work in a container.
COPY railway-preload.cjs /opt/railway/preload.cjs
COPY --chmod=0755 railway-entrypoint.sh /usr/local/bin/railway-entrypoint.sh

# One Railway volume at /app/data holds everything: the SQLite database (providers,
# combos, API keys, settings, usage), its backups and the generated secrets.
ENV DATA_DIR=/app/data

ENTRYPOINT ["/usr/local/bin/railway-entrypoint.sh"]
