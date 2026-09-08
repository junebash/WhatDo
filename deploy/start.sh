#!/bin/bash
set -euo pipefail
: "${DATABASE_URL:?Missing DATABASE_URL}"
: "${OAUTH2_PROXY_CLIENT_ID:?Missing OAUTH2_PROXY_CLIENT_ID}"
: "${OAUTH2_PROXY_CLIENT_SECRET:?Missing OAUTH2_PROXY_CLIENT_SECRET}"
: "${OAUTH2_PROXY_COOKIE_SECRET:?Missing OAUTH2_PROXY_COOKIE_SECRET}"

children=()
stop() {
  trap - EXIT TERM INT
  kill -TERM "${children[@]}" 2>/dev/null || true
  wait || true
}
trap stop EXIT
trap 'exit 0' TERM INT
SERVER_HOST=127.0.0.1 SERVER_PORT=3001 server &
children+=("$!")

# Migrations finish before Swift listens. Do not expose the gateway before then.
echo "Waiting for Swift API readiness"
deadline=$((SECONDS + 30))
until curl --fail --silent --max-time 1 --output /dev/null http://127.0.0.1:3001/health; do
  if ! kill -0 "${children[0]}" 2>/dev/null || ((SECONDS >= deadline)); then
    echo "Swift API failed to become ready within 30 seconds" >&2
    exit 1
  fi
  sleep 0.2
done
echo "Swift API ready; starting gateway"
oauth2-proxy --config=/app/deploy/oauth2-proxy.cfg \
  --alpha-config="${OAUTH2_PROXY_ALPHA_CONFIG:-/app/deploy/upstreams.yaml}" &
children+=("$!")
# Either service dying must stop the machine instead of leaving a broken gateway.
wait -n "${children[@]}"
exit 1
