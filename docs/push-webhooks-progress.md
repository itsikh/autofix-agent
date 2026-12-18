# Progress: Posture registration + push-triggered autofix

Branch: `feat/posture-and-push-webhooks` · Last updated: 2026-12-18

## Goal

1. Register the new Android app **Posture** (`itsikh/posture`, applicationId
   `com.itsikh.posture`) with autofix-agent.
2. Start a cloud fix run as soon as an `autofix` issue is filed, instead of
   waiting up to an hour for the scheduled run.

## Decisions

- **Trigger via `workflow_dispatch`, not a new workflow trigger.** A GitHub
  `issues` webhook on each bug repo posts to a Grok Bot webhook routine, which
  filters and calls `workflow_dispatch` with `app=<slug>`. `autofix.yml` is
  unchanged — it already accepts the `app` input. No `issues`/`repository_dispatch`
  trigger was added to this public repo's workflow.
- **The routine filters, the workflow decides.** Only `opened`/`labeled` with the
  app's autofix label and without `claude-active` wake the workflow; the workflow
  still re-checks everything, so a false wake-up is cheap and harmless.
- **Hourly schedule and Mac cron stay** as fallback.
- **Posture conf** mirrors wakecast: GitHub-only (no mirror), `RELEASE_MODE="skill"`,
  `LOCK_SLUG="com-itsikh-posture"` (legacy template lock name), standard
  `keystore.properties` signing — no conf signing keys needed.
- **No workflow change for Posture's keystore.** Secrets are looked up by slug;
  without them CI degrades to `RELEASE_MODE=none` with a warning.
- **Mac folder** `~/dev/Posture` is verified to exist, with `keystore.jks` in
  the project root.
- No real webhook URL, ID or secret is written anywhere in this repo
  (placeholders `<WEBHOOK_URL>` / `<WEBHOOK_SECRET>`).

## Done

- Issues webhooks registered on all 15 bug repos (done outside this repo).
- Labels `autofix` and `claude-active` exist on `itsikh/posture`.
- `apps/posture.conf` added.
- `README.md`: layout list, cloud interval note, link to the webhook doc.
- `docs/CLOUD.md`: posture added to "Currently registered".
- `docs/PUSH-WEBHOOKS.md`: setup, filter rules, repo→slug map, fallbacks,
  onboarding checklist.
- Checks: `bash -n` run per file on each `apps/*.conf` (a single
  `bash -n apps/*.conf` only checks the first file) and YAML parse of
  `autofix.yml` pass.

## Review findings (addressed in docs)

- A spurious dispatch is not just a ~1 min scan: `drift-scan` (`needs: fix`,
  `if: always()`) runs `ci/release-drift.sh --remote` without `--app`, so every
  dispatch also runs the all-apps drift check and `drift-release` may release
  apps with unreleased fixes.
- Concurrency: one pending run per group; a newer run replaces the older
  pending one, including a pending hourly all-apps scheduled run (and vice
  versa), so other apps can wait for the next hourly run or the Mac cron.
- An issue created with the label attached usually delivers both
  `issues.opened` and `issues.labeled` → possible double dispatch.
- `calcvaultdesktop` and `triviaapp` are Mac-only; dispatching them still runs
  scan + drift/release jobs for nothing.
- `gh` webhook example now reads the secret from an env var, not a literal arg.
- Label creation in onboarding is optional (the worker creates labels on first run).

## Open decisions

- ~~Routine should skip Mac-only apps~~ — done: the routine skips
  `calcvaultdesktop` and `triviaapp`.
- ~~Routine should de-duplicate `opened`/`labeled`~~ — done: the routine
  de-duplicates `opened`/`labeled` for the same issue.
- Consider passing `--app` to `drift-scan` for dispatched runs — a workflow
  change, **not done**.

## Status

Itsik approved committing, pushing `feat/posture-and-push-webhooks`, and
merging it to `main` (2026-12-18). The Grok Bot routine was updated to skip
Mac-only apps (`calcvaultdesktop`, `triviaapp`) and to de-duplicate
`opened`/`labeled` for the same issue.

## How to test

1. After merge: Actions → autofix → Run workflow, `app=posture` → the scan job
   should list posture if an open `autofix` issue exists, else `[]`.
2. End to end: open a test issue on `itsikh/posture` with label `autofix`;
   expect a delivery under Settings → Webhooks → Recent Deliveries (2xx) and an
   `autofix` run with `app=posture` within seconds.
3. Negative: add an unrelated label / open an issue without `autofix` → no run.
4. Confirm `APP_REPO_TOKEN` includes `itsikh/posture`; otherwise the scan
   silently finds no issues.
5. On the Mac: `AUTOFIX_ONLY_APP=posture ./agent.sh --list-json`.

## Next steps

- [x] Itsik's approval to commit and push (then merge to `main`).
- [ ] Add `POSTURE_KEYSTORE_BASE64` and `POSTURE_KEYSTORE_PROPERTIES` secrets
      (verify the keystore fingerprint against a published APK first) so cloud
      runs can release.
- [ ] Add `itsikh/posture` to the fine-grained `APP_REPO_TOKEN` if not already.
- [ ] Confirm the Grok Bot routine maps `itsikh/posture → posture`.
- [x] Verify the Mac folder name (`Posture`, `keystore.jks` at project root).
- [ ] Optional: pass `--app` to `drift-scan` for dispatched runs (see open decisions).
- [ ] Optional: consider the single-pending-run concurrency limit
      (see PUSH-WEBHOOKS.md "Known limit") if dispatch bursts become common.
