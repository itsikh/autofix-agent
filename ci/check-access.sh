#!/usr/bin/env bash
set -uo pipefail

###############################################################################
# ci/check-access.sh <apps/*.conf> — does this job's credential set open exactly what
# the app needs? Run by .github/workflows/access-check.yml after ci/git-auth.sh.
# Changes nothing (lib/repo-access.sh). Exit 1 when an access is missing or too wide.
###############################################################################

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
# shellcheck source=../lib/repo-access.sh
source lib/repo-access.sh
# shellcheck disable=SC1090
source "${1:?usage: check-access.sh <apps/*.conf>}"

bad=0
must()  { if repo_can_write "$1"; then echo "OK       can write  $2"; else echo "MISSING  cannot write  $2"; bad=1; fi; }
mustnt() { if repo_can_write "$1"; then echo "TOO WIDE can write  $2"; bad=1; else echo "OK       cannot write  $2"; fi; }

[[ -n "${CODE_REPO:-}" ]] || { echo "${APP_SLUG}: not a cloud app"; exit 0; }
must "$CODE_REPO" "its code repo"
[[ -z "${CODE_REPO_MIRROR:-}" ]] || must "$CODE_REPO_MIRROR" "its second code repo"
must "https://github.com/${BUGS_REPO}.git" "its tickets and releases repo"

mustnt "https://github.com/itsikh/autofix-agent.git" "the bot itself"
if [[ "$APP_SLUG" == "calcvault" ]]; then
    mustnt "git@bitbucket.org:itsik_harel/cash.git" "another app's code"
else
    mustnt "git@bitbucket.org:itsik_harel/calc-vault.git" "Calc Vault's code"
    mustnt "https://github.com/itsikh/calc-vault.git" "Calc Vault's releases"
fi
mustnt "https://github.com/itsikh/calc-vault-desktop.git" "Calc Vault desktop"
exit $bad
