# Push-triggered runs (issue webhooks)

Without this, a new `autofix` issue waits for the next hourly cloud run (or the
Mac's 5-minute cron, if the Mac is awake). With it, filing or labelling an issue
starts a cloud run for **that one app** within seconds.

```
bug repo (itsikh/<repo>)
  └── GitHub webhook, event: Issues
        └── POST <WEBHOOK_URL>  (Grok Bot webhook routine, signed with <WEBHOOK_SECRET>)
              └── routine filters the event, maps repo → slug
                    └── workflow_dispatch  autofix.yml  app=<slug>
                          └── scan (AUTOFIX_ONLY_APP=<slug>) → fix <slug>
```

Nothing in `autofix.yml` changed: it already accepts `workflow_dispatch` with an
`app` input, which sets `AUTOFIX_ONLY_APP` for the scan job.

## What the routine does

For every delivery it receives:

1. Verify the `X-Hub-Signature-256` header against `<WEBHOOK_SECRET>`; drop on mismatch.
2. Ignore everything except `X-GitHub-Event: issues` with `action` = `opened` or `labeled`.
3. Map `repository.full_name` to an app slug (table below). Unknown repo → ignore.
4. Require that the issue carries the app's autofix label (`autofix` unless the
   conf sets `AUTOFIX_LABEL`) and does **not** carry `claude-active`. For
   `labeled`, the label just added should be the autofix label — otherwise every
   label the worker itself adds (`claude-active`, …) would re-trigger.
5. Skip Mac-only apps (`calcvaultdesktop`, `triviaapp`, see the map below): the
   cloud can't fix them, and a dispatch would still run the scan and
   drift/release jobs for nothing.
6. De-duplicate: an issue created with the label already attached (as the
   in-app reporters do) usually produces **both** `issues.opened` and
   `issues.labeled`, so a naive routine dispatches twice. Act on `labeled` when
   the added label is the autofix label, and on `opened` only if the issue
   already carries that label; also drop repeated deliveries for the same issue
   (`repository.full_name` + `issue.number`) within a short window (a few minutes).
7. `POST /repos/itsikh/autofix-agent/actions/workflows/autofix.yml/dispatches`
   with `{"ref":"main","inputs":{"app":"<slug>"}}`, using a token with
   **Actions: write** on `itsikh/autofix-agent` (and nothing else).

The routine only decides *whether to wake the workflow*. The workflow re-checks
everything itself (open issues, label, `claude-active`, `APPROVED_BY`), so a
spurious dispatch fixes nothing it shouldn't. It is **not** free, though: the
`drift-scan` job (`needs: fix`, `if: always()`) runs
`ci/release-drift.sh --remote` without `--app`, so every dispatch — including a
spurious one — also runs the all-apps drift check, and `drift-release` may then
release any app that has unreleased fixes. Keep the routine's filter tight.

## Repo → slug map

| Bug repo | Slug | Autofix label | Note |
|---|---|---|---|
| itsikh/Anova | anova | `autofix` | |
| itsikh/buddy-app | buddy | `autofix` | |
| itsikh/calc-vault | calcvault | `autofix` | |
| itsikh/calc-vault-desktop | calcvaultdesktop | `approved` | `CLOUD_SKIP`, Mac only — routine should skip; Mac cron handles it |
| itsikh/CallAuditer | callguard | `autofix` | |
| itsikh/cash-releases | cash | `autofix` | |
| itsikh/finnencer | finnencer | `autofix` | |
| itsikh/MedReminder | medreminder | `autofix` | |
| itsikh/mychef-releases | mychef | `autofix` | |
| itsikh/mylock | mylock | `autofix` | |
| itsikh/myradio | myradio | `autofix` | |
| itsikh/posture | posture | `autofix` | |
| itsikh/sosblocker-releases | sosblocker | `autofix` | |
| itsikh/trivia-releases | triviaapp | `auto-fix` | no `CODE_REPO`, Mac only — routine should skip |
| itsikh/WakeCast | wakecast | `autofix` | |

