#!/usr/bin/env bash
###############################################################################
# lib/apk-trust.sh — what a signed APK proves. Sourced by ci/trusted-build.sh and
# ci/sign-release.sh; needs $APKSIGNER.
###############################################################################

# apk_cert_sha256 <apk> — the SHA-256 (lower-case hex) of the ONE certificate that
# signed it; fails when it does not verify or names more than one certificate.
# --min-sdk-version 26: only the whole-file schemes (v2+) count, never v1, which does
# not cover every entry. build-tools <= 36 prints "Signer #1 certificate SHA-256
# digest: …", 37+ prints "V3.0 Signer: certificate SHA-256 digest: …" per scheme.
apk_cert_sha256() {
    local out digests
    out=$("$APKSIGNER" verify --min-sdk-version 26 --print-certs "$1" 2>/dev/null) || return 1
    digests=$(grep -E 'Signer.*certificate SHA-256 digest:' <<<"$out" | awk '{print $NF}' \
        | tr 'A-F' 'a-f' | tr -d ':' | sort -u)
    [[ "$digests" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$digests"
}

# norm_sha256 <hex, any case, colons allowed>
norm_sha256() { tr 'A-F' 'a-f' <<<"$1" | tr -d ': '; }

# apk_commit <apk> — the commit the APK was built from, as the Android Gradle plugin
# records it (META-INF/version-control-info.textproto). Only meaningful for an APK
# whose certificate was checked first: the signature covers this entry.
apk_commit() {
    python3 -I - "$1" <<'PY'
import re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = [i for i in z.infolist() if i.filename == "META-INF/version-control-info.textproto"]
if len(names) != 1 or names[0].file_size > 4096: sys.exit(1)
revs = re.findall(r'^\s*revision:\s*"([0-9a-f]{40})"\s*$', z.read(names[0]).decode("utf-8", "replace"), re.M)
if len(revs) != 1: sys.exit(1)
print(revs[0])
PY
}

# stage_sha256 <stage-dir> — one hash over the three files handed to the sign job.
stage_sha256() {
    python3 -I - "$1" <<'PY'
import hashlib, os, sys
h = hashlib.sha256()
for n in ("app-release-unsigned.apk", "meta.json", "notes.md"):
    with open(os.path.join(sys.argv[1], n), "rb") as f: h.update(f"{n}:{hashlib.sha256(f.read()).hexdigest()}\n".encode())
print(h.hexdigest())
PY
}
