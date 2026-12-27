#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# ci/git-auth.sh — git identity and credentials for one app's job
#
#   BITBUCKET_TOKEN    this app's own Bitbucket repository access token. Opens one
#                      repository. Read from the environment by git at push time, never
#                      written to disk: every step that uses git must pass it.
#   BITBUCKET_SSH_KEY  the old shared key (opens every repository of its account). Used
#                      only while the app has no token of its own.
#   APP_REPO_TOKEN     GitHub token, also read from the environment; sent to github.com
#                      only.
#
# docs/CLOUD.md#per-app-credentials
###############################################################################

git config --global user.name  'autofix-agent'
git config --global user.email 'autofix-agent@users.noreply.github.com'

# Single quotes on purpose: the variables are expanded by the helper, at push time.
# shellcheck disable=SC2016
git config --global credential.https://github.com.helper \
    '!f() { [ "$1" = get ] || exit 0; echo username=x-access-token; echo "password=${APP_REPO_TOKEN}"; }; f'

if [[ -n "${BITBUCKET_TOKEN:-}" ]]; then
    # shellcheck disable=SC2016
    git config --global credential.https://bitbucket.org.helper \
        '!f() { [ "$1" = get ] || exit 0; echo username=x-token-auth; echo "password=${BITBUCKET_TOKEN}"; }; f'
    # apps/*.conf keep their git@ URLs (the Mac uses them with its own key).
    git config --global url.https://bitbucket.org/.insteadOf 'git@bitbucket.org:'
    echo "Bitbucket: this app's own token"
    exit 0
fi

if [[ -z "${BITBUCKET_SSH_KEY:-}" ]]; then
    echo "Bitbucket: no credentials — fine for an app whose code is only on GitHub."
    exit 0
fi

echo "::warning::Bitbucket: no token for this app — using the shared key (docs/CLOUD.md#per-app-credentials)"
umask 077
mkdir -p ~/.ssh
# printf, not echo: keeps the key's newlines without interpreting escapes.
printf '%s\n' "$BITBUCKET_SSH_KEY" > ~/.ssh/id_ed25519
chmod 600 ~/.ssh/id_ed25519
# Bitbucket moved SSH to ssh.bitbucket.org (12 Nov 2026) with the same host keys.
# Redirect the old name there, and record the keys under the name ssh checks.
printf 'Host bitbucket.org\n    HostName ssh.bitbucket.org\n    HostKeyAlias bitbucket.org\n' >> ~/.ssh/config
ssh-keyscan -t rsa,ed25519 ssh.bitbucket.org 2>/dev/null | sed 's/^ssh\.bitbucket\.org/bitbucket.org/' >> ~/.ssh/known_hosts || true
chmod 600 ~/.ssh/config ~/.ssh/known_hosts
