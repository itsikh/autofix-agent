#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# verify-keystore.sh — prove a signing keystore opens with its stored password
#
#   ci/verify-keystore.sh <keystore> <properties> [apps/<slug>.conf]
#
# Reads the password only from KEYSTORE_PASSWORD_KEY (conf, else environment).
# If that is unset, tries storePassword, then RELEASE_STORE_PASSWORD.
# Uses Java because Gradle does: sed or grep would not decode backslash escapes.
# The password never appears in the output or in a process's arguments.
###############################################################################

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE="usage: verify-keystore.sh <keystore> <properties> [apps/<slug>.conf]"
KEYSTORE="${1:?$USAGE}"
PROPERTIES="${2:?$USAGE}"
CONF_FILE="${3:-}"

if [[ -n "$CONF_FILE" ]]; then
    [[ -f "$CONF_FILE" ]] || { echo "ERROR: no such conf: $CONF_FILE" >&2; exit 1; }
    # shellcheck disable=SC1090
    source "$CONF_FILE"
fi

if [[ -n "${KEYSTORE_PASSWORD_KEY:-}" ]]; then
    PASSWORD_KEYS=("$KEYSTORE_PASSWORD_KEY")
else
    PASSWORD_KEYS=(storePassword RELEASE_STORE_PASSWORD)
fi

java "$HERE/VerifyKeystore.java" "$KEYSTORE" "$PROPERTIES" "${PASSWORD_KEYS[@]}"
