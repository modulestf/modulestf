#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for .github/scripts/mtf-facts-pin-bump.sh with gh, curl and sleep stubbed and a
# local bare repository as origin: the release choice and each refusal of pin, the one pull
# request of open, and the CI gate, release re-check and head pinning of merge; then a negative self-check on
# mutated copies of the script, and the shape of the workflow. No network.
# Run: tests/mtf-facts-pin-bump-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
BUMP="$SRC/.github/scripts/mtf-facts-pin-bump.sh" # the self-check swaps in a mutated copy
WF="$SRC/.github/workflows/mtf-facts-pin.yml"
PIN=.agents/skills/terraform-module-pr-review/references/mtf-facts-pin.json
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/mtf-facts-pin-bump-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fails=0
check() { if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
[ -f "$BUMP" ] || { echo "FAIL no $BUMP"; exit 1; }
# No identity is guessed, as on a CI runner.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true

# Stubs. gh answers from files under $STUB and logs every call; curl serves $STUB/assets by
# the last URL segment; sleep only counts.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB/gh.log"
jqf=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && jqf="$a"; prev="$a"; done
out() { if [ -n "$jqf" ]; then jq -r "$jqf" "$1"; else cat "$1"; fi; }
facts=repos/modulestf/facts
case "$1 $2" in
  "api $facts/releases?per_page=100") out "$STUB/releases.json" ;;
  "api $facts/releases/tags/"*) jq -ec --arg t "${2##*/}" '.[] | select(.tag_name == $t)' "$STUB/releases.json" ;;
  "api $facts/commits/"*) cat "$STUB/commit.${2##*/}" ;;
  "api $facts/compare/"*...master) cat "$STUB/status" ;;
  "api $facts/compare/"*) echo "$2" >> "$STUB/descend.log"; cat "$STUB/descend" ;;
  "api repos/o/r/compare/"*) out "$STUB/compare.json" ;;
  "api --paginate") echo "$GH_TOKEN $3" >> "$STUB/runs.log"
    n=$(($(cat "$STUB/polls" 2> /dev/null || echo 0) + 1)); echo "$n" > "$STUB/polls"
    f="$STUB/runs.$n"; [ -f "$f" ] || f="$STUB/runs"; [ -f "$f" ] || exit 1; cat "$f" ;;
  "attestation verify") [ ! -f "$STUB/attest.fail" ] || ! grep -qF -- "$(cat "$STUB/attest.fail")" <<< "$3" || exit 1
    cat "$STUB/subjects.json" ;;
  "pr list") case "$*" in *"--state closed"*) out "$STUB/closed.json" ;; *) out "$STUB/prs.json" ;; esac ;;
  "pr create") echo https://github.com/o/r/pull/7 ;;
  "pr edit") git -C "$STUB/../origin" rev-parse -q --verify refs/heads/bot/mtf-facts-pin > "$STUB/head.at.edit"
    [ ! -f "$STUB/race" ] || git -C "$STUB/../origin" update-ref refs/heads/bot/mtf-facts-pin master ;;
  "pr merge") echo "$GH_TOKEN" >> "$STUB/merge.token"; [ ! -f "$STUB/merge.fail" ] ;;
  *) exit 1 ;;
esac
EOF
cat > "$TMP/bin/curl" << 'EOF'
#!/bin/bash
o=""; u=""; while [ "$#" -gt 0 ]; do case "$1" in -o) o="$2"; shift ;; https://*) u="$1" ;; esac; shift; done
printf '%s\n' "$u" >> "$STUB/curl.log"
cp "$STUB/assets/${u##*/}" "$o"
EOF
printf '#!/bin/sh\necho "$1" >> "$STUB/sleep.log"\n' > "$TMP/bin/sleep"
chmod 755 "$TMP/bin/"*

