#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for .github/scripts/mtf-facts-pin-bump.sh with gh and curl stubbed and a local
# bare repository as origin: the release choice and each refusal of its checks, the one pull
# request and its branch, the rebuild, and the CI gate, release re-check and head pinning of
# the merge; then a negative self-check on mutated copies of the script, and the shape of the
# workflow. No network.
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

# Stubs. gh answers from files under $STUB and logs every call with its token; curl serves
# $STUB/assets by the last URL segment, and moves origin's master to $STUB/move if present.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" << 'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB/gh.log"
jqf=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && jqf="$a"; prev="$a"; done
out() { if [ -n "$jqf" ]; then jq -r "$jqf" "$1"; else cat "$1"; fi; }
facts=repos/modulestf/facts
case "$1 $2" in
  "api $facts/releases?per_page=100") f="$STUB/list.json"; [ -f "$f" ] || f="$STUB/releases.json"; out "$f" ;;
  "api $facts/releases/tags/"*) jq -ec --arg t "${2##*/}" '.[] | select(.tag_name == $t)' "$STUB/releases.json" ;;
  "api $facts/commits/"*) cat "$STUB/commit.${2##*/}" ;;
  "api $facts/compare/"*...heads/master) cat "$STUB/status" ;;
  "api $facts/compare/"*) echo "$2" >> "$STUB/descend.log"; cat "$STUB/descend" ;;
  "api repos/o/r/pulls?head=o:bot/mtf-facts-pin&state=all&per_page=100") echo "$GH_TOKEN" >> "$STUB/list.token"; cat "$STUB/pulls.json" ;;
  "api --paginate") echo "$GH_TOKEN $3" >> "$STUB/runs.log"; cat "$STUB/runs" ;;
  "attestation verify") [ ! -f "$STUB/attest.fail" ] || ! grep -qF -- "$(cat "$STUB/attest.fail")" <<< "$3" || exit 1
    cat "$STUB/subjects.json" ;;
  "pr create") echo "$GH_TOKEN" >> "$STUB/write.token"; echo https://github.com/o/r/pull/7 ;;
  "pr edit") echo "$GH_TOKEN" >> "$STUB/write.token" ;;
  "pr merge") echo "$GH_TOKEN" >> "$STUB/write.token"; [ ! -f "$STUB/merge.fail" ] ;;
  *) exit 1 ;;
esac
EOF
# git runs the real one; with $STUB/race, the branch moves just before a push.
cat > "$TMP/bin/git" << EOF
#!/bin/bash
[ "\${1-}" != push ] || [ ! -f "\$STUB/race" ] || $(command -v git) -C "\$STUB/../origin" update-ref refs/heads/bot/mtf-facts-pin master
exec $(command -v git) "\$@"
EOF
cat > "$TMP/bin/curl" << 'EOF'
#!/bin/bash
o=""; u=""; while [ "$#" -gt 0 ]; do case "$1" in -o) o="$2"; shift ;; https://*) u="$1" ;; esac; shift; done
printf '%s\n' "$u" >> "$STUB/curl.log"
[ ! -f "$STUB/move" ] || git -C "$STUB/../origin" update-ref refs/heads/master "$(cat "$STUB/move")"
cp "$STUB/assets/${u##*/}" "$o"
EOF
chmod 755 "$TMP/bin/"*

