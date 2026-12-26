#!/usr/bin/env bash
set -uo pipefail

###############################################################################
# ci/sign-release.sh — sign and publish a staged signjob release
#
# Runs in the workflow's `sign` job: a fresh runner whose only secret beyond the
# release-publishing token is the app's signing key, held in a GitHub ENVIRONMENT
# (<slug>-signing) that no other job can read. It runs no app code and no AI: only
# aapt2, zipalign and apksigner from the preinstalled SDK, and gh.
#
# Input: the stage directory ci/trusted-build.sh wrote (app-release-unsigned.apk,
# meta.json, notes.md) and STAGE_SHA256, the hash that job reported through its job
# output: an artifact any other job of the run uploaded is refused. Checks before the key is even decoded: the tag and version
# are well formed and newer than the latest release, the APK is SIGN_PACKAGE at
# exactly that version. After signing: exactly one signer, whose certificate
# SHA-256 equals the pinned SIGN_CERT_SHA256 (a wrong secret can never publish).
#
# Usage:
#   STAGE_SHA256=… KEYSTORE_BASE64=… KEYSTORE_PROPERTIES=… GH_TOKEN=… ci/sign-release.sh apps/calcvault.conf <stage-dir>
#
# Test hooks: APKSIGNER, AAPT2, ZIPALIGN.
###############################################################################

CONF_FILE="${1:?usage: sign-release.sh <apps/*.conf> <stage-dir>}"
STAGE="${2:?usage: sign-release.sh <apps/*.conf> <stage-dir>}"
[[ -f "$CONF_FILE" ]] || { echo "ERROR: no such conf: $CONF_FILE" >&2; exit 1; }
# shellcheck disable=SC1090
source "$CONF_FILE"
: "${APP_SLUG:?CONF: APP_SLUG is required}"
: "${BUGS_REPO:?CONF: BUGS_REPO is required}"
: "${SIGN_PACKAGE:?CONF: SIGN_PACKAGE is required}"
: "${SIGN_CERT_SHA256:?CONF: SIGN_CERT_SHA256 is required}"
RELEASE_ASSET_NAME="${RELEASE_ASSET_NAME:-app-release.apk}"
RELEASE_KEEP="${RELEASE_KEEP:-5}"

log() { echo "[sign] [$APP_SLUG] $*"; }
die() { echo "[sign] [$APP_SLUG] ERROR: $*" >&2; exit 1; }

# These must come from the environment secret; refuse to run half-configured.
[[ -n "${KEYSTORE_BASE64:-}" && -n "${KEYSTORE_PROPERTIES:-}" ]] \
    || die "no signing secrets — set them on the ${APP_SLUG}-signing environment"

