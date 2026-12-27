#!/usr/bin/env bash
set -uo pipefail
# Offline tests of ci/git-auth.sh, the credential isolation and lib/repo-access.sh.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT" || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false
unset GIT_CONFIG_GLOBAL BITBUCKET_TOKEN BITBUCKET_SSH_KEY APP_REPO_TOKEN
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
is()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: got '$2', want '$3'"; fi; }
cred() { printf 'protocol=https\nhost=%s\n\n' "$1" | git credential fill 2>/dev/null | sed -n 's/^password=//p'; }
fresh() { export HOME="$T/$1"; mkdir -p "$HOME"; cd "$HOME" || exit 1; }
# ssh-keyscan would go to the network
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "ssh.bitbucket.org ssh-ed25519 AAAA"\n' > "$T/bin/ssh-keyscan"; chmod +x "$T/bin/ssh-keyscan"
export PATH="$T/bin:$PATH"

fresh token
BITBUCKET_TOKEN=bb-one BITBUCKET_SSH_KEY=shared bash "$ROOT/ci/git-auth.sh" > out
export BITBUCKET_TOKEN=bb-one APP_REPO_TOKEN=gh-one
is "bitbucket.org gets the app's own token" "$(cred bitbucket.org)" bb-one
is "github.com gets the GitHub token" "$(cred github.com)" gh-one
is "another host gets nothing" "$(cred example.com)" ""
is "git@ URLs go through the token" "$(git ls-remote --get-url git@bitbucket.org:itsik_harel/x.git)" "https://bitbucket.org/itsik_harel/x.git"
[[ ! -e "$HOME/.ssh" ]] && ok "the shared key is not installed beside a token" || bad "the shared key was installed"
! grep -rq 'bb-one\|gh-one' "$HOME" && ok "no token on disk or in the output" || bad "a token was written"

# The environment of an AI fix session (worker.sh gated_env_init).
WORK_TMP="$T/work"; mkdir -p "$WORK_TMP"
eval "$(sed -n '/^gated_env_init() {/,/^}/p' "$ROOT/worker.sh")"
gated_env_init
printf 'protocol=https\nhost=bitbucket.org\n\n' > "$T/q"
is "a fix session has no BITBUCKET_TOKEN" "$("${GATED_ENV[@]}" bash -c 'echo "${BITBUCKET_TOKEN:-none}"')" none
is "a fix session's git runs no helper" "$("${GATED_ENV[@]}" git credential fill < "$T/q" 2>/dev/null | grep -c '^password=')" 0
grep -q -- '-u BITBUCKET_TOKEN' "$ROOT/ci/trusted-build.sh" && ok "the trusted build hides it from Gradle" || bad "trusted build passes the token to Gradle"
unset BITBUCKET_TOKEN APP_REPO_TOKEN

fresh shared
BITBUCKET_SSH_KEY=shared bash "$ROOT/ci/git-auth.sh" > out
is "no token: the shared key is used" "$(cat .ssh/id_ed25519)" shared
grep -q '::warning::' out && ok "and says so" || bad "no warning"
is "git@ URLs stay on SSH" "$(git ls-remote --get-url git@bitbucket.org:a/b.git)" "git@bitbucket.org:a/b.git"

fresh none
bash "$ROOT/ci/git-auth.sh" > out && ok "no Bitbucket credentials is not an error" || bad "failed without credentials"
[[ ! -e .ssh ]] && ok "and installs nothing" || bad ".ssh created"

# lib/repo-access.sh, against local repositories
source "$ROOT/lib/repo-access.sh"
git init -q --bare "$T/r.git"
repo_can_read "$T/r.git" && repo_can_write "$T/r.git" && ok "readable and writable repo" || bad "access check on a good repo"
is "the check pushed nothing" "$(git -C "$T/r.git" for-each-ref | wc -l | tr -d ' ')" 0
! repo_can_read "$T/absent.git" && ! repo_can_write "$T/absent.git" && ok "absent repo is refused" || bad "absent repo passes"

# Every step that runs git with Bitbucket must be handed the token.
is "steps with the token" "$(grep -c "BITBUCKET_TOKEN: \${{ secrets\[format('{0}_BITBUCKET_TOKEN', matrix.app)\] }}" "$ROOT/.github/workflows/autofix.yml")" 8
[[ $fail -eq 0 ]] && echo "all passed" || { echo "FAILED"; exit 1; }