sha() { if command -v sha256sum > /dev/null; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi; }
rel() { # tag [draft] [prerelease] -> one release object with the expected assets
  jq -nc --arg t "$1" --argjson d "${2:-false}" --argjson p "${3:-false}" '{tag_name: $t, draft: $d, prerelease: $p,
    assets: ([("darwin_amd64", "darwin_arm64", "linux_amd64", "linux_arm64") | {name: "mtf-facts_\($t)_\(.)"}] + [{name: "SHA256SUMS"}])}'
}
C0=2222222222222222222222222222222222222222 # v1.2.0, pinned
C1=1111111111111111111111111111111111111111 # v1.10.0
masterpin() { # version -> commits it as master's pin
  printf '{"schema_version":1,"version":"%s","commit":"%s","platforms":{}}\n' "$1" "$C0" > "$TMP/clone/$PIN"
  git -C "$TMP/clone" add -A
  git -C "$TMP/clone" -c user.name=t -c user.email=t@example.com commit -qm base
  git -C "$TMP/clone" push -q origin HEAD:master
}
assets() { # word -> the v1.10.0 assets, their SHA256SUMS and the attested subjects
  local p
  : > "$STUB/assets/SHA256SUMS"
  for p in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do
    echo "$1 $p" > "$STUB/assets/mtf-facts_v1.10.0_$p"
    echo "$(sha "$STUB/assets/mtf-facts_v1.10.0_$p")  mtf-facts_v1.10.0_$p" >> "$STUB/assets/SHA256SUMS"
  done
  jq -Rn '[{verificationResult: {statement: {subject: [inputs | split("  ") | {name: .[1], digest: {sha256: .[0]}}]}}}]' \
    < "$STUB/assets/SHA256SUMS" > "$STUB/subjects.json"
}
world() { # a fresh clone pinned to v1.2.0, origin, and releases v1.2.0 and v1.10.0
  STUB="$TMP/stub"; export STUB
  rm -rf "$STUB" "$TMP/origin" "$TMP/clone"; mkdir -p "$STUB/assets"
  git init -q --bare -b master "$TMP/origin"
  git clone -q "$TMP/origin" "$TMP/clone" 2> /dev/null
  mkdir -p "$TMP/clone/${PIN%/*}"
  masterpin v1.2.0
  { rel v1.2.0; rel v1.10.0; } | jq -s . > "$STUB/releases.json"
  assets binary
  echo "$C0" > "$STUB/commit.v1.2.0"; echo "$C1" > "$STUB/commit.v1.10.0"
  echo ahead > "$STUB/status"; echo ahead > "$STUB/descend"
  echo '[]' > "$STUB/prs.json"
  echo '[]' > "$STUB/closed.json"
}
run() { # subcommand args -> $RC, $TMP/out (stdout), $TMP/err
  (cd "$TMP/clone" && PATH="$TMP/bin:$PATH" TMPDIR="$TMP" GITHUB_REPOSITORY=o/r GH_TOKEN=read MERGE_TOKEN=write \
    bash "$BUMP" "$@") > "$TMP/out" 2> "$TMP/err"
  RC=$?
}
pinned() { jq -r .version "$TMP/clone/$PIN"; }
kept() { [ "$RC" != 0 ] && [ "$(pinned)" = v1.2.0 ] && [ ! -s "$TMP/out" ]; }

