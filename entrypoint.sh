#!/bin/sh
set -eu

resolve_self() {
  u_p="$1"
  case "$u_p" in
    */*) ;;
    *) u_p="$(command -v "$u_p" 2>/dev/null || printf '%s' "$u_p")" ;;
  esac
  u_hops=0
  while [ -L "$u_p" ] && [ "$u_hops" -lt 40 ]; do
    u_link="$(readlink "$u_p" 2>/dev/null)" || break
    case "$u_link" in
      /*) u_p="$u_link" ;;
      *) u_p="$(dirname -- "$u_p")/$u_link" ;;
    esac
    u_hops=$((u_hops + 1))
  done
  u_dir="$(CDPATH= cd -- "$(dirname -- "$u_p")" && pwd)"
  printf '%s/%s' "$u_dir" "$(basename -- "$u_p")"
}

SCRIPT_PATH="$(resolve_self "$0")"
SCRIPT_DIR="$(dirname -- "$SCRIPT_PATH")"
SCRIPT_NAME="$(basename -- "$SCRIPT_PATH")"

load_config() {
  u_cfg="${AWS_SIGNING_HELPER_CONFIG:-${SCRIPT_DIR}/aws-signing-helper.conf}"
  [ -f "$u_cfg" ] && [ -r "$u_cfg" ] || return 0

  u_cfg_update_url_set=0; u_cfg_update_url=""
  u_cfg_channels_url_set=0; u_cfg_channels_url=""
  u_cfg_channel_set=0; u_cfg_channel=""
  u_cfg_releases_url_set=0; u_cfg_releases_url=""
  u_cfg_auto_update_set=0; u_cfg_auto_update=""
  u_cfg_update_token_set=0; u_cfg_update_token=""
  u_cfg_update_arch_set=0; u_cfg_update_arch=""
  u_cfg_bin_set=0; u_cfg_bin=""
  u_cfg_cert_bundle_set=0; u_cfg_cert_bundle=""

  u_cr="$(printf '\r')"
  while IFS= read -r u_line || [ -n "$u_line" ]; do
    u_line="${u_line%"$u_cr"}"
    u_trimmed="$(printf '%s' "$u_line" | sed 's/^[[:space:]]*//')"
    case "$u_trimmed" in
      ""|\#*) continue ;;
      *=*)
        u_key="$(printf '%s' "${u_trimmed%%=*}" | tr -d ' \t')"
        u_val="$(printf '%s' "${u_trimmed#*=}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        case "$u_val" in
          \"*\") u_val="${u_val#\"}"; u_val="${u_val%\"}" ;;
          \'*\') u_val="${u_val#\'}"; u_val="${u_val%\'}" ;;
        esac
        case "$u_key" in
          AWS_SIGNING_HELPER_UPDATE_URL)
            u_cfg_update_url_set=1; u_cfg_update_url="$u_val"
            ;;
          AWS_SIGNING_HELPER_CHANNELS_URL)
            u_cfg_channels_url_set=1; u_cfg_channels_url="$u_val"
            ;;
          AWS_SIGNING_HELPER_CHANNEL)
            u_cfg_channel_set=1; u_cfg_channel="$u_val"
            ;;
          AWS_SIGNING_HELPER_RELEASES_URL)
            u_cfg_releases_url_set=1; u_cfg_releases_url="$u_val"
            ;;
          AWS_SIGNING_HELPER_AUTO_UPDATE)
            u_cfg_auto_update_set=1; u_cfg_auto_update="$u_val"
            ;;
          AWS_SIGNING_HELPER_UPDATE_TOKEN)
            u_cfg_update_token_set=1; u_cfg_update_token="$u_val"
            ;;
          AWS_SIGNING_HELPER_UPDATE_ARCH)
            u_cfg_update_arch_set=1; u_cfg_update_arch="$u_val"
            ;;
          AWS_SIGNING_HELPER_BIN)
            u_cfg_bin_set=1; u_cfg_bin="$u_val"
            ;;
          CLIENT_CERT_BUNDLE)
            u_cfg_cert_bundle_set=1; u_cfg_cert_bundle="$u_val"
            ;;
        esac
        ;;
    esac
  done < "$u_cfg"

  # Last line in config file wins; pre-existing environment variables always take precedence.
  if [ "$u_cfg_update_url_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_UPDATE_URL+set}" ]; then
    AWS_SIGNING_HELPER_UPDATE_URL="$u_cfg_update_url"
  fi
  if [ "$u_cfg_channels_url_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_CHANNELS_URL+set}" ]; then
    AWS_SIGNING_HELPER_CHANNELS_URL="$u_cfg_channels_url"
  fi
  if [ "$u_cfg_channel_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_CHANNEL+set}" ]; then
    AWS_SIGNING_HELPER_CHANNEL="$u_cfg_channel"
  fi
  if [ "$u_cfg_releases_url_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_RELEASES_URL+set}" ]; then
    AWS_SIGNING_HELPER_RELEASES_URL="$u_cfg_releases_url"
  fi
  if [ "$u_cfg_auto_update_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_AUTO_UPDATE+set}" ]; then
    AWS_SIGNING_HELPER_AUTO_UPDATE="$u_cfg_auto_update"
  fi
  if [ "$u_cfg_update_token_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_UPDATE_TOKEN+set}" ]; then
    AWS_SIGNING_HELPER_UPDATE_TOKEN="$u_cfg_update_token"
  fi
  if [ "$u_cfg_update_arch_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_UPDATE_ARCH+set}" ]; then
    AWS_SIGNING_HELPER_UPDATE_ARCH="$u_cfg_update_arch"
  fi
  if [ "$u_cfg_bin_set" -eq 1 ] && [ -z "${AWS_SIGNING_HELPER_BIN+set}" ]; then
    AWS_SIGNING_HELPER_BIN="$u_cfg_bin"
  fi
  if [ "$u_cfg_cert_bundle_set" -eq 1 ] && [ -z "${CLIENT_CERT_BUNDLE+set}" ]; then
    CLIENT_CERT_BUNDLE="$u_cfg_cert_bundle"
  fi
}

