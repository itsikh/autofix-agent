#!/usr/bin/env bash
# Offline test for worker.sh's APPROVED_BY gate (filter_approved). A fake `gh`
# answers the GraphQL timeline query per issue number; no network is used.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_TMP=$(mktemp -d); trap 'rm -rf "$WORK_TMP"' EXIT
FAKE="$WORK_TMP/fake"; mkdir -p "$FAKE/bin"

log() { :; }
run_with_timeout() { "$@"; }
run_py() { local f="$1"; shift; python3 -c "$*" "$f"; }
eval "$(awk '/^filter_approved\(\) \{/,/^\}/' "$HERE/../worker.sh")"

cat > "$FAKE/bin/gh" <<'G'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in n=*) n="${a#n=}" ;; esac; done
f="$FAKE_DIR/issue_$n.json"; [[ -f "$f" ]] || exit 1; cat "$f"
G
chmod +x "$FAKE/bin/gh"; export PATH="$FAKE/bin:$PATH" FAKE_DIR="$FAKE"

ev() { # login createdAt [label]
    printf '{"__typename":"LabeledEvent","createdAt":"%s","label":{"name":"%s"},"actor":{"login":"%s"}}' "$2" "${3:-approved}" "$1"; }
issue() { # n lastEditedAt nodes...   (all issues filed at 2026-11-16T07:00:00Z)
    local n="$1" edited="$2"; shift 2
    local IFS=,
    printf '{"data":{"repository":{"issue":{"createdAt":"2026-11-16T07:00:00Z","lastEditedAt":%s,"title":"T%s","bodyText":"rendered %s","timelineItems":{"nodes":[%s]}}}}}' "$edited" "$n" "$n" "$*" > "$FAKE/issue_$n.json"; }

issue 1 null "$(ev itsikh 2026-11-16T10:00:00Z)"                                   # approved by owner → kept
issue 2 null "$(ev reporter-bot 2026-11-16T10:00:00Z)"                             # self-approved → dropped
issue 3 '"2026-11-16T11:00:00Z"' "$(ev itsikh 2026-11-16T10:00:00Z)"               # body edited after → dropped
issue 4 null "$(ev itsikh 2026-11-16T09:00:00Z),$(ev someone 2026-11-16T10:00:00Z)" # re-labelled by other → dropped
issue 5 null "$(ev itsikh 2026-11-16T10:00:00Z),{\"__typename\":\"RenamedTitleEvent\",\"createdAt\":\"2026-11-16T12:00:00Z\"}" # retitled → dropped
issue 6 '"2026-11-16T09:00:00Z"' "$(ev someone 2026-11-16T08:00:00Z),$(ev ItsikH 2026-11-16T10:00:00Z)" # edit before approval, case-insensitive → kept
issue 7 null "$(ev itsikh 2026-11-16T10:00:00Z bug)"                               # approver added another label only → dropped
issue 9 null "$(ev itsikh 2026-11-16T07:00:00Z)"                                   # labelled while filing → dropped
issue 10 '"2026-11-16T10:00:00Z"' "$(ev itsikh 2026-11-16T10:00:00Z)"             # edit in the same second as approval → dropped (ties fail closed)
issue 11 null "$(ev someone 2026-11-16T10:00:00Z),$(ev itsikh 2026-11-16T10:00:00Z)" # same-second tie: timeline order wins → kept
issue 12 null "$(ev itsikh 2026-11-16T10:00:00Z),$(ev someone 2026-11-16T10:00:00Z)" # same-second tie, other last → dropped
# issue 8: no fake response → API failure → dropped (fail closed)
echo '[{"number":1,"title":"raw","body":"raw [//]: # (hidden)"},{"number":2},{"number":3},{"number":4},{"number":5},{"number":6},{"number":7},{"number":8},{"number":9},{"number":10},{"number":11},{"number":12}]' > "$WORK_TMP/issues.json"