sha() { if command -v sha256sum > /dev/null; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi; }
rel() { # tag [draft] [prerelease] -> one release object
  jq -nc --arg t "$1" --argjson d "${2:-false}" --argjson p "${3:-false}" '{tag_name: $t, draft: $d, prerelease: $p}'
}
releases() { jq -s . > "$STUB/releases.json"; }
C0=2222222222222222222222222222222222222222 # v1.2.0, pinned
C1=1111111111111111111111111111111111111111 # v1.10.0 and later
G() { git -C "$TMP/clone" "$@"; }
T() { G -c user.name=t -c user.email=t@example.com "$@"; }
commitpush() { T commit -qm "$1" && G push -q origin HEAD:master; }
masterpin() { # version -> commits it as master's pin
  printf '{"schema_version":1,"version":"%s","commit":"%s","platforms":{}}\n' "$1" "$C0" > "$TMP/clone/$PIN"
  G add -A && commitpush base
}
advance() { G checkout -q master; echo more >> "$TMP/clone/other"; G add other; commitpush "${1:-other}"; }
assets() { # version word -> its assets, their SHA256SUMS and the attested subjects
  local p
  : > "$STUB/assets/SHA256SUMS"
  for p in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do
    echo "$2 $1 $p" > "$STUB/assets/mtf-facts_${1}_$p"
    echo "$(sha "$STUB/assets/mtf-facts_${1}_$p")  mtf-facts_${1}_$p" >> "$STUB/assets/SHA256SUMS"
  done
  jq -Rn '[{verificationResult: {statement: {subject: [inputs | split("  ") | {name: .[1], digest: {sha256: .[0]}}]}}}]' \
    < "$STUB/assets/SHA256SUMS" > "$STUB/subjects.json"
}
world() { # a fresh clone pinned to v1.2.0, origin, releases v1.2.0 and v1.10.0, no branch or pull request
  STUB="$TMP/stub"; export STUB
  rm -rf "$STUB" "$TMP/origin" "$TMP/clone"; mkdir -p "$STUB/assets"
  git init -q --bare -b master "$TMP/origin"
  git clone -q "$TMP/origin" "$TMP/clone" 2> /dev/null
  mkdir -p "$TMP/clone/${PIN%/*}"
  masterpin v1.2.0
  { rel v1.2.0; rel v1.10.0; } | releases
  assets v1.10.0 binary
  echo "$C0" > "$STUB/commit.v1.2.0"; echo "$C1" > "$STUB/commit.v1.10.0"
  echo ahead > "$STUB/status"; echo ahead > "$STUB/descend"
  echo '[]' > "$STUB/pulls.json"
}
run() { # one run from a checkout of master -> $RC, $TMP/out (stdout), $TMP/err
  G checkout -q master
  : > "$STUB/gh.log"; rm -f "$STUB/curl.log" "$STUB/write.token" "$STUB/list.token"
  (cd "$TMP/clone" && PATH="$TMP/bin:$PATH" TMPDIR="$TMP" GITHUB_REPOSITORY=o/r GH_TOKEN=read WRITE_TOKEN=write \
    bash "$BUMP") > "$TMP/out" 2> "$TMP/err"
  RC=$?
}
remote() { git -C "$TMP/origin" rev-parse -q --verify "refs/heads/${1:-bot/mtf-facts-pin}"; }
says() { grep -qF -- "$1" "$TMP/out"; }
called() { grep -qE "^pr $1" "$STUB/gh.log"; }
pull() { # number state sha title [base] -> added to the pull requests of the bump branch
  jq --argjson n "$1" --arg s "$2" --arg h "$3" --arg t "$4" --arg b "${5:-master}" \
    '. + [{number: $n, state: $s, title: $t, head: {sha: $h}, base: {ref: $b}}]' "$STUB/pulls.json" > "$STUB/p" && mv "$STUB/p" "$STUB/pulls.json"
}
V='fix(pr-review): Pin mtf-facts v1.10.0'
quiet() { ! called '(create|edit|merge)'; } # no write to any pull request
kept() { [ "$RC" != 0 ] && ! remote > /dev/null && quiet; }
pin_on() { git -C "$TMP/origin" show "bot/mtf-facts-pin:$PIN"; }

