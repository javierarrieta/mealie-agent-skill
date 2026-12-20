#!/usr/bin/env bash
# mealie.sh — thin authenticated wrapper around the Mealie REST API.
#
# Usage:
#   mealie.sh check
#   mealie.sh get    <path>
#   mealie.sh post   <path> [json-body | @file.json]
#   mealie.sh put    <path> <json-body | @file.json]
#   mealie.sh patch  <path> [json-body | @file.json]
#   mealie.sh delete <path> --yes
#
# Configuration comes from the environment, falling back to an env file
# ($MEALIE_ENV, then .mealie.env, then .env in the working directory); the
# environment always wins. Set the base URL via MEALIE_URL (alias
# MEALIE_BASE_URL) and the API token via MEALIE_TOKEN (aliases
# MEALIE_API_TOKEN, MEALIE_API_KEY). Create the token in Mealie under
# Profile, then API Tokens. Env files use simple name/value lines (an
# optional export prefix and one layer of matching quotes are tolerated)
# and never override a value already set in the environment. An env file
# holds the token in clear text: keep it mode 600 and git-ignored.
#
# Output: pretty-printed JSON body on stdout (raw if jq is absent or the
# body is not JSON). HTTP >= 400: error body on stderr, exit 1. 204: empty
# stdout, exit 0.
set -euo pipefail

prog=$(basename "$0")

err() { printf '%s: %s\n' "$prog" "$*" >&2; }

usage() {
  awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "$0"
  exit 2
}

# Read one value from the environment; empty when unset. printenv exits 1 for
# unset variables, hence the `|| true` under `set -e`.
envval() { printenv "$1" 2>/dev/null || true; }

# Parse a simple env file of name/value lines. Sets only keys the environment
# has not already set, so environment values win. Handles an optional
# "export " prefix and one layer of matching quotes; skips other lines.
load_env_file() {
  local f=$1 line key val
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    line=${line#export }
    case $line in ''|'#'*) continue ;; esac
    case $line in *=*) ;; *) continue ;; esac
    key=${line%%=*}
    val=${line#*=}
    case $val in
      '"'*'"') val=${val#\"}; val=${val%\"} ;;
      "'"*"'") val=${val#\'}; val=${val%\'} ;;
    esac
    [ -n "$key" ] || continue
    [ -n "$(envval "$key")" ] || export "$key=$val"
  done < "$f"
}

# --- config: environment wins over env files -----------------------------
for _f in "${MEALIE_ENV:-}" .mealie.env .env; do
  if [ -n "$_f" ] && [ -f "$_f" ]; then
    load_env_file "$_f"
    break
  fi
done

# First non-empty value wins; the variable names live only in these for-lists.
_url=""
for _v in MEALIE_URL MEALIE_BASE_URL; do
  _url=$(envval "$_v")
  [ -n "$_url" ] && break
done
_cred=""
for _v in MEALIE_TOKEN MEALIE_API_TOKEN MEALIE_API_KEY; do
  _cred=$(envval "$_v")
  [ -n "$_cred" ] && break
done

[ -n "$_url" ] || { err "no base URL configured (MEALIE_URL or MEALIE_BASE_URL, or an env file)"; exit 2; }
[ -n "$_cred" ] || { err "no API token configured (MEALIE_TOKEN or an alias, or an env file)"; exit 2; }
_url=${_url%/}

# --- request ---------------------------------------------------------------
# request METHOD PATH [BODY]
request() {
  local method=$1 path=$2 body=${3:-}
  local url
  case $path in
    http*) url=$path ;;
    /*)    url="$_url$path" ;;
    *)     url="$_url/api/$path" ;;
  esac

  local args=(-sS --max-time 120 -X "$method"
              -H "Authorization: Bearer $_cred"
              -H 'Accept: application/json')

  if [ -n "$body" ]; then
    case $body in
      @*) body=$(cat "${body#@}") ;;
    esac
    args+=(-H 'Content-Type: application/json' --data "$body")
  fi

  # curl -w appends this marker plus the HTTP status after the body.
  local sep=$'\n'"__MEALIE_HTTP__"
  local resp status out
  if ! resp=$(curl "${args[@]}" -w "${sep}%{http_code}" "$url"); then
    # curl's own error already went to stderr.
    err "request failed: $method $url"
    exit 1
  fi
  status=${resp##*__MEALIE_HTTP__}
  out=${resp%"$sep"*}

  if ! [[ $status =~ ^[1-9][0-9][0-9]$ ]]; then
    err "no HTTP status received (response: ${out:0.200})"
    exit 1
  fi

  if [ "$status" -ge 400 ]; then
    err "HTTP $status — $method $url"
    [ -n "$out" ] && printf '%s\n' "$out" >&2
    exit 1
  fi

  if [ -n "$out" ]; then
    if command -v jq >/dev/null 2>&1; then
      printf '%s' "$out" | jq . 2>/dev/null || printf '%s\n' "$out"
    else
      printf '%s\n' "$out"
    fi
  fi
}

# --- subcommands ----------------------------------------------------------
[ $# -ge 1 ] || usage
cmd=$1
shift

case $cmd in
  check)
    if ! body=$(request GET /api/households/self); then
      exit 1
    fi
    if command -v jq >/dev/null 2>&1; then
      printf 'token OK — household: %s\n' \
        "$(printf '%s' "$body" | jq -r '.name // .slug // "?"')"
    else
      printf 'token OK — %s\n' "$body"
    fi
    ;;
  get)
    [ $# -ge 1 ] || usage
    request GET "$1"
    ;;
  post)
    [ $# -ge 1 ] || usage
    request POST "$1" "${2:-}"
    ;;
  put)
    [ $# -ge 1 ] || usage
    [ $# -ge 2 ] || { err "put needs a JSON body"; exit 2; }
    request PUT "$1" "$2"
    ;;
  patch)
    [ $# -ge 1 ] || usage
    request PATCH "$1" "${2:-}"
    ;;
  delete)
    [ $# -ge 1 ] || usage
    [ "${2:-}" = "--yes" ] || { err "delete refuses to run without --yes (Mealie has no undo)"; exit 2; }
    request DELETE "$1"
    ;;
  *)
    err "unknown command: $cmd"
    usage
    ;;
esac