is_sha256() {
  case "$1" in
    *[!0-9a-f]*|"") return 1 ;;
  esac
  [ "${#1}" -eq 64 ]
}

detect_arch() {
  u_raw_arch="${AWS_SIGNING_HELPER_UPDATE_ARCH:-$(uname -m)}"
  case "$u_raw_arch" in
    x86_64|amd64) printf 'amd64' ;;
    aarch64|arm64) printf 'arm64' ;;
    *) return 1 ;;
  esac
}

is_container() {
  [ -f /etc/aws-signing-helper.container ] || [ -f /.dockerenv ] || [ -f /run/.containerenv ]
}

is_auto_update_enabled() {
  is_container && return 1
  if [ -z "${AWS_SIGNING_HELPER_UPDATE_URL:-}" ] && [ -z "${AWS_SIGNING_HELPER_CHANNELS_URL:-}" ]; then
    return 1
  fi
  case "$(printf '%s' "${AWS_SIGNING_HELPER_AUTO_UPDATE:-true}" | tr '[:upper:]' '[:lower:]')" in
    false|0|no|off) return 1 ;;
    *) return 0 ;;
  esac
}

validate_update_url() {
  case "$1" in
    https://*|http://*) ;;
    *) return 1 ;;
  esac
  case "$1" in
    *[[:space:]]*) return 1 ;;
  esac
  return 0
}

validate_token() {
  u_nl="$(printf '\n_')"
  u_nl="${u_nl%_}"
  u_cr="$(printf '\r')"
  case "$1" in
    *\"*|*\\*|*"$u_nl"*|*"$u_cr"*) return 1 ;;
  esac
  return 0
}