# The release choice and its checks.
t_open() {
  world; run
  [ "$RC" = 0 ] && says 'pushed v1.10.0 to pull request #7' && called create && ! called merge &&
    [ "$(git -C "$TMP/origin" log -1 --format='%s|%ae|%ce' bot/mtf-facts-pin)" = \
      'fix(pr-review): Pin mtf-facts v1.10.0|github-actions[bot]@users.noreply.github.com|github-actions[bot]@users.noreply.github.com' ] &&
    [ "$(git -C "$TMP/origin" diff --name-only master bot/mtf-facts-pin)" = "$PIN" ] &&
    [ "$(remote bot/mtf-facts-pin^)" = "$(remote master)" ] && [ "$(cat "$STUB/write.token")" = write ] &&
    pin_on | jq -e --arg c "$C1" --arg s "$(sha "$STUB/assets/mtf-facts_v1.10.0_linux_arm64")" '.schema_version == 1 and .commit == $c and
      .version == "v1.10.0" and (.platforms | keys) == ["darwin_amd64", "darwin_arm64", "linux_amd64", "linux_arm64"] and
      .platforms.linux_arm64 == {url: "https://github.com/modulestf/facts/releases/download/v1.10.0/mtf-facts_v1.10.0_linux_arm64", sha256: $s}' > /dev/null &&
    [ "$(grep -c '^attestation verify .*--repo modulestf/facts --signer-workflow modulestf/facts/.github/workflows/release.yml --source-ref refs/tags/v1.10.0 --source-digest 1\{40\} --deny-self-hosted-runners --format json$' "$STUB/gh.log")" = 4 ] &&
    grep -qx "repos/modulestf/facts/compare/$C0...$C1" "$STUB/descend.log"
}
t_open; check "opens one pull request with the pin alone, on master, after verifying each asset" $?
t_not_newer() { world; releases <<< "$1"; run; [ "$RC" = 0 ] && says 'no release newer than v1.2.0' && ! remote > /dev/null && [ ! -e "$STUB/curl.log" ]; }
t_older() { t_not_newer "$(rel v1.2.0; rel v1.1.9)"; }
t_older; check "does nothing for an equal or older release" $?
t_draft() { t_not_newer "$(rel v1.10.0 true)"; }
t_draft; check "skips a draft" $?
t_pre() { t_not_newer "$(rel v1.10.0 false true)"; }
t_pre; check "skips a prerelease" $?
t_not_newer "$(rel v1.10.0-rc.1; rel v2; rel latest)"; check "skips a tag that is not vX.Y.Z" $?
t_highest() { world; { rel v1.3.0; rel v1.10.0; rel v1.9.0; } | releases; run; [ "$RC" = 0 ] && says 'pushed v1.10.0'; }
t_highest; check "takes the highest of several newer releases" $?
t_current() { world; masterpin latest; run; [ "$RC" = 1 ] && grep -q "pinned version 'latest'" "$TMP/err" && [ ! -s "$STUB/gh.log" ]; }
t_current; check "refuses a current pin that is not vX.Y.Z" $?
t_sums() { world; echo tampered >> "$STUB/assets/mtf-facts_v1.10.0_linux_amd64"; run; kept && grep -q 'SHA256SUMS' "$TMP/err"; }
t_sums; check "refuses bytes that differ from SHA256SUMS" $?
world; echo "$(printf %064d 0)  other" >> "$STUB/assets/SHA256SUMS"; run
check "refuses a SHA256SUMS with a line too many" "$(kept; echo $?)"
t_attest() { world; echo linux_arm64 > "$STUB/attest.fail"; run; kept && grep -q 'attestation for mtf-facts_v1.10.0_linux_arm64' "$TMP/err"; }
t_attest; check "refuses an asset with no valid attestation" $?
t_renamed() { # the attestation names another platform for this digest, as for a renamed binary
  world
  jq '.[0].verificationResult.statement.subject |= (.[0].name as $a | .[1].name as $b | .[0].name = $b | .[1].name = $a)' \
    "$STUB/subjects.json" > "$STUB/s" && mv "$STUB/s" "$STUB/subjects.json"
  run; kept && grep -q 'attestation for mtf-facts_v1.10.0_darwin_a' "$TMP/err"
}
t_renamed; check "refuses a binary attested under another platform's name" $?
t_master() { world; echo diverged > "$STUB/status"; run; kept && grep -q 'not on the master branch' "$TMP/err"; }
t_master; check "refuses a tag that is not on the facts master branch" $?
t_older_source() { world; echo "${1:-behind}" > "$STUB/descend"; run; kept && grep -q 'does not descend' "$TMP/err"; }
t_older_source behind; check "refuses a higher version built from an older source" $?
t_older_source diverged; check "refuses a higher version built from a diverged source" $?
t_moved_tag() { world; echo 3333333333333333333333333333333333333333 > "$STUB/commit.v1.2.0"; run; kept && grep -q 'no longer the pinned commit' "$TMP/err"; }
t_moved_tag; check "refuses when the pinned tag has moved" $?
world; jq 'del(.commit)' "$TMP/clone/$PIN" > "$STUB/p"; cp "$STUB/p" "$TMP/clone/$PIN"; G add -A; commitpush nocommit; run
check "refuses a pin that records no source commit" "$(kept && grep -q 'no source commit' "$TMP/err"; echo $?)"
world; rm "$STUB/assets/mtf-facts_v1.10.0_darwin_arm64"; run
check "a failed download pushes nothing" "$(kept; echo $?)"

