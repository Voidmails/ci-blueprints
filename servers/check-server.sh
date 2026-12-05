#!/usr/bin/env bash
# Read-only check of a server against servers/SETUP.md. Changes nothing and prints no secrets
# (only public keys, fingerprints, key names and versions).
#   scp servers/check-server.sh root@HOST:/tmp/   then, as root:   bash /tmp/check-server.sh

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash $0"
  exit 1
fi

APP=/opt/voidmails
DEPLOY=deploy
pass=0 warn=0 fail=0

ok() { printf '  \033[32mPASS\033[0m %s\n' "$*"; pass=$((pass + 1)); }
wa() { printf '  \033[33mWARN\033[0m %s\n' "$*"; warn=$((warn + 1)); }
no() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fail=$((fail + 1)); }
info() { printf '       %s\n' "$*"; }
section() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
has() { command -v "$1" >/dev/null 2>&1; }
as_deploy() { runuser -u "$DEPLOY" -- "$@"; }
ver_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]; }
envget() { sed -n "s/^$2=//p" "$APP/$1.env" 2>/dev/null | tail -n1; }

section "1. System"
# shellcheck disable=SC1091
. /etc/os-release
if [[ "$ID" == ubuntu && "${VERSION_ID%%.*}" -ge 24 ]]; then ok "OS: $PRETTY_NAME"; else wa "OS: $PRETTY_NAME (SETUP.md assumes Ubuntu 24.04+)"; fi
used=$(df --output=pcent / | tail -1 | tr -dc '0-9')
if ((used < 80)); then ok "disk / ${used}% used"; else wa "disk / ${used}% used"; fi
info "memory: $(free -h | awk '/^Mem:/ {print $2 " total, " $7 " available"}')"
if [[ -f /var/run/reboot-required ]]; then wa "a reboot is pending (kernel/security update)"; fi
ip4=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") print $(i + 1)}')
info "public IPv4: ${ip4:-unknown}"

section "2. Users (SETUP §2)"
if id "$DEPLOY" >/dev/null 2>&1; then
  ok "user '$DEPLOY' exists"
  case "$(passwd -S "$DEPLOY" | awk '{print $2}')" in
    L | NP) ok "'$DEPLOY' has no usable password (key-only)" ;;
    *) wa "'$DEPLOY' has a password; it only needs SSH keys (passwd -l $DEPLOY)" ;;
  esac
  if id -nG "$DEPLOY" | tr ' ' '\n' | grep -qx docker; then ok "'$DEPLOY' is in the docker group"; else no "'$DEPLOY' is not in the docker group (usermod -aG docker $DEPLOY)"; fi
  if id -nG "$DEPLOY" | tr ' ' '\n' | grep -qxE 'sudo|admin|wheel'; then no "'$DEPLOY' has sudo; it must not"; else ok "'$DEPLOY' has no sudo"; fi
else
  no "user '$DEPLOY' does not exist (SETUP §2)"
fi
admins=$(getent group sudo | cut -d: -f4 | tr ',' ' ')
if [[ -n "${admins// /}" ]]; then
  ok "personal admin user(s) with sudo: $admins"
  for a in $admins; do
    home=$(getent passwd "$a" | cut -d: -f6)
    if [[ -s "$home/.ssh/authorized_keys" ]]; then ok "'$a' has an SSH key"; else no "'$a' has no ~/.ssh/authorized_keys"; fi
  done
else
  wa "no personal admin user with sudo (SETUP §2)"
fi

section "3. SSH (SETUP §3, §8)"
sshd_cfg=$(sshd -T 2>/dev/null)
sv() { awk -v k="$1" '$1 == k {$1 = ""; sub(/^ /, ""); print; exit}' <<<"$sshd_cfg"; }
if [[ -z "$sshd_cfg" ]]; then no "could not read the SSH server config (sshd -T)"; fi
if [[ "$(sv permitrootlogin)" == no ]]; then ok "root login disabled"; else wa "root login allowed ($(sv permitrootlogin))"; fi
if [[ "$(sv passwordauthentication)" == no ]]; then ok "password login disabled"; else wa "password login enabled (PasswordAuthentication)"; fi
if [[ "$(sv pubkeyauthentication)" == yes ]]; then ok "public-key login enabled"; else no "public-key login disabled"; fi
ak="/home/$DEPLOY/.ssh/authorized_keys"
if [[ -s "$ak" ]]; then
  if [[ "$(stat -c '%U %a' "$ak")" == "$DEPLOY 600" ]]; then ok "$ak owned by $DEPLOY, mode 600"; else wa "$ak should be owned by $DEPLOY with mode 600 (is $(stat -c '%U %a' "$ak"))"; fi
  total=$(grep -cvE '^\s*(#|$)' "$ak")
  forced=$(grep -cE "^restrict,command=\"$APP/deploy.sh\" " "$ak")
  if ((total == forced)); then ok "all $total deploy key(s) are restricted to deploy.sh"; else no "$((total - forced)) of $total key(s) for $DEPLOY are NOT restricted (need: restrict,command=\"$APP/deploy.sh\" ...)"; fi
