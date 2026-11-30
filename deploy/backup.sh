#!/bin/bash
# Backs up everything the cutover could break and proves the copy restores. Usage, on the box, from the release:
#   DB=<data dir>/whatdo.db WHATDO_ACCOUNT_USER=<login> APP_PORT=<the running app's port> bash deploy/backup.sh <out dir>
#
# - whatdo.db (the Bun server's: encrypted journal, the sync key that decrypts it, OAuth grants) and, if there is one,
#   whatdo-swift.db, each copied consistently while the server runs (VACUUM INTO).
# - journal.ndjson and book.json: the journal exported from the running server (server/export-journal.ts).
# - The proof: a second Bun server started on the copy exports the same journal, byte for byte.
# The OAuth app and cookie secrets live in the deployment's Amp secrets, which a deploy doesn't touch.
set -euo pipefail
out=${1:?usage: deploy/backup.sh <out dir>}
: "${DB:?the Bun server's database}" "${WHATDO_ACCOUNT_USER:?the account login}" "${APP_PORT:?the running app's port}"
mkdir -p "$out/live" "$out/restored"
copy() {
  bun -e 'const { Database } = require("bun:sqlite"); new Database(process.argv[1], { readonly: true }).run("VACUUM INTO ?", [process.argv[2]])' "$1" "$2"
  bun -e 'const { Database } = require("bun:sqlite"); const r = new Database(process.argv[1], { readonly: true }).query("PRAGMA integrity_check").get(); if (r.integrity_check !== "ok") { console.error(r); process.exit(1) }' "$2"
}
copy "$DB" "$out/whatdo.db"
swift_db=${DB_SWIFT:-$(dirname "$DB")/whatdo-swift.db}
[ -f "$swift_db" ] && copy "$swift_db" "$out/whatdo-swift.db"

DB="$DB" APP_PORT="$APP_PORT" bun server/export-journal.ts "$out/live"

# Restore: a Bun server on a scratch copy of the backup (the backup itself stays untouched), on a spare loopback port,
# decrypting with the key in the copy.
cp "$out/whatdo.db" "$out/restored/whatdo.db"
spare=$((APP_PORT + 7))
DB="$out/restored/whatdo.db" HOST=127.0.0.1 PORT=$spare bun server/main.ts >"$out/restored/server.log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
until (exec 3<>/dev/tcp/127.0.0.1/$spare) 2>/dev/null; do
  kill -0 $server 2>/dev/null || { cat "$out/restored/server.log" >&2; exit 1; }
  sleep 0.2
done
DB="$out/restored/whatdo.db" APP_PORT=$spare bun server/export-journal.ts "$out/restored"
cmp "$out/live/journal.ndjson" "$out/restored/journal.ndjson"
cmp "$out/live/book.json" "$out/restored/book.json"
(cd "$out" && sha256sum whatdo*.db live/* >SHA256SUMS)
echo "backup in $out restores: $(wc -l <"$out/live/journal.ndjson") events, the same from the copy as from the live server"
