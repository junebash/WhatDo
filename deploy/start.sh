#!/bin/bash
# oauth2-proxy is the only public listener; the app server only listens on loopback.
trap 'kill 0' INT TERM
HOST=127.0.0.1 PORT=3001 bun server/main.ts &
oauth2-proxy --config=deploy/oauth2-proxy.cfg --alpha-config=deploy/oauth2-proxy.yaml &
# Either process dying stops the machine instead of leaving half a service.
wait -n
exit 1
