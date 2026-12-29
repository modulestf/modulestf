#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for .github/scripts/mtf-facts-pin-bump.sh with gh, curl and sleep stubbed and a
# local bare repository as origin: the release choice and each refusal of pin, the one pull
# request of open, and the CI gate and head pinning of merge; then a negative self-check on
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
case "$1 $2" in
  "api repos/modulestf/facts/releases?per_page=100") out "$STUB/releases.json" ;;
  "api repos/modulestf/facts/commits/"*) echo 1111111111111111111111111111111111111111 ;;
  "api repos/modulestf/facts/compare/"*) cat "$STUB/status" ;;
  "api repos/o/r/compare/"*) out "$STUB/compare.json" ;;
  "api --paginate") echo "$GH_TOKEN" >> "$STUB/checks.token"
    n=$(($(cat "$STUB/polls" 2> /dev/null || echo 0) + 1)); echo "$n" > "$STUB/polls"
    f="$STUB/checks.$n"; [ -f "$f" ] || f="$STUB/checks"; [ -f "$f" ] || exit 1; cat "$f" ;;
  "attestation verify") [ ! -f "$STUB/attest.fail" ] || ! grep -qF -- "$(cat "$STUB/attest.fail")" <<< "$3" ;;
  "pr list") case "$*" in *"--state closed"*) out "$STUB/closed.json" ;; *) out "$STUB/prs.json" ;; esac ;;
  "pr create") echo https://github.com/o/r/pull/7 ;;
  "pr edit") ;;
  "pr merge") [ ! -f "$STUB/merge.fail" ] ;;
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
world() { # a fresh clone pinned to v1.2.0, origin, and releases v1.2.0 and v1.10.0
  STUB="$TMP/stub"; export STUB
  rm -rf "$STUB" "$TMP/origin" "$TMP/clone"; mkdir -p "$STUB/assets"
  git init -q --bare -b master "$TMP/origin"
  git clone -q "$TMP/origin" "$TMP/clone" 2> /dev/null
  mkdir -p "$TMP/clone/${PIN%/*}"
  printf '{"schema_version":1,"version":"v1.2.0","platforms":{}}\n' > "$TMP/clone/$PIN"
  git -C "$TMP/clone" add -A
  git -C "$TMP/clone" -c user.name=t -c user.email=t@example.com commit -qm base
  git -C "$TMP/clone" push -q origin HEAD:master
  { rel v1.2.0; rel v1.10.0; } | jq -s . > "$STUB/releases.json"
  local p
  for p in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do
    echo "binary $p" > "$STUB/assets/mtf-facts_v1.10.0_$p"
    echo "$(sha "$STUB/assets/mtf-facts_v1.10.0_$p")  mtf-facts_v1.10.0_$p" >> "$STUB/assets/SHA256SUMS"
  done
  echo ahead > "$STUB/status"
  echo '[]' > "$STUB/prs.json"
  echo '[]' > "$STUB/closed.json"
}
run() { # subcommand args -> $RC, $TMP/out (stdout), $TMP/err
  (cd "$TMP/clone" && PATH="$TMP/bin:$PATH" TMPDIR="$TMP" GITHUB_REPOSITORY=o/r GH_TOKEN=write CHECKS_TOKEN=read \
    bash "$BUMP" "$@") > "$TMP/out" 2> "$TMP/err"
  RC=$?
}
pinned() { jq -r .version "$TMP/clone/$PIN"; }
kept() { [ "$RC" != 0 ] && [ "$(pinned)" = v1.2.0 ] && [ ! -s "$TMP/out" ]; }