fetch_url() {
  u_url="$1"
  u_dest="$2"
  u_max_time="$3"
  u_use_token="${4:-0}"
  u_proto_redir="=https,http"
  case "$u_url" in
    https://*) u_proto_redir="=https" ;;
  esac
  if [ "$u_use_token" -eq 1 ] && [ -n "${AWS_SIGNING_HELPER_UPDATE_TOKEN:-}" ]; then
    case "$u_url" in
      https://*) ;;
      *)
        echo "Error: refusing to send AWS_SIGNING_HELPER_UPDATE_TOKEN over plaintext HTTP." >&2
        return 1
        ;;
    esac
    if ! validate_token "$AWS_SIGNING_HELPER_UPDATE_TOKEN"; then
      echo "Error: AWS_SIGNING_HELPER_UPDATE_TOKEN contains invalid characters." >&2
      return 1
    fi
    printf 'header = "Authorization: token %s"\n' "$AWS_SIGNING_HELPER_UPDATE_TOKEN" \
      | curl -fsSL --proto '=https' --proto-redir '=https' \
        --connect-timeout 5 --max-time "$u_max_time" \
        -K - -o "$u_dest" -- "$u_url"
  else
    curl -fsSL --proto '=https,http' --proto-redir "$u_proto_redir" \
      --connect-timeout 5 --max-time "$u_max_time" \
      -o "$u_dest" -- "$u_url"
  fi
}

cleanup_update_temps() {
  for u_f in "${u_stage:-}" "${u_new_bin:-}" "${u_new_sh:-}" "${u_bak_bin:-}"; do
    [ -n "$u_f" ] && rm -rf "$u_f"
  done
}

# Parse a plain-text `key=value` channels file (e.g. `1=v1.8.7-r1`).
resolve_channel_tag() {
  u_chan_file="$1"
  u_chan="$2"
  U_CHAN="$u_chan" awk -F= '
    {
      sub(/\r$/, "", $0)
      if ($0 ~ /^[[:space:]]*(#|$)/) next
      if ($1 == ENVIRON["U_CHAN"]) {
        print $2
        exit
      }
    }
  ' "$u_chan_file"
}

validate_release_tag() {
  case "$1" in
    ""|*[!0-9A-Za-z._+-]*) return 1 ;;
    .*|*..*) return 1 ;;
  esac
  return 0
}