# pin
t_newer() {
  world; run pin
  [ "$RC" = 0 ] && [ "$(cat "$TMP/out")" = version=v1.10.0 ] && [ "$(pinned)" = v1.10.0 ] &&
    jq -e --arg c "$C1" --arg s "$(sha "$STUB/assets/mtf-facts_v1.10.0_linux_arm64")" '.schema_version == 1 and .commit == $c and
      (.platforms | keys) == ["darwin_amd64", "darwin_arm64", "linux_amd64", "linux_arm64"] and
      .platforms.linux_arm64 == {url: "https://github.com/modulestf/facts/releases/download/v1.10.0/mtf-facts_v1.10.0_linux_arm64", sha256: $s}' \
      "$TMP/clone/$PIN" > /dev/null &&
    [ "$(grep -c '^attestation verify .*--repo modulestf/facts --signer-workflow modulestf/facts/.github/workflows/release.yml --source-ref refs/tags/v1.10.0 --source-digest 1\{40\} --deny-self-hosted-runners --format json$' "$STUB/gh.log")" = 4 ] &&
    grep -qx "repos/modulestf/facts/compare/$C0...$C1" "$STUB/descend.log"
}
t_newer; check "pins the newest release, by number, after verifying each asset's attestation" $?
t_not_newer() { # release list
  world; jq -s . <<< "$1" > "$STUB/releases.json"; run pin
  [ "$RC" = 0 ] && [ ! -s "$TMP/out" ] && [ "$(pinned)" = v1.2.0 ] && [ ! -e "$STUB/curl.log" ]
}
t_not_newer "$(rel v1.2.0; rel v1.1.9; rel v0.9.0)"; check "does nothing for an equal or older release" $?
t_highest() {
  world; { rel v1.3.0; rel v1.10.0; rel v1.9.0; rel v1.2.0; } | jq -s . > "$STUB/releases.json"; run pin
  [ "$RC" = 0 ] && [ "$(cat "$TMP/out")" = version=v1.10.0 ]
}
t_highest; check "takes the highest of several newer releases" $?
t_current() { world; masterpin latest; run pin; [ "$RC" = 1 ] && [ ! -s "$TMP/out" ] && grep -q "pinned version 'latest'" "$TMP/err" && [ ! -e "$STUB/gh.log" ]; }
t_current; check "refuses a current pin that is not vX.Y.Z" $?
rejected() { world; run "$@"; [ "$RC" != 0 ] && [ ! -s "$TMP/out" ] && [ ! -e "$STUB/gh.log" ] && ! remote > /dev/null; }
t_args() { rejected open latest && rejected open '' && rejected merge latest 7 "$(printf %040d 0)" &&
  rejected merge v1.10.0 x "$(printf %040d 0)" && rejected merge v1.10.0 7 main; }
remote() { git -C "$TMP/origin" rev-parse -q --verify "refs/heads/bot/mtf-facts-pin"; }
t_args; check "open and merge refuse a bad version, pull request number or commit before any call" $?
t_draft() { t_not_newer "$(rel v1.10.0 true)"; }
t_draft; check "skips a draft" $?
t_pre() { t_not_newer "$(rel v1.10.0 false true)"; }
t_pre; check "skips a prerelease" $?
t_not_newer "$(rel v1.10.0-rc.1; rel v2; rel latest)"; check "skips a tag that is not vX.Y.Z" $?
t_sums() { world; echo tampered >> "$STUB/assets/mtf-facts_v1.10.0_linux_amd64"; run pin; kept && grep -q 'SHA256SUMS' "$TMP/err"; }
t_sums; check "refuses bytes that differ from SHA256SUMS" $?
world; echo "$(printf %064d 0)  other" >> "$STUB/assets/SHA256SUMS"; run pin
check "refuses a SHA256SUMS with a line too many" "$(kept; echo $?)"
t_attest() { world; echo linux_arm64 > "$STUB/attest.fail"; run pin; kept && grep -q 'attestation for mtf-facts_v1.10.0_linux_arm64' "$TMP/err"; }
t_attest; check "refuses an asset with no valid attestation" $?
t_master() { world; echo diverged > "$STUB/status"; run pin; kept && grep -q 'not on the master branch' "$TMP/err"; }
t_master; check "refuses a tag that is not on the facts master branch" $?
t_renamed() { # the attestation names the other platform for this digest, as for a renamed binary
  world
  jq '.[0].verificationResult.statement.subject |= (.[0].name as $a | .[1].name as $b | .[0].name = $b | .[1].name = $a)' \
    "$STUB/subjects.json" > "$STUB/s" && mv "$STUB/s" "$STUB/subjects.json"
  run pin; kept && grep -q 'attestation for mtf-facts_v1.10.0_darwin_a' "$TMP/err"
}
t_renamed; check "refuses a binary attested under another platform's name" $?
t_older_source() { world; echo "$1" > "$STUB/descend"; run pin; kept && grep -q 'does not descend' "$TMP/err"; }
t_behind() { t_older_source behind; }
t_behind; check "refuses a higher version built from an older source" $?
t_older_source diverged; check "refuses a higher version built from a diverged source" $?
t_moved() { world; echo 3333333333333333333333333333333333333333 > "$STUB/commit.v1.2.0"; run pin; kept && grep -q 'no longer the pinned commit' "$TMP/err"; }
t_moved; check "refuses when the pinned tag has moved" $?
world; jq 'del(.commit)' "$TMP/clone/$PIN" > "$STUB/p" && cp "$STUB/p" "$TMP/clone/$PIN"; run pin
check "refuses a pin that records no source commit" "$([ "$RC" = 1 ] && [ ! -s "$TMP/out" ] && grep -q 'no source commit' "$TMP/err"; echo $?)"
world; rm "$STUB/assets/mtf-facts_v1.10.0_darwin_arm64"; run pin
check "a failed download changes nothing" "$(kept; echo $?)"