The source of truth is `BUGS_REPO` / `AUTOFIX_LABEL` in `apps/*.conf`; keep the
routine's map in step with it. GitHub repo names are case-insensitive, so the
routine should compare `full_name` lower-cased.

## Fallbacks

Push triggering is an accelerator, not a dependency. If the routine is down, a
delivery fails, or a dispatch is dropped, the issue is still picked up by:

- the hourly `schedule` run of `autofix.yml` (all apps), and
- the Mac cron (`wrapper.sh` → `agent.sh`, every 5 min) when the Mac is awake.

The `claude-active` label keeps the three paths from working the same issue twice.

**Known limit:** the workflow has a single `concurrency: autofix` group with
`cancel-in-progress: false`. While a run is in progress GitHub keeps at most
**one pending** run per group; a newer run replaces (cancels) the older pending
one. That applies across triggers: a dispatch for one app can replace a pending
hourly all-apps `schedule` run, and a scheduled run can replace a pending
dispatch. Issues of the replaced run's apps (for a replaced scheduled run, every
other app) then wait for the following hourly run or the Mac cron — delayed,
not lost.

## Webhook settings (per bug repo)

Repo → Settings → Webhooks → Add webhook:

| Field | Value |
|---|---|
| Payload URL | `<WEBHOOK_URL>` |
| Content type | `application/json` |
| Secret | `<WEBHOOK_SECRET>` |
| Events | *Let me select individual events* → **Issues** only |
| Active | ✓ |

Or with `gh` (real values come from the routine's config, never from this repo):

```bash
# ROUTINE_WEBHOOK_SECRET holds <WEBHOOK_SECRET>, e.g. read -rs ROUTINE_WEBHOOK_SECRET
gh api repos/itsikh/<repo>/hooks -X POST \
  -f name=web -F active=true -f 'events[]=issues' \
  -f config[url]='<WEBHOOK_URL>' -f config[content_type]=json \
  -f config[secret]="$ROUTINE_WEBHOOK_SECRET"
```

Read the secret from an environment variable rather than typing it as a literal
argument, so it doesn't land in shell history (it is still briefly visible in
the process list while `gh` runs).

**Never commit the URL or the secret** — this repository is public.

## Onboarding a new app

1. **Conf** — add `apps/<slug>.conf` (see [README](../README.md#registering-a-new-app));
   for cloud runs include `CODE_REPO` (prefer the GitHub URL).
2. **Labels** on the bug repo (optional) — `autofix` (or the conf's
   `AUTOFIX_LABEL`) and `claude-active`. The worker creates them automatically
   on its first run, so this only matters if you want them before that. Labels
   that already exist may have other colors; that's fine.
   ```bash
   gh label create autofix       --repo itsikh/<repo> --color 0E8A16
   gh label create claude-active --repo itsikh/<repo> --color FBCA04
   ```
3. **Token access** — add the repo to the fine-grained `APP_REPO_TOKEN`
   (Contents + Issues read/write). Without it the scan silently sees no issues.
4. **Keystore secrets** on `itsikh/autofix-agent`, so the cloud run can release
   (without them it stops at "fix pushed" and warns):
   `<SLUG>_KEYSTORE_BASE64` and `<SLUG>_KEYSTORE_PROPERTIES` — see
   [CLOUD.md#signing](CLOUD.md#signing) for the commands.
5. **Webhook** — add the Issues webhook to the new bug repo (settings above).
6. **Routine map** — add `<owner>/<repo> → <slug>` (and a non-default label, if
   any) to the Grok Bot routine, and to the table above.
7. **Test** — open an issue with the autofix label and check that an
   `autofix` run with `app=<slug>` starts in the Actions tab; Repo → Settings →
   Webhooks → Recent Deliveries shows the delivery and the routine's response.
