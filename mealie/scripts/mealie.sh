#!/usr/bin/env bash
# mealie.sh — thin authenticated wrapper around the Mealie REST API.
#
# Usage:
#   mealie.sh check
#   mealie.sh get      <path>
#   mealie.sh post     <path> [json-body | @file.json] [--yes for */delete]
#   mealie.sh put      <path> <json-body | @file.json>
#   mealie.sh patch    <path> [json-body | @file.json]
#   mealie.sh delete   <path> --yes
#   mealie.sh upload   <path> <field=value|field=@file|field=@@literal>...
#   mealie.sh download <path> <outfile>
#
# upload fields: field=value is literal, field=@file uploads a file, and
# field=@@literal sends literal @literal (one leading @ is stripped).
#
# Paths are relative to the API root ($MEALIE_URL/api): /recipes and /api/recipes
# are equivalent. Full URLs are accepted only under $MEALIE_URL.
#
# Configuration comes from the environment, falling back to an env file
# ($MEALIE_ENV, then .mealie.env, then .env in the working directory); values
# already in the environment always win, including aliases. Set the base URL
# via MEALIE_URL (alias MEALIE_BASE_URL) and the API token via MEALIE_TOKEN
# (aliases MEALIE_API_TOKEN, MEALIE_API_KEY). Create the token in Mealie under
# Profile, then API Tokens. Env files use simple name/value lines (an optional
# export prefix and one layer of matching quotes are tolerated) and only the
# documented MEALIE_* keys are read. An env file holds the token in clear
# text: keep it mode 600 and git-ignored. Set MEALIE_TIMEOUT to change the
# per-request curl timeout in seconds (default 120).
#
# Output: pretty-printed JSON body on stdout (raw if jq is absent or the body is
# not JSON). Any non-2xx HTTP status: error body on stderr, exit 1. 204: empty
# stdout, exit 0. `upload` posts multipart/form-data; `download` saves a binary
# response to <outfile>.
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

# Parse a simple env file of name/value lines. Only documented MEALIE_* keys are
# read; a group already set in the environment (even via an alias) is untouched.
# Handles an optional "export " prefix and one layer of matching quotes.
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
    case $key in
      MEALIE_URL|MEALIE_BASE_URL)
        [ -n "$_env_url_set" ] && continue ;;
      MEALIE_TOKEN|MEALIE_API_TOKEN|MEALIE_API_KEY)
        [ -n "$_env_token_set" ] && continue ;;
      MEALIE_TIMEOUT) ;;
      *) continue ;;
    esac
    [ -n "$(envval "$key")" ] || export "$key=$val"
  done < "$f"
}

file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null || true
}

# --- config: environment wins over env files -----------------------------
_env_url_set=""
for _v in MEALIE_URL MEALIE_BASE_URL; do
  [ -n "$(envval "$_v")" ] && { _env_url_set=1; break; }
done
_env_token_set=""
for _v in MEALIE_TOKEN MEALIE_API_TOKEN MEALIE_API_KEY; do
  [ -n "$(envval "$_v")" ] && { _env_token_set=1; break; }
done

for _f in "${MEALIE_ENV:-}" .mealie.env .env; do
  if [ -n "$_f" ] && [ -f "$_f" ]; then
    _mode=$(file_mode "$_f")
    if [ -n "$_mode" ] && [ "${_mode: -2}" != "00" ]; then
      err "warning: $_f is readable by group/others; chmod 600 it"
    fi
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
case $_cred in
  *[[:cntrl:]]*) err "API token contains control characters"; exit 2 ;;
esac
_url=${_url%/}
case $_url in
  https://*) ;;
  http://*) err "warning: using plaintext http for $_url; prefer https" ;;
  *) err "base URL must start with http:// or https://"; exit 2 ;;
esac

_timeout=${MEALIE_TIMEOUT:-120}
if ! [[ $_timeout =~ ^[0-9]+([.][0-9]+)?$ ]] \
    || ! awk -v t="$_timeout" 'BEGIN { exit !(t > 0) }'; then
  err "MEALIE_TIMEOUT must be a number of seconds greater than 0"
  exit 2
fi