# open
remote() { git -C "$TMP/origin" rev-parse -q --verify "refs/heads/bot/mtf-facts-pin"; }
bumped() { world; run pin; }
field() { sed -n "s/^$1=//p" "$TMP/out"; }
t_open() {
  bumped; run open v1.10.0
  [ "$RC" = 0 ] && [ "$(field pr)" = 7 ] && [ "$(field sha)" = "$(remote)" ] &&
    [ "$(git -C "$TMP/origin" log -1 --format='%s|%ae|%ce' bot/mtf-facts-pin)" = \
      'fix(pr-review): Pin mtf-facts v1.10.0|github-actions[bot]@users.noreply.github.com|github-actions[bot]@users.noreply.github.com' ] &&
    [ "$(git -C "$TMP/origin" diff --name-only master bot/mtf-facts-pin)" = "$PIN" ] &&
    grep -qF 'pr create --base master --head bot/mtf-facts-pin --title fix(pr-review): Pin mtf-facts v1.10.0' "$STUB/gh.log"
}
t_open; check "open pushes one commit with the pin alone and creates the pull request" $?
existing() { # author email of the commit already on the bump branch, committer email
  bumped
  cp "$TMP/clone/$PIN" "$TMP/new-pin"
  git -C "$TMP/clone" checkout -q -- "$PIN"
  git -C "$TMP/clone" checkout -q -b old
  GIT_AUTHOR_EMAIL="$1" GIT_AUTHOR_NAME=a GIT_COMMITTER_EMAIL="$2" GIT_COMMITTER_NAME=c \
    git -C "$TMP/clone" commit -q --allow-empty -m old
  git -C "$TMP/clone" push -q origin old:refs/heads/bot/mtf-facts-pin
  git -C "$TMP/clone" checkout -q master
  cp "$TMP/new-pin" "$TMP/clone/$PIN"
  echo '[{"number":5,"isCrossRepository":false}]' > "$STUB/prs.json"
  jq -n --arg a "$1" --arg c "$2" '{commits: [{commit: {author: {email: $a}, committer: {email: $c}}}]}' > "$STUB/compare.json"
  OLD="$(remote)"
}
B='github-actions[bot]@users.noreply.github.com'
existing "$B" "$B"; run open v1.10.0
check "open updates its own open pull request and creates no second one" "$([ "$RC" = 0 ] && [ "$(field pr)" = 5 ] &&
  [ "$(remote)" != "$OLD" ] && grep -q '^pr edit 5 ' "$STUB/gh.log" && ! grep -q '^pr create' "$STUB/gh.log"; echo $?)"
