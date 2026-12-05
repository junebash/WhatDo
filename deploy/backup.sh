#!/bin/bash
# Backs up the server's database and proves the copy restores. Usage, on the box, from the release, while it runs:
#   DB_SWIFT=<data dir>/whatdo-swift.db bash deploy/backup.sh <out dir>
#
# - whatdo-swift.db: events, the account's secret and the OAuth grants, copied consistently while the server runs
#   (VACUUM INTO) and checked with SQLite's integrity check.
# - journal.ndjson and book.json: the copy's events, in the form `whatdo-server import` loads, and the book they make.
# - The proof: a second server starts on a scratch copy of the backup and answers, and its database then exports the
#   same journal and book, byte for byte.
# The OAuth app and cookie secrets live in the deployment's Amp secrets, which a deploy doesn't touch.
set -euo pipefail
out=${1:?usage: deploy/backup.sh <out dir>}
: "${DB_SWIFT:?names the server database}"
export PATH="$PWD/bin:$PATH" LD_LIBRARY_PATH="$PWD/bin/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
mkdir -p "$out/backup" "$out/restored"
whatdo-server copy "$out/whatdo-swift.db"
DB_SWIFT="$out/whatdo-swift.db" whatdo-server export "$out/backup"

# Restore: a server on a scratch copy (the backup itself stays untouched), on a spare loopback port, with no account
# so it needs no proxy in front.
cp "$out/whatdo-swift.db" "$out/restored/whatdo-swift.db"
spare=${BACKUP_PORT:-$((RANDOM % 10000 + 40000))}
DB_SWIFT="$out/restored/whatdo-swift.db" WHATDO_ACCOUNT_USER= HOST=127.0.0.1 PORT=$spare DIST="$out/restored" \
  whatdo-server >"$out/restored/server.log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
until hello=$(curl -fsS "http://127.0.0.1:$spare/api/v1/hello" 2>/dev/null); do
  kill -0 $server 2>/dev/null || { cat "$out/restored/server.log" >&2; exit 1; }
  sleep 0.2
done
[ "$hello" = '{"protocol":1}' ] || { echo "the restored server answered $hello" >&2; exit 1; }
kill $server && wait $server 2>/dev/null || true
summary=$(DB_SWIFT="$out/restored/whatdo-swift.db" whatdo-server export "$out/restored")
cmp "$out/backup/journal.ndjson" "$out/restored/journal.ndjson"
cmp "$out/backup/book.json" "$out/restored/book.json"
(cd "$out" && sha256sum whatdo-swift.db backup/* >SHA256SUMS)
echo "backup in $out restores: $summary, the same from a server started on the copy"