# Returns 0 if already up to date, 10 if updated, 1 on failure.
# NOTE: Always checks command results explicitly because callers invoke via `|| u_rc=$?`
# (which disables `set -e` inside the function in POSIX sh).
perform_self_update() {
  u_stage=""
  u_new_bin=""
  u_new_sh=""
  u_bak_bin=""

  u_base_url="${AWS_SIGNING_HELPER_UPDATE_URL:-}"
  u_base_url="${u_base_url%/}"
  u_channels_url="${AWS_SIGNING_HELPER_CHANNELS_URL:-}"
  u_channel="${AWS_SIGNING_HELPER_CHANNEL:-1}"
  u_send_token=0
  if [ -n "$u_base_url" ]; then
    u_send_token=1
  fi

  if [ -z "$u_base_url" ] && [ -z "$u_channels_url" ]; then
    echo "Error: neither AWS_SIGNING_HELPER_UPDATE_URL nor AWS_SIGNING_HELPER_CHANNELS_URL is configured." >&2
    return 1
  fi
  if [ -n "$u_base_url" ] && ! validate_update_url "$u_base_url"; then
    echo "Error: AWS_SIGNING_HELPER_UPDATE_URL must be an http:// or https:// URL." >&2
    return 1
  fi
  if [ -z "$u_base_url" ] && ! validate_update_url "$u_channels_url"; then
    echo "Error: AWS_SIGNING_HELPER_CHANNELS_URL must be an http:// or https:// URL." >&2
    return 1
  fi
  if ! command -v curl >/dev/null 2>&1 || ! command -v sha256sum >/dev/null 2>&1; then
    echo "Error: curl and sha256sum are required for self-update." >&2
    return 1
  fi
  if [ ! -w "$SCRIPT_DIR" ]; then
    echo "Error: install directory '$SCRIPT_DIR' is not writable." >&2
    return 1
  fi
  if ! u_arch="$(detect_arch)"; then
    echo "Error: unsupported architecture '${AWS_SIGNING_HELPER_UPDATE_ARCH:-$(uname -m)}'." >&2
    return 1
  fi

  u_bin_asset="aws-signing-helper-linux-${u_arch}.bin"
  u_sh_asset="aws-signing-helper.sh"
  u_target_bin="${AWS_SIGNING_HELPER_BIN:-${SCRIPT_DIR}/aws-signing-helper.bin}"
  u_target_bin_dir="$(CDPATH= cd -- "$(dirname -- "$u_target_bin")" && pwd)" || return 1
  if [ ! -w "$u_target_bin_dir" ]; then
    echo "Error: binary directory '$u_target_bin_dir' is not writable." >&2
    return 1
  fi

  # Stage inside SCRIPT_DIR so smoke tests work on hosts with noexec /tmp.
  u_stage="$(mktemp -d "${SCRIPT_DIR}/.aws-signing-helper-update.XXXXXX")" || return 1
  if [ -z "$u_stage" ] || [ ! -d "$u_stage" ]; then
    return 1
  fi
  u_sums="${u_stage}/SHA256SUMS"
  u_new_bin="${u_target_bin_dir}/.$(basename -- "$u_target_bin").new.$$"
  u_new_sh="${SCRIPT_DIR}/.${SCRIPT_NAME}.new.$$"
  u_bak_bin="${u_target_bin_dir}/.$(basename -- "$u_target_bin").bak.$$"

  trap 'cleanup_update_temps; exit 130' INT
  trap 'cleanup_update_temps; exit 143' TERM
  trap 'cleanup_update_temps; exit 129' HUP

  # When AWS_SIGNING_HELPER_UPDATE_URL is not set directly, resolve the immutable release tag
  # for AWS_SIGNING_HELPER_CHANNEL from channels.txt (e.g. GitHub Pages).
  if [ -z "$u_base_url" ]; then
    u_channels_file="${u_stage}/channels.txt"
    if ! fetch_url "$u_channels_url" "$u_channels_file" 15 0; then
      cleanup_update_temps
      trap - INT TERM HUP
      return 1
    fi
    u_rel_tag="$(resolve_channel_tag "$u_channels_file" "$u_channel")" || u_rel_tag=""
    if ! validate_release_tag "$u_rel_tag"; then
      echo "Error: channel '${u_channel}' not found in '${u_channels_url}'." >&2
      cleanup_update_temps
      trap - INT TERM HUP
      return 1
    fi
    u_rel_base="${AWS_SIGNING_HELPER_RELEASES_URL:-https://github.com/dcroper/aws-signing-helper/releases/download}"
    u_rel_base="${u_rel_base%/}"
    if ! validate_update_url "$u_rel_base"; then
      echo "Error: invalid AWS_SIGNING_HELPER_RELEASES_URL." >&2
      cleanup_update_temps
      trap - INT TERM HUP
      return 1
    fi
    u_base_url="${u_rel_base}/${u_rel_tag}"
  fi

  if ! fetch_url "${u_base_url}/SHA256SUMS" "$u_sums" 15 "$u_send_token"; then
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  u_exp_bin_sha="$(U_ASSET="$u_bin_asset" awk '{ sub(/\r$/, "", $2); sub(/^\*/, "", $2); if ($2 == ENVIRON["U_ASSET"]) { print tolower($1); exit } }' "$u_sums")" || u_exp_bin_sha=""
  u_exp_sh_sha="$(U_ASSET="$u_sh_asset" awk '{ sub(/\r$/, "", $2); sub(/^\*/, "", $2); if ($2 == ENVIRON["U_ASSET"]) { print tolower($1); exit } }' "$u_sums")" || u_exp_sh_sha=""
  if ! is_sha256 "$u_exp_bin_sha" || ! is_sha256 "$u_exp_sh_sha"; then
    echo "Error: invalid SHA256SUMS from '${u_base_url}'." >&2
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  u_cur_bin_sha=""
  u_cur_sh_sha=""
  if [ -f "$u_target_bin" ] && [ -x "$u_target_bin" ]; then
    u_cur_bin_sha="$(sha256sum "$u_target_bin" | awk '{ print tolower($1) }')" || u_cur_bin_sha=""
  fi
  if [ -f "$SCRIPT_PATH" ] && [ -r "$SCRIPT_PATH" ]; then
    u_cur_sh_sha="$(sha256sum "$SCRIPT_PATH" | awk '{ print tolower($1) }')" || u_cur_sh_sha=""
  fi

  if [ "$u_cur_bin_sha" = "$u_exp_bin_sha" ] && [ "$u_cur_sh_sha" = "$u_exp_sh_sha" ]; then
    cleanup_update_temps
    trap - INT TERM HUP
    return 0
  fi

  if ! fetch_url "${u_base_url}/${u_bin_asset}" "${u_stage}/aws-signing-helper.bin" 60 "$u_send_token" \
    || ! fetch_url "${u_base_url}/${u_sh_asset}" "${u_stage}/aws-signing-helper" 30 "$u_send_token"; then
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  u_got_bin_sha="$(sha256sum "${u_stage}/aws-signing-helper.bin" | awk '{ print tolower($1) }')" || u_got_bin_sha=""
  u_got_sh_sha="$(sha256sum "${u_stage}/aws-signing-helper" | awk '{ print tolower($1) }')" || u_got_sh_sha=""
  if [ "$u_got_bin_sha" != "$u_exp_bin_sha" ] || [ "$u_got_sh_sha" != "$u_exp_sh_sha" ]; then
    echo "Error: SHA-256 verification failed while updating aws-signing-helper." >&2
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  if ! chmod 755 "${u_stage}/aws-signing-helper.bin" "${u_stage}/aws-signing-helper"; then
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  if ! AWS_SIGNING_HELPER_BIN="${u_stage}/aws-signing-helper.bin" \
       AWS_SIGNING_HELPER_AUTO_UPDATE=false \
       "${u_stage}/aws-signing-helper" version >/dev/null 2>&1; then
    echo "Error: smoke test failed for updated aws-signing-helper." >&2
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  if ! cp "${u_stage}/aws-signing-helper.bin" "$u_new_bin" \
    || ! cp "${u_stage}/aws-signing-helper" "$u_new_sh" \
    || ! chmod 755 "$u_new_bin" "$u_new_sh"; then
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  # Keep a backup of the previous binary so we can roll back if the second mv fails.
  if [ -f "$u_target_bin" ]; then
    if ! cp -p "$u_target_bin" "$u_bak_bin" 2>/dev/null; then
      rm -f "$u_bak_bin"
      u_bak_bin=""
    fi
  else
    u_bak_bin=""
  fi

  if ! mv -f "$u_new_bin" "$u_target_bin"; then
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi
  if ! mv -f "$u_new_sh" "$SCRIPT_PATH"; then
    if [ -n "$u_bak_bin" ] && [ -f "$u_bak_bin" ]; then
      mv -f "$u_bak_bin" "$u_target_bin" 2>/dev/null || true
    fi
    cleanup_update_temps
    trap - INT TERM HUP
    return 1
  fi

  cleanup_update_temps
  trap - INT TERM HUP
  echo "Updated aws-signing-helper (bin=$(printf '%s' "$u_exp_bin_sha" | cut -c1-12), sh=$(printf '%s' "$u_exp_sh_sha" | cut -c1-12))." >&2
  return 10
}