t_edit_first() { existing "$B" "$B"; run open v1.10.0; [ "$(cat "$STUB/head.at.edit")" = "$OLD" ]; }
t_edit_first; check "open edits the pull request before it pushes" $?
t_lease() { existing "$B" "$B"; touch "$STUB/race"; run open v1.10.0
  [ "$RC" != 0 ] && [ ! -s "$TMP/out" ] && [ "$(remote)" = "$(git -C "$TMP/origin" rev-parse master)" ]; }
t_lease; check "open does not overwrite a branch that moved after it was read" $?
untouched() { [ "$RC" = 0 ] && [ ! -s "$TMP/out" ] && [ "$(remote)" = "$OLD" ] && ! grep -qE '^pr (create|edit)' "$STUB/gh.log"; }
t_person() { existing person@example.com person@example.com; run open v1.10.0; untouched; }
t_person; check "open leaves a branch with a person's commit alone, with no pr or sha" $?
t_no_pr() { existing person@example.com person@example.com; echo '[]' > "$STUB/prs.json"; run open v1.10.0; untouched; }
t_no_pr; check "open never replaces a person's commit on a branch with no pull request" $?
t_committer() { existing "$B" person@example.com; run open v1.10.0; untouched; }
t_committer; check "a person's rebase of the bot commit counts as a person's commit" $?
t_fork() {
  bumped; echo '[{"number":5,"isCrossRepository":true}]' > "$STUB/prs.json"; run open v1.10.0
  [ "$RC" = 0 ] && [ "$(field pr)" = 7 ]
}
t_fork; check "a fork's pull request with the same branch name is not taken as ours" $?
closed() { bumped; jq -n --arg t "$1" --argjson f "$2" '[{title: $t, isCrossRepository: $f}]' > "$STUB/closed.json"; run open v1.10.0; }
t_closed() { closed 'fix(pr-review): Pin mtf-facts v1.10.0' false; [ "$RC" = 0 ] && [ ! -s "$TMP/out" ] && ! remote > /dev/null && ! grep -q '^pr create' "$STUB/gh.log"; }
t_closed; check "open does not reopen a version whose pull request was closed or merged" $?
closed 'fix(pr-review): Pin mtf-facts v1.9.0' false; check "a closed pull request of another version does not hold this one back" "$([ "$(field pr)" = 7 ]; echo $?)"
closed 'fix(pr-review): Pin mtf-facts v1.10.0' true; check "a fork's closed pull request holds nothing back" "$([ "$(field pr)" = 7 ]; echo $?)"