# A closed or merged pull request of the version.
closed() { world; pull 4 closed "$C0" "$1" "${2:-master}"; run; }
t_closed() { closed "$V"; [ "$RC" = 0 ] && says 'already closed or merged' && ! remote > /dev/null && quiet; }
t_closed; check "does not reopen a version whose pull request was closed or merged" $?
closed 'fix(pr-review): Pin mtf-facts v1.9.0'; check "a closed pull request of another version does not hold this one back" "$(called create; echo $?)"
closed "$V" other; check "a closed pull request against another branch does not hold it back" "$(called create; echo $?)"

# Workflow runs of the bump commit: name:event:status[:conclusion[:id]].
runs() {
  printf '%s\n' "$@" | jq -Rn --arg base "$M" '{workflow_runs: [inputs | select(. != "") | split(":") |
    {path: ".github/workflows/\(.[0]).yml", event: .[1], status: .[2], conclusion: (.[3] // null), id: ((.[4] // "1") | tonumber),
     head_branch: "bot/mtf-facts-pin", head_repository: {full_name: "o/r"},
     pull_requests: [{number: 7, base: {ref: "master", sha: $base}}]}]}' > "$STUB/runs"
}
edit_runs() { jq "$1" "$STUB/runs" > "$STUB/r" && mv "$STUB/r" "$STUB/runs"; }
TS=test:pull_request:completed:success
LR=ladder-live:pull_request:completed:success
LP=ladder-live:push:completed:success
L=pr-title-lint:pull_request:completed:success
opened() { # pull request #7 open on current master, CI green
  world; run; H="$(remote)"; M="$(remote master)"
  pull 7 open "$H" "$V"
  runs "$TS" "$LR" "$LP" "$L"
}

# Rebuild.
rebuilt() { [ "$RC" = 0 ] && says "pushed $1 to pull request #7" && [ "$(remote)" != "$H" ] && ! called merge &&
  [ "$(remote bot/mtf-facts-pin^)" = "$(remote master)" ] && [ "$(pin_on | jq -r .version)" = "$1" ]; }
t_rebase() { opened; advance; run; rebuilt v1.10.0 && called 'edit 7 ' && ! called create; }
t_rebase; check "rebuilds on a moved master and edits the pull request" $?
t_newer_came() {
  opened; { rel v1.2.0; rel v1.10.0; rel v1.11.0; } | releases; assets v1.11.0 binary; echo "$C1" > "$STUB/commit.v1.11.0"
  run; rebuilt v1.11.0 && called 'edit 7 --title fix.pr-review.: Pin mtf-facts v1.11.0'
}
t_newer_came; check "rebuilds for a release that came after the pull request" $?
t_current_branch() { opened; echo '[]' > "$STUB/pulls.json"; run
  [ "$RC" = 0 ] && says 'opened pull request #7 for the current' && called create && ! called '(edit|merge)' && [ "$(remote)" = "$H" ] && [ ! -e "$STUB/curl.log" ]; }