load_config

# Default native host updates to GitHub Pages channels.txt (channel 1 -> immutable release)
# unless AWS_SIGNING_HELPER_UPDATE_URL or AWS_SIGNING_HELPER_CHANNELS_URL is explicitly set.
if [ -z "${AWS_SIGNING_HELPER_UPDATE_URL+set}" ] && [ -z "${AWS_SIGNING_HELPER_CHANNELS_URL+set}" ]; then
  AWS_SIGNING_HELPER_CHANNELS_URL="https://dcroper.github.io/aws-signing-helper/channels.txt"
fi

if [ "${1:-}" = "self-update" ]; then
  if is_container; then
    echo "Error: self-update is disabled inside containers; update the container image instead." >&2
    exit 1
  fi
  u_rc=0
  perform_self_update || u_rc=$?
  if [ "$u_rc" -eq 0 ]; then
    echo "aws-signing-helper is already up to date." >&2
    exit 0
  elif [ "$u_rc" -eq 10 ]; then
    exit 0
  fi
  exit "$u_rc"
fi

if [ -n "${AWS_SIGNING_HELPER_BIN:-}" ]; then
  HELPER_BIN="$AWS_SIGNING_HELPER_BIN"
elif [ -x "${SCRIPT_DIR}/aws-signing-helper.bin" ]; then
  HELPER_BIN="${SCRIPT_DIR}/aws-signing-helper.bin"
