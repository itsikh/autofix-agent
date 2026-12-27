# shellcheck shell=bash
# lib/repo-access.sh — can the current git credentials read / write a repository?
# Changes nothing: the write check is a dry-run push, which asks for write access and
# then stops. Used by ci/check-access.sh and scripts/setup-app-tokens.sh.

repo_can_read() { GIT_TERMINAL_PROMPT=0 git ls-remote --quiet "$1" >/dev/null 2>&1; }

repo_can_write() {
    local d rc=0
    d=$(mktemp -d) || return 2
    git -C "$d" init -q
    git -C "$d" -c user.name=check -c user.email=check@localhost commit -q --allow-empty -m check
    GIT_TERMINAL_PROMPT=0 git -C "$d" push --quiet --dry-run "$1" HEAD:refs/heads/autofix-access-check >/dev/null 2>&1 || rc=1
    rm -rf "$d"
    return $rc
}