BT=$(ls -d "${ANDROID_HOME:-/usr/local/lib/android/sdk}"/build-tools/* 2>/dev/null | sort -V | tail -1)
APKSIGNER="${APKSIGNER:-$BT/apksigner}"
AAPT2="${AAPT2:-$BT/aapt2}"
ZIPALIGN="${ZIPALIGN:-$BT/zipalign}"
for t in "$APKSIGNER" "$AAPT2" "$ZIPALIGN"; do [[ -x "$t" ]] || die "missing build tool: $t"; done

IN="$STAGE/app-release-unsigned.apk"
[[ -f "$IN" && -f "$STAGE/meta.json" && -f "$STAGE/notes.md" ]] || die "incomplete stage in $STAGE"

# ── Checks before the key exists on this machine ─────────────────────────────
# shellcheck source=../lib/apk-trust.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/apk-trust.sh"
[[ "${STAGE_SHA256:-}" =~ ^[0-9a-f]{64}$ ]] || die "no STAGE_SHA256 from the trusted-build job"
[[ "$(stage_sha256 "$STAGE")" == "$STAGE_SHA256" ]] \
    || die "the stage is not the one the trusted-build job made — refusing to sign"
read -r tag name code < <(python3 - "$STAGE/meta.json" <<'PY'
import json, re, sys
m = json.load(open(sys.argv[1]))
tag, name, code = m.get("tag"), m.get("versionName"), m.get("versionCode")
ok = (isinstance(tag, str) and re.fullmatch(r"v\d+\.\d+\.\d+", tag) and name == tag[1:]
      and isinstance(code, int) and not isinstance(code, bool) and 0 < code < 2100000000)
if not ok: sys.exit(1)
print(tag, name, code)
PY
) || die "meta.json is malformed"

badge=$("$AAPT2" dump badging "$IN" 2>/dev/null | head -1)
[[ "$badge" == "package: name='${SIGN_PACKAGE}' versionCode='${code}' versionName='${name}'"* ]] \
    || die "staged APK is not ${SIGN_PACKAGE} ${code}/${name}"

latest=$(gh release list --repo "$BUGS_REPO" --exclude-drafts --exclude-pre-releases --limit 1 \
    --json tagName -q '.[0].tagName' 2>/dev/null) || die "cannot list releases"
python3 -c 'import sys; a,b=(tuple(map(int,v.lstrip("v").split("."))) for v in sys.argv[1:3]); sys.exit(0 if a>b else 1)' \
    "$tag" "${latest:-v0.0.0}" || die "$tag is not newer than the latest release ${latest}"
if gh release view "$tag" --repo "$BUGS_REPO" >/dev/null 2>&1; then
    die "a release $tag already exists"
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
chmod 700 "$WORK"
ALIGNED="$WORK/aligned.apk"
if "$ZIPALIGN" -c -p 4 "$IN" >/dev/null 2>&1; then
    cp "$IN" "$ALIGNED"
else
    "$ZIPALIGN" -f -p 4 "$IN" "$ALIGNED" >/dev/null || die "zipalign failed"
fi

# ── Sign ──────────────────────────────────────────────────────────────────────
KS="$WORK/ks"
( umask 077; mkdir -p "$KS"
  printf '%s' "$KEYSTORE_BASE64" | base64 -d > "$KS/release.jks" ) || die "keystore secret does not decode"
# storePassword / keyAlias / keyPassword from the properties secret, each into its own
# 0600 file: apksigner reads passwords from file:, so none is on a command line.
( umask 077; KS_DIR="$KS" python3 - <<'PY'
import os, sys
props = {}
for line in os.environ["KEYSTORE_PROPERTIES"].splitlines():
    line = line.strip()
    if not line or line[0] in "#!" or "=" not in line: continue
    k, v = line.split("=", 1)
    props[k.strip()] = v.strip()
d = os.environ["KS_DIR"]
for k in ("storePassword", "keyAlias", "keyPassword"):
    if not props.get(k): sys.exit(f"keystore properties lack {k}")
    with open(os.path.join(d, k), "w") as f: f.write(props[k] + "\n")
PY
) || die "keystore properties secret is incomplete"
unset KEYSTORE_BASE64 KEYSTORE_PROPERTIES

OUT="$WORK/$RELEASE_ASSET_NAME"
"$APKSIGNER" sign --ks "$KS/release.jks" --ks-key-alias "$(cat "$KS/keyAlias")" \
    --ks-pass "file:$KS/storePassword" --key-pass "file:$KS/keyPassword" \
    --out "$OUT" "$ALIGNED" >/dev/null 2>&1 || { rm -rf "$KS"; die "apksigner sign failed"; }
rm -rf "$KS"   # the key is gone before anything is published

cert=$(apk_cert_sha256 "$OUT") || die "the signed APK does not verify with exactly one certificate"
[[ "$cert" == "$(norm_sha256 "$SIGN_CERT_SHA256")" ]] \
    || die "signed APK's certificate is not the pinned one — wrong secret?"
log "signed $tag; certificate matches the pinned SHA-256"

# ── Publish ───────────────────────────────────────────────────────────────────
gh release create "$tag" --repo "$BUGS_REPO" --title "$tag" --notes-file "$STAGE/notes.md" "$OUT" \
    >/dev/null || die "gh release create failed"
draft=$(gh release view "$tag" --repo "$BUGS_REPO" --json isDraft -q .isDraft 2>/dev/null || echo unknown)
assets=$(gh release view "$tag" --repo "$BUGS_REPO" --json assets -q '[.assets[].name] | join(",")' 2>/dev/null || echo "")
[[ "$draft" == "false" ]] || die "$tag is still a draft — the upload never finished"
[[ ",$assets," == *",$RELEASE_ASSET_NAME,"* ]] || die "$tag carries no $RELEASE_ASSET_NAME"
log "Released $tag"

tags=$(gh release list --repo "$BUGS_REPO" --limit 100 --exclude-drafts --exclude-pre-releases \
    --json tagName -q '.[].tagName' 2>/dev/null || true)
if [[ "$(head -1 <<<"$tags")" == "$tag" ]]; then
    tail -n +"$((RELEASE_KEEP + 1))" <<<"$tags" | while read -r old; do
        [[ -n "$old" ]] && gh release delete "$old" --repo "$BUGS_REPO" --yes >/dev/null 2>&1 \
            || true
    done
fi
