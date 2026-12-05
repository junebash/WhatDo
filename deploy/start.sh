#!/bin/bash
# oauth2-proxy is the only public listener; the app server only listens on loopback.
trap 'kill 0' INT TERM
# oauth2-proxy.yaml admits only this GitHub login; an empty allowlist would let every GitHub user in.
: "${WHATDO_ACCOUNT_USER:?must name the one GitHub login to admit}"
# deploy/oauth2-proxy.yaml reads both ports.
export PORT=${PORT:-8080} APP_PORT=${APP_PORT:-3001}
# The release carries its SQLite library (deploy/box-build.sh).
export LD_LIBRARY_PATH="$PWD/bin/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
HOST=127.0.0.1 PORT=$APP_PORT whatdo-server &
app=$!
# Hosts such as Fly hold requests until the port listens, so starting the proxy only once the app is up turns a
# cold start's 502s (the machine stops when idle) into a short wait.
until (exec 3<>/dev/tcp/127.0.0.1/$APP_PORT) 2>/dev/null; do
  kill -0 $app 2>/dev/null || exit 1
  sleep 0.1
done
oauth2-proxy --config=deploy/oauth2-proxy.cfg --alpha-config=deploy/oauth2-proxy.yaml &
# Either process dying stops the machine instead of leaving half a service.
wait -n
exit 1
