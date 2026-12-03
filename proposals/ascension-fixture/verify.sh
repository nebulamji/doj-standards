#!/bin/sh
# Public, offline, verification only. Run with OpenSSL 3.5+ on PATH.
set -eu
cd "$(dirname "$0")"
umask 077
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
openssl base64 -d -A -in signature.b64 -out "$temp/signature"
verify() { openssl pkeyutl -verify -pubin -inkey public.pem -sigfile "$temp/signature" -rawin -in "$1"; }
verify message.txt
sed 's/No action/One action/' message.txt > "$temp/edited"
if verify "$temp/edited" >/dev/null 2>&1; then echo 'ERROR: changed message accepted' >&2; exit 1; fi
printf '%s\n' 'PASS: original verified; edited message rejected.'