t_current_branch; check "opens the pull request for a current branch without rebuilding it" $?
opened; echo '[]' > "$STUB/pulls.json"; advance; run
check "opens the pull request again after rebuilding a branch that has none" "$(rebuilt v1.10.0 && called create && ! called edit; echo $?)"
t_lease() { opened; advance; touch "$STUB/race"; run; [ "$RC" != 0 ] && [ "$(remote)" = "$(remote master)" ] && quiet; }
t_lease; check "does not overwrite a branch that moved after it was read" $?

# A branch that is not one commit of the job changing only the pin file.
foreign() { # label, commands that change the branch from the job's commit
  opened; G checkout -q -B edit "$H"; eval "$2"; G push -qf origin HEAD:refs/heads/bot/mtf-facts-pin; H="$(remote)"; advance; run
  [ "$RC" = 0 ] && says 'is not one commit of this job' && [ "$(remote)" = "$H" ] && quiet
}
t_extra_commit() { foreign x 'echo "x" >> "$TMP/clone/$PIN"; G add -A; T commit -qm "fix(pr-review): Pin mtf-facts v1.10.0"'; }
t_extra_commit; check "leaves a branch with a second commit alone" $?
t_other_file() { foreign x 'echo x > "$TMP/clone/extra"; G add extra; T commit -q --amend --no-edit'; }
t_other_file; check "leaves a commit that changes another file alone" $?
t_subject() { foreign x 'T commit -q --amend -m "chore: something else"'; }
t_subject; check "leaves a commit with another subject alone" $?
t_parent() { foreign x 'G checkout -q --orphan lone; T commit -qm lone; echo y >> "$TMP/clone/$PIN"; G add -A; T commit -qm "fix(pr-review): Pin mtf-facts v1.10.0"'; }
t_parent; check "leaves a commit whose parent is not on master alone" $?

# Merge.
merged() { [ "$RC" = 0 ] && says 'merged pull request #7' &&
  grep -qx "pr merge 7 --squash --match-head-commit $H --subject fix(pr-review): Pin mtf-facts v1.10.0 (#7)" "$STUB/gh.log"; }
t_green() {
  opened; run
  merged && [ "$(cat "$STUB/write.token")" = write ] && grep -q "^read repos/o/r/actions/runs?head_sha=$H&" "$STUB/runs.log" &&
    [ "$(grep -c '^attestation verify' "$STUB/gh.log")" = 4 ] && [ "$(remote)" = "$H" ]
}
t_green; check "verifies the release again and merges the pull request's commit once, with no --auto" $?
waits() { [ "$RC" = 0 ] && says 'has not succeeded yet' && quiet; }
failed() { [ "$RC" = 0 ] && says 'a workflow failed' && quiet; }
with() { opened; runs "$@"; run; }
t_no_title() { with "$TS" "$LR"; waits; }
t_no_pr_ladder() { with "$TS" "$LP" "$L"; waits; }
t_no_pr_ladder; check "the ladder run of the pull request is required, a push run is no substitute" $?
with "$LR" "$LP" "$L"; check "the test run is required" "$(waits; echo $?)"
t_no_title; check "the title lint run is required" $?
with "$TS" "$LR" "$L"; check "no push run is needed" "$(merged; echo $?)"
with ""; check "waits while CI has not started" "$(waits; echo $?)"
t_unfinished() { with "$TS" "$LR" "$LP" "$L" other:push:in_progress; waits; }
t_unfinished; check "an unfinished run of another workflow holds the merge" $?
t_skipped() { with "$TS" ladder-live:pull_request:completed:skipped "$L"; waits; }
t_skipped; check "a skipped required run is not success" $?
t_red() { with "$TS" "$LR" ladder-live:push:completed:failure "$L"; failed; }
t_red; check "a failed run merges nothing" $?
with "$TS" "$LR" "$LP" "$L" other:push:completed:startup_failure
check "a run of another workflow that did not start merges nothing" "$(failed; echo $?)"
t_latest() { with "$TS" "$LR" "$LP" pr-title-lint:pull_request:completed:cancelled:1 pr-title-lint:pull_request:completed:success:2; merged; }
t_latest; check "a cancelled title run beside a later success does not hold the merge" $?
t_earlier_failed() { with "$TS" "$LR" "$LP" pr-title-lint:pull_request:completed:failure:1 pr-title-lint:pull_request:completed:success:2; failed; }
t_earlier_failed; check "an earlier failed run is not excused by a later success" $?
with "$TS" "$LR" "$LP" pr-title-lint:pull_request:completed:success:1 pr-title-lint:pull_request:completed:cancelled:2
check "a cancelled latest run merges nothing" "$(failed; echo $?)"
t_superseded_running() { with "$TS" "$LR" "$LP" pr-title-lint:pull_request:in_progress::1 pr-title-lint:pull_request:completed:success:2; waits; }
t_superseded_running; check "a superseded run still running holds the merge" $?

