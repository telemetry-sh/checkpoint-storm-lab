#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_port=${TEST_PORT:-18161}
tmp_dir=$(mktemp -d)
server_pid=''

cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp_dir"
}
trap cleanup EXIT INT TERM

(
  cd "$tmp_dir"
  PORT="$test_port" PUBLIC_DIR="$repo_dir/public" \
    pwsh -NoLogo -NoProfile -File "$repo_dir/src/server.ps1"
) >"$tmp_dir/server.log" 2>&1 &
server_pid=$!

attempt=0
until curl --fail --silent "http://127.0.0.1:$test_port/health" >/dev/null 2>&1; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 80 ]; then
    sed -n '1,200p' "$tmp_dir/server.log"
    exit 1
  fi
  sleep 0.2
done

curl --fail --silent "http://127.0.0.1:$test_port/" >"$tmp_dir/index.html"
grep -q 'The disk is fast enough' "$tmp_dir/index.html"

curl --fail --silent "http://127.0.0.1:$test_port/styles.css" >"$tmp_dir/styles.css"
grep -q '@media (max-width: 720px)' "$tmp_dir/styles.css"

curl --fail --silent "http://127.0.0.1:$test_port/app.js" >"$tmp_dir/app.js"
node --check "$tmp_dir/app.js"

curl --fail --silent \
  "http://127.0.0.1:$test_port/api/simulate?shards=12&write_mb_s_per_shard=30&disk_throughput_mb_s=900" \
  >"$tmp_dir/result.json"
jq -e '
  .parameters.shards == 12 and
  .parameters.write_mb_s_per_shard == 30 and
  (.strategies | length) == 4 and
  (.strategies[] | .timeline | length) == 181 and
  ([.strategies[].timeline[].p99_ms] | all(. >= 0))
' "$tmp_dir/result.json" >/dev/null

headers=$(curl --silent --head "http://127.0.0.1:$test_port/")
printf '%s' "$headers" | grep -qi 'content-security-policy:'
printf '%s' "$headers" | grep -qi 'x-content-type-options: nosniff'
printf '%s' "$headers" | grep -qi 'x-frame-options: DENY'

post_status=$(curl --silent --output /dev/null --write-out '%{http_code}' \
  --request POST --data '' "http://127.0.0.1:$test_port/api/simulate")
[ "$post_status" = '405' ]

missing_status=$(curl --silent --output /dev/null --write-out '%{http_code}' \
  "http://127.0.0.1:$test_port/missing")
[ "$missing_status" = '404' ]

traversal_status=$(curl --path-as-is --silent --output /dev/null --write-out '%{http_code}' \
  "http://127.0.0.1:$test_port/../README.md")
[ "$traversal_status" = '404' ]

printf '%s\n' 'http and relocated-working-directory checks passed'
