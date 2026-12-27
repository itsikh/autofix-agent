#!/usr/bin/env bash
set -uo pipefail

###############################################################################
# scripts/setup-app-tokens.sh — give every app its own credentials (run by the owner)
#
#   bash scripts/setup-app-tokens.sh          asks for what is still missing
#   bash scripts/setup-app-tokens.sh --all    asks for everything again (new tokens)
#
# For each token: says where to create it, reads it without showing it, checks that it
# opens what it should and nothing more, and stores it as a GitHub secret. Tokens are
# never printed, written to disk or put on a command line. Enter skips one.
# docs/CLOUD.md#per-app-credentials
###############################################################################

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
# shellcheck source=../lib/repo-access.sh
source lib/repo-access.sh
REPO="itsikh/autofix-agent"
WORKSPACE="itsik_harel"
ALL="${1:-}"

[[ -t 0 ]] || { echo "Run this in your own terminal: it asks for tokens."; exit 1; }
command -v gh >/dev/null || { echo "gh is not installed"; exit 1; }
have_repo=$(gh secret list -R "$REPO" --json name -q '.[].name') || { echo "gh cannot read the secrets of $REPO — run: gh auth login"; exit 1; }
have_code=$(gh secret list -R "$REPO" -e calcvault-code --json name -q '.[].name') || exit 1
have_sign=$(gh secret list -R "$REPO" -e calcvault-signing --json name -q '.[].name') || exit 1
has() { [[ "$ALL" != "--all" ]] && grep -qx "$2" <<< "$1"; }

# A git setup of its own: none of this Mac's saved logins or SSH keys can answer for a token.
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_SSH_COMMAND=/usr/bin/false
export GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false

TOKEN=""
ask() { printf '\nPaste the token (it stays hidden), or Enter to skip: '; IFS= read -rs TOKEN; echo; TOKEN="${TOKEN//[[:space:]]/}"; [[ -n "$TOKEN" ]]; }
bb()  { ( export BITBUCKET_TOKEN="$TOKEN"; bash ci/git-auth.sh >/dev/null && "$@" ); }
ghb() { ( export APP_REPO_TOKEN="$TOKEN"; unset BITBUCKET_TOKEN; bash ci/git-auth.sh >/dev/null && "$@" ); }
save() { # name [environment]
    if [[ -n "${2:-}" ]]; then printf '%s' "$TOKEN" | gh secret set "$1" -R "$REPO" -e "$2"
    else printf '%s' "$TOKEN" | gh secret set "$1" -R "$REPO"; fi
}
skipped=0

# ── Bitbucket: one repository access token per app ───────────────────────────
rows=$(for c in apps/*.conf; do (
    # shellcheck disable=SC1090
    source "$c" >/dev/null 2>&1
    for u in "${CODE_REPO:-}" "${CODE_REPO_MIRROR:-}"; do
        [[ "$u" == git@bitbucket.org:* ]] && { r="${u##*/}"; echo "$APP_SLUG ${r%.git}"; }
    done; true ); done)
total=$(grep -c . <<< "$rows"); i=0
while read -r app repo <&3; do
    i=$((i + 1))
    name="$(tr '[:lower:]' '[:upper:]' <<< "$app")_BITBUCKET_TOKEN"
    env=""; have="$have_repo"
    [[ "$app" == "calcvault" ]] && { env="calcvault-code"; have="$have_code"; }
    if has "$have" "$name"; then echo "[$i/$total] $app: already set"; continue; fi
    echo; echo "── Bitbucket $i/$total: $app ──"
    echo "Open  https://bitbucket.org/$WORKSPACE/$repo/admin/access-tokens"
    echo "      (repository settings → Security → Access tokens → Create)"
    echo "Name: autofix   Permissions: Repositories Read + Write, nothing else"
    other="calc-vault"; [[ "$app" == "calcvault" ]] && other="cash"
    while :; do
        ask || { echo "skipped"; skipped=1; break; }
        if ! bb repo_can_write "git@bitbucket.org:$WORKSPACE/$repo.git"; then
            echo "This token cannot write to $repo. Wrong repository, or Write is not ticked? Try again."; continue
        fi
        if bb repo_can_read "git@bitbucket.org:$WORKSPACE/$other.git"; then
            echo "This token also opens $other, so it is not a repository token. Create it inside $repo."; continue
        fi
        save "$name" "$env" && echo "$app: checked and saved"; break
    done
