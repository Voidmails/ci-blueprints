#!/usr/bin/env bash
# End-to-end test of servers/docker-compose.yml + servers/traefik/: runs Traefik, the socket proxy
# and the sample apps for production and staging side by side (as on the server) and checks
# routing, redirects, headers, config.json and that the socket proxy is read-only.
#   examples/edge-test/run-tests.sh   (needs docker; binds ports 80 and 443)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
prod=(docker compose -p edgetest-production --env-file production.env)
stag=(docker compose -p edgetest-staging --env-file staging.env)

cleanup() {
  (cd "$work" && "${stag[@]}" down >/dev/null 2>&1; "${prod[@]}" down -v >/dev/null 2>&1) || true
  docker network rm voidmails-edge >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; (cd "$work" && "${prod[@]}" logs --tail 30 traefik) >&2 || true; exit 1; }
pass() { echo "PASS: $*"; }
# HTTPS straight to the local Traefik, whatever proxy the machine has configured
get() { curl -sk --noproxy '*' --max-time 10 --resolve "$1:443:127.0.0.1" --resolve "$1:80:127.0.0.1" "${@:2}"; }

docker build -q -t ghcr.io/voidmails/backend:edgetest "$repo/examples/node-backend" >/dev/null
docker build -q -t ghcr.io/voidmails/landing:edgetest "$repo/examples/static-web" >/dev/null
docker tag ghcr.io/voidmails/landing:edgetest ghcr.io/voidmails/frontend:edgetest

cp -R "$repo/servers/docker-compose.yml" "$repo/servers/traefik" "$work/"
sed 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=edge/; s/^BACKEND_TAG=.*/BACKEND_TAG=edgetest/' \
  "$repo/servers/production.env.example" >"$work/production.env"
sed -E 's/^(BACKEND|LANDING|FRONTEND)_TAG=.*/\1_TAG=edgetest/' "$repo/servers/staging.env.example" >"$work/staging.env"
mkdir -p "$work/config/staging"
echo '{"environment":"staging"}' >"$work/config/staging/frontend.json"
docker network create voidmails-edge >/dev/null

cd "$work"
"${prod[@]}" up -d --wait traefik socket-proxy backend >/dev/null 2>&1 || fail "production edge did not become healthy"
"${stag[@]}" up -d --wait backend landing frontend >/dev/null 2>&1 || fail "staging services did not become healthy"

# Traefik adds each new container's route within a few seconds, not all at once: wait per route.
routed() {
  local host="$1" url="$2" want="$3" out=""
  for _ in $(seq 30); do
    out="$(get "$host" -w ' [HTTP %{http_code}]' "$url" || true)"
    [[ "$out" == *"$want"* ]] && return 0
    sleep 1
  done
  echo "last response from $url: ${out:0:300}" >&2
  return 1
}

routed api.staging.example.com https://api.staging.example.com/health '"ok"' || fail "staging api not routed"
routed api.example.com https://api.example.com/health '"ok"' || fail "production api not routed"
pass "api.<site> routes to the backend of each environment"

routed staging.example.com https://staging.example.com/ '<title>' || fail "staging landing not routed"
routed app.staging.example.com https://app.staging.example.com/config.json '{"environment":"staging"}' ||
  fail "frontend config.json not served"
pass "landing and frontend (config.json) are routed"

grep -qi '^x-robots-tag: noindex' <<<"$(get api.staging.example.com -D - -o /dev/null https://api.staging.example.com/health)" ||
  fail "staging is missing X-Robots-Tag"
if grep -qi '^x-robots-tag' <<<"$(get api.example.com -D - -o /dev/null https://api.example.com/health)"; then
  fail "production must not send X-Robots-Tag"
fi
pass "staging sends noindex, production does not"

[[ "$(get api.example.com -o /dev/null -w '%{http_code} %{redirect_url}' http://api.example.com/health)" == "301 https://api.example.com/health" ]] ||
  fail "http is not redirected to https"
[[ "$(get www.example.com -o /dev/null -w '%{http_code} %{redirect_url}' https://www.example.com/x)" == "301 https://example.com/x" ]] ||
  fail "www is not redirected to the apex domain"
[[ "$(get foo.example.com -o /dev/null -w '%{http_code}' https://foo.example.com/)" == 404 ]] || fail "unknown host not 404"
pass "http->https and www->apex redirects, unknown hosts get 404"

traefik_c="$("${prod[@]}" ps -q traefik)"
docker exec "$traefik_c" wget -qO /dev/null http://socket-proxy:2375/containers/json || fail "proxy blocks container list"
if docker exec "$traefik_c" wget -qO /dev/null --post-data '{}' http://socket-proxy:2375/containers/create 2>/dev/null; then
  fail "socket proxy allows creating containers"
fi
if docker exec "$("${stag[@]}" ps -q backend)" wget -qO /dev/null -T 3 http://socket-proxy:2375/_ping 2>/dev/null; then
  fail "app containers can reach the socket proxy"
fi
pass "socket proxy is read-only and only reachable by Traefik"

echo "all edge tests passed"