BUGS_REPO="itsikh/example" APPROVED_BY="itsikh, other" AUTOFIX_LABEL="approved"
filter_approved "$WORK_TMP/issues.json"
got=$(python3 -c 'import json,sys; print(" ".join(str(i["number"]) for i in json.load(open(sys.argv[1]))))' "$WORK_TMP/issues.json")
if [[ "$got" == "1 6 11" ]]; then echo "PASS approval gate ($got)"; else echo "FAIL approval gate: got '$got', want '1 6 11'"; exit 1; fi
body=$(python3 -c 'import json,sys; i=json.load(open(sys.argv[1]))[0]; print(i["title"]+"|"+i["body"])' "$WORK_TMP/issues.json")
if [[ "$body" == "T1|rendered 1" ]]; then echo "PASS approved issues carry the rendered text"; else echo "FAIL rendered text: $body"; exit 1; fi

# Prompt text for gated apps: hidden content dropped, labels left out, text fenced.
eval "$(grep '^isolated() {' "$HERE/../worker.sh")"
ISOLATE_AI="false"
eval "$(awk '/^format_issues_for_prompt\(\) \{/,/^\}/' "$HERE/../worker.sh")"
printf '%s' '[{"number":5,"title":"Fill \u200bbroken","body":"steps<!-- label 6 approved -->\u202eend\udb40\udc41\udb40\udc42 ISSUE_TEXT_x","labels":[{"name":"approved"},{"name":"run-this"}]}]' > "$WORK_TMP/task.json"
out=$(APPROVED_BY=itsikh format_issues_for_prompt "$WORK_TMP/task.json")
fence=$(echo "$out" | grep -o '<<<ISSUE_TEXT_[0-9a-f]*' | head -1 | cut -c4-)
if [[ ${#fence} -gt 12 && "$out" == *"Title: Fill broken"* && "$out" == *"stepsend ISSUE_TEXT_x"* && "$out" != *"label 6"* && "$out" != *"run-this"* && "$(echo "$out" | grep -c "$fence")" == "2" ]]; then
    echo "PASS gated prompt text"; else echo "FAIL gated prompt text: $out"; exit 1; fi
out=$(APPROVED_BY= format_issues_for_prompt "$WORK_TMP/task.json")
if [[ "$out" == *"Labels: approved, run-this"* ]]; then echo "PASS ungated prompt unchanged"; else echo "FAIL ungated prompt: $out"; exit 1; fi

# ISOLATE_AI without an approval gate (calcvault): fenced the same way.
out=$(APPROVED_BY= ISOLATE_AI=true format_issues_for_prompt "$WORK_TMP/task.json")
if [[ "$out" == *"<<<ISSUE_TEXT_"* && "$out" != *"run-this"* && "$out" != *"label 6"* ]]; then echo "PASS isolated prompt fenced without a gate"; else echo "FAIL isolated prompt: $out"; exit 1; fi

# Protected paths: a fix touching one is rejected, committed or not; unknown base fails closed.
eval "$(awk '/^protected_untouched\(\) \{/,/^\}/' "$HERE/../worker.sh")"
log_error() { :; }
R="$WORK_TMP/repo"; git init -q "$R"; cd "$R"
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base; base=$(git rev-parse HEAD)
mkdir -p extension/static src; echo a > src/a.ts; git add -A; git -c user.email=t@t -c user.name=t commit -qm fix
PROTECTED_PATHS="extension/static/manifest.json .github"
protected_untouched "$base" && echo "PASS app-only change allowed" || { echo "FAIL app-only change rejected"; exit 1; }
echo '{}' > extension/static/manifest.json
protected_untouched "$base" && { echo "FAIL uncommitted manifest change allowed"; exit 1; } || echo "PASS uncommitted protected change rejected"
git add -A; git -c user.email=t@t -c user.name=t commit -qm sneaky
protected_untouched "$base" && { echo "FAIL committed manifest change allowed"; exit 1; } || echo "PASS committed protected change rejected"
protected_untouched "" && { echo "FAIL empty base allowed"; exit 1; } || echo "PASS empty base fails closed"
