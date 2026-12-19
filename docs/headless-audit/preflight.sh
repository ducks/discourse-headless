#!/usr/bin/env bash
set -euo pipefail
origin=http://localhost:3000
for item in 'latest.json GET Discourse-Logged-In' 'api/data-explorer/queries GET Api-Version' 'api/data-explorer/queries/1 PATCH Api-Version' 'message-bus/audit/poll POST Dont-Chunk'; do
  read -r route method header <<<"$item"
  printf 'OPTIONS /%s for %s with %s from %s\n' "$route" "$method" "$header" "$origin"
  curl -fsS -D - -o /dev/null "http://localhost:3100/$route" -X OPTIONS \
    -H "Origin: $origin" \
    -H "Access-Control-Request-Method: $method" \
    -H "Access-Control-Request-Headers: $header" |
    tr -d '\r' | grep -Ei '^(HTTP|access-control-)'
done