else
  no "no deploy key in $ak (SETUP §8)"
fi
if [[ -f /etc/ssh/ssh_host_ed25519_key.pub ]]; then
  info "host key: $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2, $4}')"
  info "DEPLOY_KNOWN_HOSTS must be: <DEPLOY_HOST> $(awk '{print $1, $2}' /etc/ssh/ssh_host_ed25519_key.pub)"
fi

section "4. Docker and Traefik (SETUP §4, §9)"
if has docker; then
  ok "docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '?')"
  if systemctl is-active --quiet docker 2>/dev/null; then ok "docker service running"; else no "docker service not running"; fi
  cv=$(docker compose version --short 2>/dev/null | tr -d v)
  if [[ -z "$cv" ]]; then no "docker compose plugin missing"
  elif ver_ge "$cv" 2.30.0; then ok "docker compose $cv"
  else no "docker compose $cv is too old: env_file 'format: raw' needs 2.30+"; fi
  if id "$DEPLOY" >/dev/null 2>&1; then
    if as_deploy docker info >/dev/null 2>&1; then ok "'$DEPLOY' can use docker"; else no "'$DEPLOY' cannot use docker"; fi
  fi
  if docker network inspect voidmails-edge >/dev/null 2>&1; then ok "network voidmails-edge exists"; else no "network voidmails-edge missing (docker network create voidmails-edge)"; fi
  for c in traefik socket-proxy; do
    st=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "voidmails-production-$c-1" 2>/dev/null)
    if [[ "$st" == "running healthy" ]]; then ok "$c running and healthy"; else no "$c is '${st:-not running}' (SETUP §9)"; fi
  done
  if docker ps --format '{{.Names}}' | grep -q caddy; then wa "an old Caddy container is still running (SETUP: Moving from Caddy to Traefik)"; fi
  running=$(docker ps --format '{{.Names}} ({{.Status}})' 2>/dev/null)
  if [[ -n "$running" ]]; then info "containers:"; while read -r c; do info "  $c"; done <<<"$running"; fi
else
  no "docker not installed (SETUP §4)"
fi

section "5. Firewall (SETUP §5)"
if has ufw && ufw status | grep -q '^Status: active'; then
  ok "ufw active"
  rules=$(ufw status | awk 'NR > 4 && $2 == "ALLOW" {print $1}')
  for p in 22/tcp 80/tcp 443/tcp 443/udp; do
    if grep -qx "$p" <<<"$rules"; then ok "ufw allows $p"; else no "ufw does not allow $p"; fi
  done
  for p in 25 465 587 993; do
    if grep -qE "(^|,)$p(,|/tcp$)" <<<"$rules"; then ok "ufw allows $p/tcp (mail)"; else wa "ufw does not allow $p/tcp (only needed for the mailserver)"; fi
  done
else
  no "ufw not active (SETUP §5)"
fi
info "publicly listening (should be 22, 80, 443 and the mail ports only):"
ss -tulnH 2>/dev/null | awk '$5 !~ /^(127\.|\[::1\]|::1)/ {print $1, $5}' | sort -u | while read -r l; do info "  $l"; done
info "Docker-published ports bypass ufw: publish nothing except Traefik and the mailserver."

section "6. Automatic updates (SETUP §6)"
if dpkg -s unattended-upgrades >/dev/null 2>&1; then ok "unattended-upgrades installed"; else no "unattended-upgrades not installed"; fi
if grep -qs 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades; then ok "automatic upgrades enabled"; else no "automatic upgrades not enabled"; fi

