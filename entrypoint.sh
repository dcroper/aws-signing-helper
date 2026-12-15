#!/bin/sh
set -eu

# Pass through informational commands or explicit --certificate calls directly.
case "${1:-}" in
  ""|version|help|-h|--help)
    exec /usr/local/bin/aws_signing_helper "$@"
    ;;
esac

for arg in "$@"; do
  case "$arg" in
    --certificate|--certificate=*)
      exec /usr/local/bin/aws_signing_helper "$@"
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

awk -v leaf="$LEAF_CERT" -v inter="$INTERMEDIATES_CERT" '
  /-----BEGIN CERTIFICATE-----/ { n++ }
  n == 1 { print > leaf }
  n >= 2 { print > inter }
' "$BUNDLE"

if [ ! -s "$LEAF_CERT" ]; then
  rm -rf "$CERT_TMP_DIR"
  echo "Error: no PEM certificate block found in '$BUNDLE'." >&2
  exit 1
fi

if [ -s "$INTERMEDIATES_CERT" ]; then
  exec /usr/local/bin/aws_signing_helper "$@" \
    --certificate="$LEAF_CERT" \
    --intermediates="$INTERMEDIATES_CERT"
else
  exec /usr/local/bin/aws_signing_helper "$@" \
    --certificate="$LEAF_CERT"
fi