# pin
t_newer() {
  world; run pin
  [ "$RC" = 0 ] && [ "$(cat "$TMP/out")" = version=v1.10.0 ] && [ "$(pinned)" = v1.10.0 ] &&
    jq -e --arg s "$(sha "$STUB/assets/mtf-facts_v1.10.0_linux_arm64")" '.schema_version == 1 and
      (.platforms | keys) == ["darwin_amd64", "darwin_arm64", "linux_amd64", "linux_arm64"] and
      .platforms.linux_arm64 == {url: "https://github.com/modulestf/facts/releases/download/v1.10.0/mtf-facts_v1.10.0_linux_arm64", sha256: $s}' \
      "$TMP/clone/$PIN" > /dev/null &&
    [ "$(grep -c '^attestation verify .*--repo modulestf/facts --signer-workflow modulestf/facts/.github/workflows/release.yml --source-ref refs/tags/v1.10.0 --source-digest 1\{40\} --deny-self-hosted-runners$' "$STUB/gh.log")" = 4 ]
}
t_newer; check "pins the newest release, by number, after verifying each asset's attestation" $?
t_not_newer() { # release list
  world; jq -s . <<< "$1" > "$STUB/releases.json"; run pin
  [ "$RC" = 0 ] && [ ! -s "$TMP/out" ] && [ "$(pinned)" = v1.2.0 ] && [ ! -e "$STUB/curl.log" ]
}
t_not_newer "$(rel v1.2.0; rel v1.1.9; rel v0.9.0)"; check "does nothing for an equal or older release" $?
t_draft() { t_not_newer "$(rel v1.10.0 true)"; }
t_draft; check "skips a draft" $?
t_pre() { t_not_newer "$(rel v1.10.0 false true)"; }
t_pre; check "skips a prerelease" $?
t_not_newer "$(rel v1.10.0-rc.1; rel v2; rel latest)"; check "skips a tag that is not vX.Y.Z" $?
t_assets() { # jq edit of the newest release
  world; jq "(.[] | select(.tag_name == \"v1.10.0\") | .assets) |= ($1)" "$STUB/releases.json" > "$STUB/r" && mv "$STUB/r" "$STUB/releases.json"
  run pin; kept && grep -q 'expected assets' "$TMP/err"
}
t_assets '.[1:]'; check "refuses a release that lacks an asset" $?
t_extra() { t_assets '. + [{name: "extra"}]'; }
t_extra; check "refuses a release with an extra asset" $?
t_sums() { world; echo tampered >> "$STUB/assets/mtf-facts_v1.10.0_linux_amd64"; run pin; kept && grep -q 'SHA256SUMS' "$TMP/err"; }
t_sums; check "refuses bytes that differ from SHA256SUMS" $?
world; echo "$(printf %064d 0)  other" >> "$STUB/assets/SHA256SUMS"; run pin
check "refuses a SHA256SUMS with a line too many" "$(kept; echo $?)"
t_attest() { world; echo linux_arm64 > "$STUB/attest.fail"; run pin; kept && grep -q 'attestation for linux_arm64' "$TMP/err"; }
t_attest; check "refuses an asset with no valid attestation" $?
t_master() { world; echo diverged > "$STUB/status"; run pin; kept && grep -q 'not on the master branch' "$TMP/err"; }
t_master; check "refuses a tag that is not on the facts master branch" $?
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
untouched() { [ "$RC" = 0 ] && [ ! -s "$TMP/out" ] && [ "$(remote)" = "$OLD" ] && ! grep -qE '^pr (create|edit)' "$STUB/gh.log"; }
t_person() { existing person@example.com person@example.com; run open v1.10.0; untouched; }
t_person; check "open leaves a branch with a person's commit alone, with no pr or sha" $?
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
H=0123456789012345678901234567890123456789
cr() { # name:status:conclusion ... -> a check-runs page
  printf '%s\n' "$@" | jq -Rn '{check_runs: [inputs | split(":") | {name: .[0], status: .[1], conclusion: (.[2] // null)}]}'
}
merged() { grep -qx "pr merge 7 --squash --match-head-commit $H --subject fix(pr-review): Pin mtf-facts v1.10.0 (#7)" "$STUB/gh.log"; }
unmerged() { [ "$RC" = 1 ] && ! grep -q '^pr merge' "$STUB/gh.log"; }
gate() { world; cr "$@" > "$STUB/checks"; run merge v1.10.0 7 "$H"; }
t_green() {
  gate test:completed:success linux:completed:success list:completed:success x:completed:skipped
  [ "$RC" = 0 ] && merged && [ "$(cat "$STUB/checks.token")" = read ] && grep -qF "/commits/$H/check-runs" "$STUB/gh.log"
}
t_green; check "merges the pushed commit once test and linux succeed, and uses no --auto" $?
t_red() { gate test:completed:success linux:completed:failure; unmerged && grep -q 'a check failed' "$TMP/err"; }
t_red; check "a failed check merges nothing" $?
t_other_red() { gate test:completed:success linux:completed:success other:completed:cancelled; unmerged; }
t_other_red; check "a cancelled check beside the required ones merges nothing" $?
t_missing() { gate test:completed:success; unmerged && grep -q 'did not finish' "$TMP/err" && [ "$(cat "$STUB/polls")" = 90 ]; }
t_missing; check "a required check that never appears merges nothing" $?
t_skipped_req() { gate test:completed:success linux:completed:skipped; unmerged; }
t_skipped_req; check "a skipped required check is not success" $?
t_pending() { gate test:completed:success linux:completed:success late:in_progress; unmerged; }
t_pending; check "an unfinished check merges nothing" $?
world; run merge v1.10.0 7 "$H"
check "check runs that cannot be read merge nothing" "$(unmerged; echo $?)"
world; cr > "$STUB/checks.1"; cr list:in_progress > "$STUB/checks.2"; cr test:completed:success linux:completed:success > "$STUB/checks"
run merge v1.10.0 7 "$H"
check "waits while CI has not started or is running" "$([ "$RC" = 0 ] && merged && [ "$(cat "$STUB/polls")" = 3 ]; echo $?)"
world; cr test:completed:success linux:completed:success > "$STUB/checks"; touch "$STUB/merge.fail"; run merge v1.10.0 7 "$H"
check "a merge GitHub refuses is retried five times, then fails" "$([ "$RC" = 1 ] && [ "$(grep -c '^pr merge' "$STUB/gh.log")" = 5 ]; echo $?)"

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
mutate "drafts taken" 's/\.draft == false and //' t_draft
mutate "prereleases taken" 's/ and \.prerelease == false//' t_pre
mutate "the asset name check dropped" 's/die "\$newest does not have exactly the expected assets"/true/' t_extra
mutate "the SHA256SUMS comparison dropped" 's/die "\$newest: SHA256SUMS does not equal[^"]*"/true/' t_sums
mutate "the attestation failure ignored" 's/die "\$newest: no valid provenance[^"]*"/true/' t_attest
mutate "the master check dropped" 's/\*\) die "\$newest is not on[^;]*;;/*) ;;/' t_master
mutate "a person's commit overwritten" 's/\[ "\$foreign" != 0 \]/false/' t_person
mutate "the committer not checked" 's/ or \.commit\.committer\.email != \$e//' t_committer
mutate "a fork's pull request taken" 's/select\(\.isCrossRepository \| not\)/./' t_fork
mutate "a closed bump reopened" 's/\[ "\$closed" != 0 \]/false/' t_closed
mutate "a failed check ignored" 's/then "red"/then "green"/' t_red
mutate "pending checks ignored" 's/all\(\$r\[\]; \.status == "completed"\) and/true and/' t_pending
mutate "the required names dropped" "s/REQUIRED='\\[\"test\",\"linux\"\\]'/REQUIRED='[]'/" t_missing
mutate "the head not pinned" 's/ --match-head-commit "\$head"//' t_green
mutate "auto-merge used" 's/--squash --match/--auto --squash --match/' t_green

# The workflow: pinned actions, nothing at the top level, the secret only in its environment.
check "the workflow pins every action by SHA, grants nothing by default and uses release-automation" "$(
  [ "$(grep -c 'uses:' "$WF")" = "$(grep -cE 'uses: [^@]+@[0-9a-f]{40} # v' "$WF")" ] &&
    grep -qx 'permissions: {}' "$WF" && grep -qx '    environment: release-automation' "$WF" &&
    ! grep -E 'secrets\.' "$WF" | grep -qv 'secrets\.RELEASE_TOKEN'; echo $?)"

if [ "$fails" = 0 ]; then echo "all mtf-facts-pin-bump checks passed"; else echo "$fails mtf-facts-pin-bump check(s) FAILED"; exit 1; fi