done 3<<< "$rows"

# ── GitHub: Calc Vault's own token ───────────────────────────────────────────
gh_url() { echo "https://github.com/settings/personal-access-tokens/new?name=$1&target_name=itsikh&contents=$2&issues=$2"; }
if has "$have_code" APP_REPO_TOKEN && has "$have_sign" APP_REPO_TOKEN; then
    echo "GitHub, Calc Vault: already set"
else
    echo; echo "── GitHub 1/2: Calc Vault ──"
    echo "Open  $(gh_url autofix-calcvault write)"
    echo "Repository access: Only select repositories → calc-vault"
    echo "Permissions: Contents and Issues, both Read and write"
    while :; do
        ask || { echo "skipped"; skipped=1; break; }
        if ! ghb repo_can_write "https://github.com/itsikh/calc-vault.git"; then
            echo "This token cannot write to calc-vault (Contents: Read and write). Try again."; continue
        fi
        # No title: GitHub refuses it as invalid (422) when the token may write issues, creates nothing.
        code=$(GH_TOKEN="$TOKEN" gh api -X POST repos/itsikh/calc-vault/issues --input - -i <<< '{}' 2>/dev/null | head -1)
        if [[ "$code" != *" 422"* ]]; then echo "This token cannot write issues in calc-vault. Try again."; continue; fi
        if ghb repo_can_write "https://github.com/$REPO.git" || ghb repo_can_write "https://github.com/itsikh/calc-vault-desktop.git"; then
            echo "This token opens more than calc-vault. Select only that repository."; continue
        fi
        save APP_REPO_TOKEN calcvault-code && save APP_REPO_TOKEN calcvault-signing && echo "Calc Vault: checked and saved"; break
    done
fi

# ── GitHub: read-only token for finding work ─────────────────────────────────
if has "$have_repo" SCAN_TOKEN; then
    echo "GitHub, scan: already set"
else
    bugs=$(for c in apps/*.conf; do ( source "$c" >/dev/null 2>&1; [[ -n "${CODE_REPO:-}" ]] && echo "$BUGS_REPO"; true ); done | sort -u)
    echo; echo "── GitHub 2/2: read-only, for finding tickets ──"
    echo "Open  $(gh_url autofix-scan read)"
    echo "Permissions: Contents and Issues, both Read-only"
    echo "Repository access: Only select repositories →"
    sed 's#^itsikh/#      #' <<< "$bugs"
    while :; do
        ask || { echo "skipped"; skipped=1; break; }
        bad=""
        for r in $bugs; do
            GH_TOKEN="$TOKEN" gh issue list -R "$r" --limit 1 >/dev/null 2>&1 \
                && GH_TOKEN="$TOKEN" gh release list -R "$r" --limit 1 >/dev/null 2>&1 || bad="$bad ${r#itsikh/}"
        done
        [[ -z "$bad" ]] || { echo "This token cannot read:$bad. Add them and try again."; continue; }
        if ghb repo_can_write "https://github.com/itsikh/calc-vault.git"; then echo "This token can write. Make it Read-only."; continue; fi
        save SCAN_TOKEN && echo "Scan: checked and saved"; break
    done
fi

TOKEN=""
echo
if [[ $skipped -eq 1 ]]; then echo "Some were skipped. Run this again any time: it asks only for what is missing."
else echo "All set. Tell Claude, who runs the access check before the old shared key is removed."; fi