# merge
# Workflow runs: path:event:status[:conclusion[:id]], paths shortened to the workflow name.
runs() {
  printf '%s\n' "$@" | jq -Rn '{workflow_runs: [inputs | select(. != "") | split(":") |
    {path: ".github/workflows/\(.[0]).yml", event: .[1], status: .[2], conclusion: (.[3] // null), id: ((.[4] // "1") | tonumber)}]}'
}
T=test:pull_request:completed:success
LR=ladder-live:pull_request:completed:success
LP=ladder-live:push:completed:success
L=pr-title-lint:pull_request:completed:success
green() { runs "$T" "$LR" "$LP" "$L" > "$STUB/runs"; }
opened() { bumped; run open v1.10.0; H="$(field sha)"; : > "$STUB/gh.log"; }
merge() { run merge v1.10.0 7 "$H"; }
merged() { [ "$RC" = 0 ] && grep -qx "pr merge 7 --squash --match-head-commit $H --subject fix(pr-review): Pin mtf-facts v1.10.0 (#7)" "$STUB/gh.log"; }
unmerged() { [ "$RC" = 1 ] && ! grep -q '^pr merge' "$STUB/gh.log"; }
gate() { opened; runs "$@" > "$STUB/runs"; merge; }
t_green() {
  opened; green; merge
  merged && [ "$(cat "$STUB/merge.token")" = write ] && grep -q "^read repos/o/r/actions/runs?head_sha=$H&" "$STUB/runs.log" &&
    [ "$(grep -c '^attestation verify' "$STUB/gh.log")" = 4 ]
}
t_green; check "verifies the release again and merges the pushed commit, with the merge token and no --auto" $?
incomplete() { gate "$@"; unmerged && grep -q 'did not finish' "$TMP/err" && [ "$(cat "$STUB/polls")" = 90 ]; }
t_one_linux() { incomplete "$T" "$LR"; }
t_one_linux; check "test and one linux run are not enough" $?
t_no_pr_ladder() { incomplete "$T" "$LP" "$L"; }
t_no_pr_ladder; check "the ladder run of the pull request is required" $?
incomplete "$LR" "$LP" "$L"; check "the test run is required" $?
incomplete "$T" "$LR" "$LP"; check "the title lint run is required" $?
t_pr_unfinished() { incomplete "$T" "$LR" "$LP" "$L" other:push:in_progress; }
t_pr_unfinished; check "an unfinished run of another workflow holds the merge" $?
t_skipped_req() { gate "$T" "$LR" ladder-live:push:completed:skipped "$L"; unmerged; }
t_skipped_req; check "a skipped required run is not success" $?
t_red() { gate "$T" "$LR" ladder-live:push:completed:failure "$L"; unmerged && grep -q 'a workflow failed' "$TMP/err"; }
t_red; check "a failed run merges nothing" $?
gate "$T" "$LR" "$LP" "$L" other:push:completed:startup_failure
check "a run of another workflow that did not start merges nothing" "$(unmerged; echo $?)"
t_latest() { gate "$T" "$LR" "$LP" pr-title-lint:pull_request:completed:cancelled:1 pr-title-lint:pull_request:completed:success:2; merged; }
t_latest; check "a cancelled title run beside a later success does not hold the merge" $?
t_earlier_failed() { gate "$T" "$LR" "$LP" pr-title-lint:pull_request:completed:failure:1 pr-title-lint:pull_request:completed:success:2; unmerged; }
t_earlier_failed; check "an earlier failed run is not excused by a later success" $?
gate "$T" "$LR" "$LP" pr-title-lint:pull_request:completed:success:1 pr-title-lint:pull_request:completed:cancelled:2
check "a cancelled latest run merges nothing" "$(unmerged; echo $?)"
t_superseded_running() { incomplete "$T" "$LR" "$LP" pr-title-lint:pull_request:in_progress::1 pr-title-lint:pull_request:completed:success:2; }
t_superseded_running; check "a superseded run still running holds the merge" $?
gate "$T" "$LR" "$LP" pr-title-lint:pull_request:completed:success:1 pr-title-lint:pull_request:completed:failure:2
check "a later failed run outweighs an earlier success" "$(unmerged; echo $?)"
opened; merge; check "workflow runs that cannot be read merge nothing" "$(unmerged; echo $?)"
opened; runs "" > "$STUB/runs.1"; runs "$T" "$LR" > "$STUB/runs.2"; green; merge
check "waits while CI has not started or is incomplete" "$(merged && [ "$(cat "$STUB/polls")" -ge 3 ]; echo $?)"
opened; green; touch "$STUB/merge.fail"; merge
check "a merge GitHub refuses fails, with one attempt" "$([ "$RC" = 1 ] && [ "$(grep -c '^pr merge' "$STUB/gh.log")" = 1 ] && grep -q 'could not merge' "$TMP/err"; echo $?)"
t_recheck() { # CI turns red while the release is verified again
  opened; green; cp "$STUB/runs" "$STUB/runs.1"; runs "$T" "$LR" "$LP" pr-title-lint:pull_request:completed:failure > "$STUB/runs"
  merge; unmerged && grep -q 'a workflow failed' "$TMP/err"
}
t_recheck; check "the runs are read again after the release is verified" $?
# The release or master changes after the pull request opened.
later() { opened; green; eval "$1"; merge; unmerged && grep -qF -- "$2" "$TMP/err"; }
t_withdrawn() { later 'jq "(.[] | select(.tag_name == \"v1.10.0\") | .draft) = true" "$STUB/releases.json" > "$STUB/r" && mv "$STUB/r" "$STUB/releases.json"' 'is a draft'; }
t_withdrawn; check "a release turned into a draft is not merged" $?
later 'echo "[]" > "$STUB/releases.json"' 'cannot read the release'; check "a deleted release is not merged" $?
t_retagged() { later 'echo 4444444444444444444444444444444444444444 > "$STUB/commit.v1.10.0"' 'no longer matches'; }
t_retagged; check "a release whose tag moved is not merged" $?
t_replaced() { later 'assets other' 'no longer matches'; }
t_replaced; check "a release whose assets were replaced is not merged" $?
t_master_newer() { later 'git -C "$TMP/clone" checkout -q master; masterpin v1.11.0; echo "$C0" > "$STUB/commit.v1.11.0"' 'is not newer'; }
t_master_newer; check "a bump below the pin master has meanwhile is not merged" $?

# Negative self-check: each weakened copy must fail the test of the guard it loses.
mutate() { # label, perl substitution, test
  local keep="$BUMP" before="$fails" s
  cp "$BUMP" "$TMP/mutant.sh"; perl -0pi -e "$2" "$TMP/mutant.sh"
  if cmp -s "$TMP/mutant.sh" "$BUMP"; then check "self-check: $1 (the mutation changed nothing)" 1; return; fi
  BUMP="$TMP/mutant.sh"; ( "$3" ) > /dev/null 2>&1; s=$?; BUMP="$keep"; fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
t_older() { t_not_newer "$(rel v1.1.9)"; }
mutate "a downgrade allowed" 's/\| select\(\(\.tag_name \| v\) > \(\$cur \| v\)\)\]/]/' t_older
mutate "drafts taken" 's/\.draft == false and \.prerelease == false\)$/.prerelease == false)/m; s/jq -e \x27\.draft == false and /jq -e \x27/' t_withdrawn
mutate "prereleases taken" 's/select\(\.draft == false and \.prerelease == false\)/select(.draft == false)/; s/ and \.prerelease == false\x27/\x27/' t_pre
mutate "the SHA256SUMS comparison dropped" 's/die "\$version: SHA256SUMS does not equal[^"]*"/true/' t_sums
mutate "the attestation failure ignored" 's/die "\$version: no valid provenance[^"]*"/true/' t_attest
mutate "the filename not bound to the attestation" 's/\.name == \$n and //' t_renamed
mutate "the master check dropped" 's/contains "\$commit" master[^\n]*/true/' t_master
mutate "an older source allowed" 's/contains "\$pinned" "\$commit"[^\n]*/true/' t_behind
mutate "a moved pinned tag allowed" 's/die "the tag \$current is no longer the pinned commit"/true/' t_moved
mutate "a person's commit overwritten" 's/\[ "\$foreign" != 0 \]/false/' t_person
mutate "ownership checked only with a pull request" 's/if \[ -n "\$old" \]; then/if [ -n "\$old" ] \&\& [ "\$(gh pr list --head x --state open --json number --jq length)" != 0 ]; then/' t_no_pr
mutate "the committer not checked" 's/ or \.commit\.committer\.email != \$e//' t_committer
mutate "a fork's pull request taken" 's/select\(\.isCrossRepository \| not\)\]\[0\]/.][0]/' t_fork
mutate "a closed bump reopened" 's/\[ "\$closed" != 0 \]/false/' t_closed
mutate "a failed run ignored" 's/then "red"/then "green"/' t_red
mutate "unfinished runs ignored" 's/all\(\$all\[\]; \.status == "completed"\) and/true and/' t_pr_unfinished
mutate "the required runs dropped" 's/any\(\$last\[\]; \[\.path, \.event\] == \$n and \.conclusion == "success"\)/true/' t_one_linux
mutate "the event not required" 's/\[\.path, \.event\] == \$n/.path == \$n[0]/' t_no_pr_ladder
mutate "a superseded cancelled run counted" 's/\[\$all \| group_by\(\[\.path, \.event\]\)\[\] \| max_by\(\.id\)\] as \$last/\$all as \$last/' t_latest
mutate "no re-read after the verification" 's/(pull request #\$pr"\n)  wait_green "\$head" "\$pr"\n/$1/' t_recheck
mutate "no release verification before the merge" 's/  verify "\$version" "\$TMPD\/base\.json"[^\n]*\n  cmp -s[^\n]*\n//' t_replaced
mutate "the verified pin not compared" 's/  cmp -s "\$TMPD\/again\.json"[^\n]*\n//' t_retagged
mutate "the pin of the head compared with itself" 's/git show "FETCH_HEAD:\$PIN"/git show "\$head^:\$PIN"/' t_master_newer
mutate "the head not pinned" 's/ --match-head-commit "\$head"//' t_green
mutate "auto-merge used" 's/--squash --match/--auto --squash --match/' t_green

mutate "the lowest newer release taken" 's/max_by\(\.tag_name \| v\)/min_by(.tag_name | v)/' t_highest
mutate "the current pin not checked" 's/is_version "\$current" \|\| die[^\n]*\n  releases/releases/' t_current
mutate "the arguments not checked" 's/\[\[ \$pr =~[^\n]*\n//; s/  is_version "\$version" \|\| die[^\n]*\n//g' t_args
mutate "a plain force push" 's/--force-with-lease=refs\/heads\/\$BRANCH:\$old/--force/' t_lease
mutate "the pull request edited after the push" 's/(  \[ -z "\$pr" \] \|\| gh pr edit[^\n]*\n)(  git push[^\n]*\n)/$2$1/' t_edit_first
mutate "an earlier failed run excused" 's/ or any\(\$all\[\]; bad and \.conclusion != "cancelled"\)//' t_earlier_failed
mutate "a superseded run still running ignored" 's/elif all\(\$all\[\];/elif all(\$last[];/' t_superseded_running

# The workflow: pinned actions, nothing at the top level, the secret only in its environment.
check "the workflow pins every action by SHA, grants nothing by default and uses release-automation" "$(
  [ "$(grep -c 'uses:' "$WF")" = "$(grep -cE 'uses: [^@]+@[0-9a-f]{40} # v' "$WF")" ] &&
    grep -qx 'permissions: {}' "$WF" && grep -qx '    environment: release-automation' "$WF" &&
    ! grep -E 'secrets\.' "$WF" | grep -qv 'secrets\.RELEASE_TOKEN'; echo $?)"
# A renamed workflow would leave the gate waiting forever; a pin change must start each one.
check "every required run names a workflow of this repository that a pin change starts" "$(
  ok=0
  for f in test ladder-live pr-title-lint; do
    grep -qF "\".github/workflows/$f.yml\"" "$BUMP" && grep -q '^  pull_request:' "$SRC/.github/workflows/$f.yml" || ok=1
  done
  [ "$(grep -c 'references/mtf-facts-\*' "$SRC/.github/workflows/ladder-live.yml")" = 2 ] || ok=1
  echo $ok)"
check "the shipped pin records its source commit" "$(jq -e '.commit | test("^[0-9a-f]{40}$")' "$SRC/$PIN" > /dev/null; echo $?)"

if [ "$fails" = 0 ]; then echo "all mtf-facts-pin-bump checks passed"; else echo "$fails mtf-facts-pin-bump check(s) FAILED"; exit 1; fi