# The runs must be of this pull request, repository, branch and base.
unbound() { opened; edit_runs "$1"; run; waits; }
TEST_RUN='(.workflow_runs[] | select(.path == ".github/workflows/test.yml"))'
t_other_pr() { unbound "$TEST_RUN.pull_requests[0].number = 9"; }
t_other_pr; check "a test run of another pull request does not count" $?
t_two_prs() { unbound "$TEST_RUN.pull_requests += [{number: 9, base: {ref: \"other\", sha: \"$C0\"}}]"; }
t_two_prs; check "a test run listed under two pull requests does not count" $?
t_old_base() { unbound "$TEST_RUN.pull_requests[0].base.sha = \"$C0\""; }
t_old_base; check "a test run against another base commit does not count" $?
unbound "$TEST_RUN.pull_requests[0].base.ref = \"other\""; check "a test run against another base branch does not count" $?
unbound "$TEST_RUN.pull_requests = []"; check "a test run with no pull request does not count" $?
t_other_branch() { unbound "$TEST_RUN.head_branch = \"copy\""; }
t_other_branch; check "a run of another branch does not count" $?
t_other_repo() { unbound "$TEST_RUN.head_repository.full_name = \"x/r\""; }
t_other_repo; check "a run of a fork does not count" $?
t_second_pr() { opened; pull 9 closed "$H" other other; run; [ "$RC" = 0 ] && says 'not only #7' && quiet; }
t_second_pr; check "another pull request that had the same head stops the merge" $?

# The release, master or the merge itself.
later() { opened; eval "$1"; run; [ "$RC" = 1 ] && ! called merge && grep -qF -- "$2" "$TMP/err"; }
t_withdrawn_seen() { opened; { rel v1.10.0 true; } | releases; run; [ "$RC" = 0 ] && says 'no release newer' && quiet; }
t_withdrawn_seen; check "a release turned into a draft is not merged" $?
opened; echo '[]' > "$STUB/releases.json"; run
check "a deleted release is not merged" "$([ "$RC" = 0 ] && says 'no release newer' && quiet; echo $?)"
t_gone() { later 'cp "$STUB/releases.json" "$STUB/list.json"; echo "[]" > "$STUB/releases.json"' 'cannot read the release'; } # listed, then gone
t_gone; check "a release deleted after it was listed is not merged" $?
t_retagged() { later 'echo 4444444444444444444444444444444444444444 > "$STUB/commit.v1.10.0"' 'no longer matches'; }
t_retagged; check "a release whose tag moved is not merged" $?
t_replaced() { later 'assets v1.10.0 other' 'no longer matches'; }
t_replaced; check "a release whose assets were replaced is not merged" $?
t_master_moved() { opened; echo "$H" > "$STUB/move"; run; [ "$RC" = 0 ] && says 'master moved' && ! called merge; }
t_master_moved; check "master moving during the run stops the merge" $?
t_master_newer() { opened; G checkout -q master; masterpin v1.11.0; run; [ "$RC" = 0 ] && says 'no release newer than v1.11.0' && quiet; }
t_master_newer; check "nothing is merged below the pin master has meanwhile" $?
opened; touch "$STUB/merge.fail"; run
check "a merge GitHub refuses fails, with one attempt" "$([ "$RC" = 1 ] && [ "$(grep -c '^pr merge' "$STUB/gh.log")" = 1 ] && grep -q 'could not merge' "$TMP/err"; echo $?)"

