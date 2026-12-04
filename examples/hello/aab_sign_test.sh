#!/usr/bin/env bash
set -euo pipefail
r="${RUNFILES_DIR:-$TEST_SRCDIR}"
out="$TEST_TMPDIR/signed"

# Without the variables it fails and names them.
if HELLO_UPLOAD_KEY_ALIAS=androiddebugkey "$r/$SIGN" --output "$out/" 2>"$TEST_TMPDIR/err"; then
  echo "signed without HELLO_UPLOAD_STORE_FILE" >&2
  exit 1
fi
grep -q HELLO_UPLOAD_STORE_FILE "$TEST_TMPDIR/err"

export HELLO_UPLOAD_STORE_FILE="$r/$KEYSTORE"
export HELLO_UPLOAD_STORE_PASSWORD=android
export HELLO_UPLOAD_KEY_ALIAS=androiddebugkey
export HELLO_UPLOAD_KEY_PASSWORD=android
RUNFILES_DIR="$r" "$r/$SIGN" --output "$out/"

# The JDK the sign target runs is in its runfiles.
jarsigner="$(find -L "$r" -path '*/bin/jarsigner' -type f | head -n 1)"
"$jarsigner" -verify "$out/hello-signed.aab" | grep -q "jar verified"

# jarsigner options instead of the variables, as before signing_env_prefix.
env -u HELLO_UPLOAD_STORE_FILE RUNFILES_DIR="$r" "$r/$SIGN" --output "$out/explicit.aab" \
  -keystore "$r/$KEYSTORE" -storepass android androiddebugkey
"$jarsigner" -verify "$out/explicit.aab" | grep -q "jar verified"