elif [ -x "/usr/local/bin/aws-signing-helper.bin" ]; then
  HELPER_BIN="/usr/local/bin/aws-signing-helper.bin"
else
  HELPER_BIN="aws-signing-helper.bin"
fi

# Pass through informational commands directly without triggering auto-update.
case "${1:-}" in
  ""|version|help|-h|--help)
    exec "$HELPER_BIN" "$@"
    ;;
esac

if [ -z "${_AWS_SIGNING_HELPER_UPDATED:-}" ] && is_auto_update_enabled; then
  u_rc=0
  perform_self_update || u_rc=$?
  if [ "$u_rc" -eq 10 ]; then
    export _AWS_SIGNING_HELPER_UPDATED=1
    exec "$SCRIPT_PATH" "$@"
  elif [ "$u_rc" -ne 0 ]; then
    echo "Warning: aws-signing-helper auto-update failed; continuing with installed binary." >&2
  fi
fi

for arg in "$@"; do
  case "$arg" in
    --certificate|--certificate=*)
      exec "$HELPER_BIN" "$@"
      ;;
  esac
done

BUNDLE="${CLIENT_CERT_BUNDLE:-/certs/client.crt}"

if [ ! -r "$BUNDLE" ]; then
  echo "Error: certificate bundle not readable at '$BUNDLE' (set CLIENT_CERT_BUNDLE or mount /certs/client.crt)." >&2
  exit 1
fi

# Some CAs (e.g. step-ca) write [leaf + intermediate CA] to a single PEM file,
# while aws_signing_helper only reads the first PEM block from --certificate.
# Split into a private 0700 directory under /tmp (compatible with read_only rootfs).
umask 077
CERT_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aws-signing-helper.XXXXXX")"
LEAF_CERT="${CERT_TMP_DIR}/leaf.crt"
INTERMEDIATES_CERT="${CERT_TMP_DIR}/intermediates.crt"

# Register cleanup immediately so awk failures/signals never leak CERT_TMP_DIR.
# In POSIX sh, `exec` in the `serve` branch replaces the shell without firing EXIT traps.
trap 'rm -rf "$CERT_TMP_DIR"' EXIT
trap 'rm -rf "$CERT_TMP_DIR"; exit 130' INT
trap 'rm -rf "$CERT_TMP_DIR"; exit 143' TERM
trap 'rm -rf "$CERT_TMP_DIR"; exit 129' HUP

# Only extract CERTIFICATE blocks (never copy private keys or other PEM blocks if present).
awk -v leaf="$LEAF_CERT" -v inter="$INTERMEDIATES_CERT" '
  /-----BEGIN CERTIFICATE-----/ { n++; in_cert = 1 }
  in_cert && n == 1 { print > leaf }
  in_cert && n >= 2 { print > inter }
  /-----END CERTIFICATE-----/ { in_cert = 0 }
' "$BUNDLE"

if [ ! -s "$LEAF_CERT" ]; then
  echo "Error: no PEM certificate block found in '$BUNDLE'." >&2
  exit 1
fi

# Keep exec for long-running `serve` (PID 1 signal delivery in containers).
# For one-shot commands (e.g. credential-process), clean up CERT_TMP_DIR on exit.
if [ "${1:-}" = "serve" ]; then
  if [ -s "$INTERMEDIATES_CERT" ]; then
    exec "$HELPER_BIN" "$@" \
      --certificate="$LEAF_CERT" \
      --intermediates="$INTERMEDIATES_CERT"
  else
    exec "$HELPER_BIN" "$@" \
      --certificate="$LEAF_CERT"
  fi
fi

u_cmd_rc=0
if [ -s "$INTERMEDIATES_CERT" ]; then
  "$HELPER_BIN" "$@" \
    --certificate="$LEAF_CERT" \
    --intermediates="$INTERMEDIATES_CERT" || u_cmd_rc=$?
else
  "$HELPER_BIN" "$@" \
    --certificate="$LEAF_CERT" || u_cmd_rc=$?
fi
exit "$u_cmd_rc"