# Negative self-check: each weakened copy must fail the test of the guard it loses.
mutate() { # label, perl substitution, test
  local keep="$BUMP" before="$fails" s
  cp "$BUMP" "$TMP/mutant.sh"; perl -0pi -e "$2" "$TMP/mutant.sh"
  if cmp -s "$TMP/mutant.sh" "$BUMP" || ! bash -n "$TMP/mutant.sh"; then check "self-check: $1 (the mutation is no script change)" 1; return; fi
  BUMP="$TMP/mutant.sh"; ( "$3" ) > /dev/null 2>&1; s=$?; BUMP="$keep"; fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
mutate "a downgrade allowed" 's/\| select\(\(\.tag_name \| v\) > \(\$cur \| v\)\)\]/]/' t_older
mutate "drafts taken" 's/select\(\.draft == false and \.prerelease == false\)/select(.prerelease == false)/' t_draft
mutate "prereleases taken" 's/select\(\.draft == false and \.prerelease == false\)/select(.draft == false)/' t_pre
mutate "the lowest newer release taken" 's/max_by\(\.tag_name \| v\)/min_by(.tag_name | v)/' t_highest
mutate "the current pin not checked" 's/is_version "\$current" \|\| die[^\n]*\n//' t_current
mutate "the SHA256SUMS comparison dropped" 's/die "\$version: SHA256SUMS does not equal[^"]*"/true/' t_sums
mutate "the attestation failure ignored" 's/die "\$version: no valid provenance[^"]*"/true/' t_attest
mutate "the filename not bound to the attestation" 's/\.name == \$n and //' t_renamed
mutate "the master check dropped" 's/contains "\$commit" heads\/master[^\n]*/true/' t_master
mutate "an older source allowed" 's/contains "\$pinned" "\$commit"[^\n]*/true/' t_older_source
mutate "a moved pinned tag allowed" 's/die "the tag \$current is no longer the pinned commit"/true/' t_moved_tag
mutate "a closed bump reopened" 's/\[ "\$closed" = 0 \] \|\|/true ||/' t_closed
mutate "a current branch rebuilt" 's/\[ -z "\$old" \] \|\| \[ "\$parent"/[ -z "\$old" ] || [ -z "\$pr" ] || [ "\$parent"/' t_current_branch
mutate "a second commit taken as ours" 's/\[\[ -n \$parent && -z \$more \]\] && git merge-base --is-ancestor "\$parent" "\$base" &&\n    \[ "\$\(git diff[^\n]*\n/true \&\&\n/' t_extra_commit
mutate "another file taken as ours" 's/    \[ "\$\(git diff --no-renames[^\n]*\n//' t_other_file
mutate "another subject taken as ours" 's/ &&\n    \[\[ \$\(git log[^\n]*\|\|\n/ ||\n/' t_subject
mutate "a parent off master taken" 's/ && git merge-base --is-ancestor "\$parent" "\$base"//' t_parent
mutate "no rebuild on a moved master" 's/ \|\| \[ "\$parent" != "\$base" \]//' t_rebase
mutate "no rebuild for a newer release" 's/ \|\| \[ "\$\(git log -1 --format=%s "\$old"\)" != "\$subject" \]//' t_newer_came
mutate "a plain force push" 's/--force-with-lease=refs\/heads\/\$BRANCH:\$old/--force/' t_lease
mutate "a failed run ignored" 's/then "red"/then "green"/' t_red
mutate "unfinished runs ignored" 's/all\(\$all\[\]; \.status == "completed"\) and/true and/' t_unfinished
mutate "the required runs dropped" 's/any\(\$last\[\]; \[\.path, \.event\] == \$n and \.conclusion == "success" and bound\)/true/' t_no_title
mutate "the event not required" 's/\[\.path, \.event\] == \$n/.path == \$n[0]/' t_no_pr_ladder
mutate "a skipped required run taken" 's/\.conclusion == "success" and bound/bound/' t_skipped
mutate "a superseded cancelled run counted" 's/\[\$all \| group_by\(\[\.path, \.event\]\)\[\] \| max_by\(\.id\)\] as \$last/\$all as \$last/' t_latest
mutate "an earlier failed run excused" 's/ or any\(\$all\[\]; bad and \.conclusion != "cancelled"\)//' t_earlier_failed
mutate "a superseded run still running ignored" 's/elif all\(\$all\[\];/elif all(\$last[];/' t_superseded_running
mutate "the pull request number not bound" 's/\[\.number, \.base\.ref, \.base\.sha\]\] == \[\[\$pr,/[.base.ref, .base.sha]] == [[/' t_other_pr
mutate "the base commit not bound" 's/\[\.number, \.base\.ref, \.base\.sha\]\] == \[\[\$pr, "master", \$base\]\]/[.number, .base.ref]] == [[\$pr, "master"]]/' t_old_base
mutate "no run bound at all" 's/def bound: [^\n]*;\n/def bound: true;\n/' t_two_prs
mutate "runs of another branch counted" 's/\.head_branch == \$branch and //' t_other_branch
mutate "runs of a fork counted" 's/ and \.head_repository\.full_name == \$repo//' t_other_repo
mutate "a second pull request ignored" 's/\[ "\$heads" = "\$pr" \] \|\|/true ||/' t_second_pr
mutate "no release verification before the merge" 's/(release may have been withdrawn[^\n]*\n)verify[^\n]*\ngit show[^\n]*\n/$1/' t_retagged
mutate "the verified pin not compared" 's/git show "\$old:\$PIN" \| cmp[^\n]*\n//' t_replaced
mutate "master not read before the merge" 's/\[ "\$\(git ls-remote origin refs\/heads\/master[^\n]*\n//' t_master_moved
mutate "the head not pinned" 's/ --match-head-commit "\$old"//' t_green
mutate "auto-merge used" 's/--squash --match/--auto --squash --match/' t_green

# The workflow: pinned actions, nothing at the top level, the secret only in its environment,
# and one step of the script per run.
check "the workflow pins every action by SHA, grants nothing by default and uses release-automation" "$(
  [ "$(grep -c 'uses:' "$WF")" = "$(grep -cE 'uses: [^@]+@[0-9a-f]{40} # v' "$WF")" ] &&
    grep -qx 'permissions: {}' "$WF" && grep -qx '    environment: release-automation' "$WF" &&
    [ "$(grep -c 'mtf-facts-pin-bump.sh$' "$WF")" = 1 ] &&
    ! grep -E 'secrets\.' "$WF" | grep -qv 'secrets\.RELEASE_TOKEN'; echo $?)"
check "the script never waits" "$(! grep -qE '(^|[;&|] *)sleep ' "$BUMP"; echo $?)"
# A renamed workflow would leave the gate waiting forever; a pin change must start each one.
check "every required run names a workflow of this repository that a pin change starts" "$(
  ok=0
  for f in test ladder-live pr-title-lint; do
    grep -qF "\".github/workflows/$f.yml\"" "$BUMP" && grep -q '^  pull_request:' "$SRC/.github/workflows/$f.yml" || ok=1
  done
  [ "$(grep -c 'references/mtf-facts-\*' "$SRC/.github/workflows/ladder-live.yml")" = 2 ] || ok=1
  grep -A1 -x '  push:' "$SRC/.github/workflows/ladder-live.yml" | grep -qx '    branches: \[master\]' || ok=1
  grep -qF '"push"' "$BUMP" && ok=1
  echo $ok)"
check "the shipped pin records its source commit" "$(jq -e '.commit | test("^[0-9a-f]{40}$")' "$SRC/$PIN" > /dev/null; echo $?)"

if [ "$fails" = 0 ]; then echo "all mtf-facts-pin-bump checks passed"; else echo "$fails mtf-facts-pin-bump check(s) FAILED"; exit 1; fi
