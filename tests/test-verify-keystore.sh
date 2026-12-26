#!/usr/bin/env bash
# Offline test for ci/verify-keystore.sh. Real throwaway keystores from keytool;
# needs a JDK, no network and no secrets.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERIFY="$HERE/../ci/verify-keystore.sh"
WORK_TMP=$(mktemp -d); trap 'rm -rf "$WORK_TMP"' EXIT
unset KEYSTORE_PASSWORD_KEY

PLAIN_PASSWORD='plainpass1'
SPECIAL_PASSWORD='p=a:s!s\w0rd'
SPECIAL_ESCAPED='p\=a\:s\!s\\w0rd' # as java.util.Properties.store() writes it
SPECIAL_MISREAD='p=a:s!sw0rd'         # what Properties decodes SPECIAL_PASSWORD to

make_keystore() { # file password
    STOREPASS="$2" keytool -genkeypair -keystore "$1" -storepass:env STOREPASS \
        -alias test -dname CN=test -keyalg RSA -keysize 2048 >/dev/null 2>&1
}

props() { # line... → path of a new properties file
    local file; file=$(mktemp "$WORK_TMP/props.XXXXXX")
    printf '%s\n' "$@" > "$file"
    echo "$file"
}

# Records the argv of every java process, so the test can prove no password is in it.
JAVA_ARGV_LOG="$WORK_TMP/java-argv.log"; REAL_JAVA=$(command -v java)
export JAVA_ARGV_LOG REAL_JAVA
mkdir "$WORK_TMP/bin"
cat > "$WORK_TMP/bin/java" <<'J'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$JAVA_ARGV_LOG"
exec "$REAL_JAVA" "$@"
J
chmod +x "$WORK_TMP/bin/java"; export PATH="$WORK_TMP/bin:$PATH"

ALL_OUTPUT="$WORK_TMP/all-output.log"
fail() { echo "FAIL $1"; exit 1; }

opens() { # name verify-args...
    local name="$1" out; shift
    out=$("$VERIFY" "$@" 2>&1) || fail "$name: $out"
    echo "$out" >> "$ALL_OUTPUT"
    echo "PASS $name"
}

rejects() { # name expected-message verify-args...
    local name="$1" want="$2" out; shift 2
    if out=$("$VERIFY" "$@" 2>&1); then fail "$name: accepted"; fi
    echo "$out" >> "$ALL_OUTPUT"
    [[ "$out" == *"$want"* ]] || fail "$name: want '$want', got: $out"
    echo "PASS $name"
}

PLAIN_KS="$WORK_TMP/plain.jks";     make_keystore "$PLAIN_KS" "$PLAIN_PASSWORD"
SPECIAL_KS="$WORK_TMP/special.jks"; make_keystore "$SPECIAL_KS" "$SPECIAL_PASSWORD"
TRUNCATED_KS="$WORK_TMP/truncated.jks"; head -c 500 "$PLAIN_KS" > "$TRUNCATED_KS"
GARBAGE_KS="$WORK_TMP/garbage.jks"; echo "not a keystore" > "$GARBAGE_KS"

opens "storePassword" "$PLAIN_KS" "$(props "storePassword=$PLAIN_PASSWORD")"
opens "escaped storePassword" "$SPECIAL_KS" "$(props "storePassword=$SPECIAL_ESCAPED")"
opens "escaped RELEASE_STORE_PASSWORD" "$SPECIAL_KS" "$(props "RELEASE_STORE_PASSWORD=$SPECIAL_ESCAPED")"
opens "comments, spaces around = and CRLF" "$PLAIN_KS" \
    "$(props $'# storePassword=commented\r' "storePassword = $PLAIN_PASSWORD"$'\r')"
opens "storePassword wins over RELEASE_STORE_PASSWORD" "$PLAIN_KS" \
    "$(props "RELEASE_STORE_PASSWORD=wrong-one" "storePassword=$PLAIN_PASSWORD")"

CUSTOM_PROPS=$(props "storePassword=wrong-one" "MY_PASSWORD=$PLAIN_PASSWORD")
CONF="$WORK_TMP/app.conf"; echo 'KEYSTORE_PASSWORD_KEY="MY_PASSWORD"' > "$CONF"
PLAIN_CONF="$WORK_TMP/plain.conf"; echo 'APP_SLUG="x"' > "$PLAIN_CONF"
KEYSTORE_PASSWORD_KEY=MY_PASSWORD opens "KEYSTORE_PASSWORD_KEY from env" "$PLAIN_KS" "$CUSTOM_PROPS"
opens "KEYSTORE_PASSWORD_KEY from app conf" "$PLAIN_KS" "$CUSTOM_PROPS" "$CONF"
KEYSTORE_PASSWORD_KEY=ABSENT opens "app conf wins over env" "$PLAIN_KS" "$CUSTOM_PROPS" "$CONF"
opens "app conf without KEYSTORE_PASSWORD_KEY" "$PLAIN_KS" "$(props "storePassword=$PLAIN_PASSWORD")" "$PLAIN_CONF"
KEYSTORE_PASSWORD_KEY=ABSENT rejects "absent KEYSTORE_PASSWORD_KEY does not fall back" \
    "no store password" "$PLAIN_KS" "$(props "storePassword=$PLAIN_PASSWORD")"

rejects "missing app conf" "no such conf" "$PLAIN_KS" "$CUSTOM_PROPS" "$WORK_TMP/absent.conf"

rejects "wrong password" "did not open" "$PLAIN_KS" "$(props "storePassword=wrong-one")"
rejects "unescaped backslash, as Gradle would read it" "did not open" \
    "$SPECIAL_KS" "$(props "storePassword=$SPECIAL_PASSWORD")"
rejects "missing password key" "no store password" "$PLAIN_KS" "$(props "keyAlias=test")"
rejects "empty password" "no store password" "$PLAIN_KS" "$(props "storePassword=")"
rejects "malformed properties" "cannot read" "$PLAIN_KS" "$(props 'storePassword=\uZZZZ')"
rejects "truncated keystore" "did not open: java.io.EOFException" "$TRUNCATED_KS" "$(props "storePassword=$PLAIN_PASSWORD")"
rejects "garbage keystore" "did not open" "$GARBAGE_KS" "$(props "storePassword=$PLAIN_PASSWORD")"
rejects "missing keystore file" "did not open" "$WORK_TMP/absent.jks" "$(props "storePassword=$PLAIN_PASSWORD")"
rejects "missing properties file" "cannot read" "$PLAIN_KS" "$WORK_TMP/absent.properties"

[[ -s "$JAVA_ARGV_LOG" ]] || fail "java argv was not recorded"
for secret in "$PLAIN_PASSWORD" "$SPECIAL_PASSWORD" "$SPECIAL_ESCAPED" "$SPECIAL_MISREAD" ZZZZ wrong-one; do
    if grep -qF -e "$secret" "$ALL_OUTPUT" "$JAVA_ARGV_LOG"; then fail "password leaked to output or argv"; fi
done
echo "PASS no password in output or argv"