section "7. App directory $APP (SETUP §7)"
if [[ -d "$APP" ]]; then
  if [[ "$(stat -c %U "$APP")" == "$DEPLOY" ]]; then ok "$APP owned by $DEPLOY"; else no "$APP owned by $(stat -c %U "$APP"), should be $DEPLOY"; fi
  for f in docker-compose.yml traefik/dynamic.yml deploy.sh production.env staging.env; do
    if [[ ! -f "$APP/$f" ]]; then no "$f missing"; continue; fi
    if grep -q $'\r' "$APP/$f"; then no "$f has Windows line endings (CRLF): copy it again from git"; else ok "$f present"; fi
  done
  if [[ -f "$APP/Caddyfile" ]]; then info "old Caddyfile can be deleted"; fi
  if [[ -f "$APP/deploy.sh" ]]; then
    if as_deploy test -x "$APP/deploy.sh"; then ok "deploy.sh executable by $DEPLOY"; else no "deploy.sh not executable (chmod 750)"; fi
  fi
  for e in production staging; do
    [[ -f "$APP/$e.env" ]] || continue
    if [[ "$(envget "$e" ENV_NAME)" == "$e" ]]; then ok "$e.env: ENV_NAME=$e"; else no "$e.env: ENV_NAME should be $e"; fi
    for k in BASE_DOMAIN SITE_DOMAIN; do
      v=$(envget "$e" "$k")
      if [[ -z "$v" || "$v" == example.com || "$v" == *.example.com ]]; then no "$e.env: $k not set (is '$v')"; else ok "$e.env: $k=$v"; fi
    done
    if (cd "$APP" && docker compose -p "voidmails-$e" --env-file "$e.env" config --quiet 2>/tmp/check-compose.err); then
      ok "compose config valid for $e"
    else
      no "compose config invalid for $e: $(head -c 300 /tmp/check-compose.err)"
    fi
  done
  if [[ -f "$APP/deploy-history.log" ]]; then info "last deploys:"; tail -n 3 "$APP/deploy-history.log" | while read -r l; do info "  $l"; done; else info "no deploys yet"; fi
else
  no "$APP does not exist (SETUP §7)"
fi

section "8. Registry login (SETUP §8)"
if grep -qs '"ghcr.io"' "/home/$DEPLOY/.docker/config.json"; then ok "'$DEPLOY' is logged in to ghcr.io"; else wa "'$DEPLOY' is not logged in to ghcr.io (needed unless the packages are public)"; fi

section "9. SOPS (SETUP §8b)"
if has sops; then
  sops_v=$(sops --version 2>/dev/null | awk 'NR == 1 {print $2}')
  if ver_ge "$sops_v" 3.9.0; then ok "sops $sops_v"; else no "sops $sops_v is too old (3.9+)"; fi
else no "sops not installed"; fi
if python3 -c 'import yaml' 2>/dev/null; then ok "python3-yaml installed"; else no "python3-yaml missing (apt install python3-yaml)"; fi
key="/home/$DEPLOY/.config/sops/age/keys.txt"
if [[ -f "$key" ]]; then
  if [[ "$(stat -c '%U %a' "$key")" == "$DEPLOY 600" ]]; then ok "server age key exists (owner $DEPLOY, mode 600)"; else wa "$key should be owned by $DEPLOY, mode 600"; fi
  info "server PUBLIC key (must be in every repo's .sops.yaml): $(sed -n 's/^# public key: //p' "$key")"
else
  no "no server age key at $key"
fi

section "10. DNS and mail"
base=$(envget production BASE_DOMAIN)
if [[ -n "$base" && "$base" != example.com && -n "$ip4" ]]; then
  hosts=("www.$base" "mail.$base")
  for e in production staging; do
    site=$(envget "$e" SITE_DOMAIN)
    [[ -n "$site" ]] && hosts+=("$site" "app.$site" "api.$site")
  done
  for h in "${hosts[@]}"; do
    got=$(getent ahostsv4 "$h" 2>/dev/null | awk 'NR == 1 {print $1}')
    if [[ "$got" == "$ip4" ]]; then ok "$h -> this server"; elif [[ -z "$got" ]]; then wa "$h has no A record"; else wa "$h -> $got (not this server)"; fi
  done
  ptr=$(getent hosts "$ip4" 2>/dev/null | awk '{print $2}')
  if [[ "$ptr" == "mail.$base" ]]; then ok "reverse DNS (PTR) is mail.$base"; else wa "reverse DNS is '${ptr:-none}', should be mail.$base for the mailserver"; fi
else
  info "skipped DNS checks: BASE_DOMAIN not set in production.env"
fi
if timeout 6 bash -c 'exec 3<>/dev/tcp/gmail-smtp-in.l.google.com/25' 2>/dev/null; then ok "outbound port 25 open"; else wa "outbound port 25 blocked (Hetzner default; request an unblock before running the mailserver)"; fi

printf '\n\033[1mResult: %d passed, %d warnings, %d failed\033[0m\n' "$pass" "$warn" "$fail"
