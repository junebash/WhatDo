#!/bin/bash
# Amp box entry (see "Deploying to an Amp box" in the README): maps the box's environment onto deploy/start.sh.
export PATH="$PWD/bin:$PATH"
export DB="$AMP_DEPLOYMENT_DATA_DIRECTORY/whatdo.db"
# The box hands other deployments ports counting up from 3001, so the app's loopback port sits well above them.
export APP_PORT=$((PORT + 10000))
export OAUTH2_PROXY_REDIRECT_URL="${AMP_DEPLOYMENT_URL%/}/oauth2/callback"
# A file named whatdo-server in the data directory, holding bun or swift, picks the server over WHATDO_SERVER, so
# switching (or switching back) is a service restart: no deploy in between for writes to reach the old server unseen.
switch="$AMP_DEPLOYMENT_DATA_DIRECTORY/whatdo-server"
[ -f "$switch" ] && WHATDO_SERVER=$(tr -d '[:space:]' <"$switch") && export WHATDO_SERVER
exec bash deploy/start.sh