# Keep the bearer token out of curl's argv (and hence ps/proc cmdline). The
# temporary curl config is mode 600 and removed by the EXIT trap (including
# exits triggered by INT/TERM/HUP).
_curl_cfg=""
_download_tmp=""
cleanup() {
  if [ -n "$_curl_cfg" ]; then rm -f "$_curl_cfg"; fi
  if [ -n "$_download_tmp" ]; then rm -f "$_download_tmp"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
_esc=${_cred//\\/\\\\}
_esc=${_esc//\"/\\\"}
_curl_cfg=$(mktemp "${TMPDIR:-/tmp}/mealie.curl.XXXXXX") || { err "cannot create curl config"; exit 1; }
chmod 600 "$_curl_cfg"
printf 'header = "Authorization: Bearer %s"\n' "$_esc" > "$_curl_cfg"

# Resolve an API path or same-origin URL into _resolved_url.
_resolved_url=""
resolve_url() {
  local path=$1
  case $path in
    http://*|https://*)
      case $path in
        "$_url"|"$_url"/*) _resolved_url=$path ;;
        *) err "refusing URL outside configured base: $path"; exit 2 ;;
      esac
      ;;
    /api|/api/*) _resolved_url="$_url$path" ;;
    /*)          _resolved_url="$_url/api$path" ;;
    *)           _resolved_url="$_url/api/$path" ;;
  esac
}

# Perform a JSON request and print the formatted response.
json_curl() {
  local method=$1 url=$2
  shift 2
  local sep=$'\n'"__MEALIE_HTTP__"
  local resp status out
  if ! resp=$(curl -sS --max-time "$_timeout" -X "$method" --config "$_curl_cfg" \
      -H 'Accept: application/json' "$@" -w "${sep}%{http_code}" "$url"); then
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

  if [ "$status" -lt 200 ] || [ "$status" -ge 300 ]; then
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

# request METHOD PATH [BODY]
request() {
  local method=$1 path=$2 body=${3:-}
  resolve_url "$path"
  local url=$_resolved_url
  local extra=()
  if [ -n "$body" ]; then
    case $body in
      @*)
        local file=${body#@}
        [ -f "$file" ] || { err "body file not found: $file"; exit 2; }
        extra+=(-H 'Content-Type: application/json' --data-binary "@$file")
        ;;
      *)
        extra+=(-H 'Content-Type: application/json' --data-binary "$body")
        ;;
    esac
  fi
  json_curl "$method" "$url" ${extra[@]+"${extra[@]}"}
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
      if ! name=$(printf '%s' "$body" | jq -er '
          select(type == "object")
          | if (.name | type) == "string" and (.name | length) > 0 then .name
            elif (.slug | type) == "string" and (.slug | length) > 0 then .slug
            else empty end' 2>/dev/null); then
        err "check failed: response is not a household JSON object"
        exit 1
      fi
      printf 'token OK — household: %s\n' "$name"
    else
      compact=$(printf '%s' "$body" | tr -d '[:space:]')
      case $compact in
        '{'*'}') ;;
        *) err "check failed: response is not a household JSON object"; exit 1 ;;
      esac
      if ! printf '%s' "$compact" | grep -Eq '"(name|slug)":"[^"]+"'; then
        err "check failed: response is not a household JSON object"
        exit 1
      fi
      printf 'token OK — %s\n' "$body"
    fi
    ;;
  get)
    [ $# -ge 1 ] || usage
    request GET "$1"
    ;;
  post)
    [ $# -ge 1 ] || usage
    path=$1
    shift
    gate_path=${path%%[?#]*}
    if [[ $gate_path == */delete || $gate_path == */delete/ ]]; then
      yes=""
      remaining=()
      for arg in "$@"; do
        if [ -z "$yes" ] && [ "$arg" = "--yes" ]; then
          yes=1
        else
          remaining+=("$arg")
        fi
      done
      [ -n "$yes" ] || { err "destructive POST requires --yes (Mealie has no undo)"; exit 2; }
      set -- ${remaining[@]+"${remaining[@]}"}
    fi
    request POST "$path" "${1:-}"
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
  upload)
    [ $# -ge 2 ] || usage
    path=$1
    shift
    resolve_url "$path"
    url=$_resolved_url
    args=()
    for field in "$@"; do
      case $field in
        *=*)
          name=${field%%=*}
          value=${field#*=}
          [ -n "$name" ] || { err "upload field name is empty: $field"; exit 2; }
          case $name in
            *';'*|*[[:cntrl:]]*) err "upload field name contains invalid characters: $name"; exit 2 ;;
          esac
          case $value in
            @@*)
              args+=(--form-string "$name=@${value#@@}")
              ;;
            @*)
              file=${value#@}
              [ -n "$file" ] || { err "upload file path is empty for field: $name"; exit 2; }
              case $file in
                *','*|*';'*|*[[:cntrl:]]*) err "upload file path contains invalid characters: $file"; exit 2 ;;
              esac
              [ -f "$file" ] || { err "upload file not found: $file"; exit 2; }
              args+=(-F "$name=@$file")
              ;;
            *)
              args+=(--form-string "$field")
              ;;
          esac
          ;;
        *)
          err "upload expects field=value, field=@file, or field=@@literal: $field"
          exit 2
          ;;
      esac
    done
    json_curl POST "$url" "${args[@]}"
    ;;
  download)
    [ $# -ge 2 ] || usage
    resolve_url "$1"
    url=$_resolved_url
    outfile=$2
    [ ! -d "$outfile" ] || { err "download target is a directory: $outfile"; exit 2; }
    _download_tmp=$(mktemp "${outfile}.mealie.XXXXXX") || { err "cannot create temp file next to $outfile"; exit 1; }
    tmp=$_download_tmp
    if ! status=$(curl -sS --max-time "$_timeout" --config "$_curl_cfg" \
        -H 'Accept: */*' -o "$tmp" -w '%{http_code}' "$url"); then
      err "request failed: GET $url"
      exit 1
    fi
    if ! [[ $status =~ ^[1-9][0-9][0-9]$ ]]; then
      err "no HTTP status received"
      exit 1
    fi
    if [ "$status" -lt 200 ] || [ "$status" -ge 300 ]; then
      err "HTTP $status — GET $url"
      if [ -s "$tmp" ]; then
        cat "$tmp" >&2
        printf '\n' >&2
      fi
      exit 1
    fi
    mv "$tmp" "$outfile" || { err "cannot write $outfile"; exit 1; }
    _download_tmp=""
    ;;
  *)
    err "unknown command: $cmd"
    usage
    ;;
esac
