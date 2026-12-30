#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for .github/scripts/mtf-facts-pin-bump.sh with gh and curl stubbed and a local
# bare repository as origin: the release choice and each refusal of its checks, the one pull
# request and its branch, the closed version rule and the rebuild; auto-merge and the check in
# pr-title-lint.yml that holds it to the verified commit; then a negative self-check on mutated
# copies of the script and of that step, and the shape of the workflows. No network.
# Run: tests/mtf-facts-pin-bump-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
BUMP="$SRC/.github/scripts/mtf-facts-pin-bump.sh" # the self-check swaps in a mutated copy
WF="$SRC/.github/workflows/mtf-facts-pin.yml"
LINT="$SRC/.github/workflows/pr-title-lint.yml"
TESTWF="$SRC/.github/workflows/test.yml"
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
# $STUB/assets by the last URL segment.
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
  "attestation verify") [ ! -f "$STUB/attest.fail" ] || ! grep -qF -- "$(cat "$STUB/attest.fail")" <<< "$3" || exit 1
    cat "$STUB/subjects.json" ;;
  "pr create") echo "$GH_TOKEN" >> "$STUB/write.token"; echo https://github.com/o/r/pull/7 ;;
  "pr edit") echo "$GH_TOKEN" >> "$STUB/write.token"; [ ! -f "$STUB/edit.fail" ] ;;
  "pr merge") echo "$GH_TOKEN" >> "$STUB/merge.token"
    case "$*" in *--disable-auto) [ ! -f "$STUB/off.fail" ] ;; *) [ ! -f "$STUB/on.fail" ] ;; esac ;;
  "api repos/o/r/rules/branches/master") cat "$STUB/rules.json" ;;
  "api repos/o/r/pulls/7") [ -f "$STUB/body" ] && cat "$STUB/body" ;;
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
cp "$STUB/assets/${u##*/}" "$o"
EOF
# A failing auto-merge is retried with waits; those are not waited for.
cat > "$TMP/bin/sleep" << 'EOF'
#!/bin/bash
[ -f "${STUB-}/on.fail" ] || exec /bin/sleep "$@"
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
  echo '[]' > "$STUB/pulls.json"; echo '[]' > "$STUB/rules.json"
}
run() { # one run from a checkout of master -> $RC, $TMP/out (stdout), $TMP/err
  G checkout -q master
  : > "$STUB/gh.log"; rm -f "$STUB/curl.log" "$STUB/write.token" "$STUB/list.token" "$STUB/merge.token"
  (cd "$TMP/clone" && PATH="$TMP/bin:$PATH" TMPDIR="$TMP" GITHUB_REPOSITORY=o/r GH_TOKEN=read WRITE_TOKEN=write \
    bash "$BUMP") > "$TMP/out" 2> "$TMP/err"
  RC=$?
}
remote() { git -C "$TMP/origin" rev-parse -q --verify "refs/heads/${1:-bot/mtf-facts-pin}"; }
says() { grep -qF -- "$1" "$TMP/out"; }
called() { grep -qE "^pr $1" "$STUB/gh.log"; }
pull() { # number state sha title [base] [text] -> added to the pull requests of the bump branch
  jq --argjson n "$1" --arg s "$2" --arg h "$3" --arg t "$4" --arg b "${5:-master}" --arg y "${6:-}" \
    '. + [{number: $n, state: $s, title: $t, head: {sha: $h}, base: {ref: $b}, body: $y, draft: false, auto_merge: null}]' "$STUB/pulls.json" > "$STUB/p" && mv "$STUB/p" "$STUB/pulls.json"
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

t_gone() { world; cp "$STUB/releases.json" "$STUB/list.json"; echo '[]' > "$STUB/releases.json"; run; kept && grep -q 'cannot read the release' "$TMP/err"; }
t_gone; check "refuses a release that is gone after it was listed" $?
t_turned_draft() { world; cp "$STUB/releases.json" "$STUB/list.json"; { rel v1.10.0 true; } | releases; run; kept && grep -q 'is a draft' "$TMP/err"; }
t_turned_draft; check "refuses a release that became a draft after it was listed" $?

# A closed or merged pull request of the version.
closed() { world; pull 4 closed "$C0" "$1" "${2:-master}"; run; }
t_closed() { closed "$V"; [ "$RC" = 0 ] && says 'already closed or merged' && ! remote > /dev/null && quiet; }
t_closed; check "does not reopen a version whose pull request was closed or merged" $?
closed 'fix(pr-review): Pin mtf-facts v1.9.0'; check "a closed pull request of another version does not hold this one back" "$(called create; echo $?)"
closed "$V" other; check "a closed pull request against another branch does not hold it back" "$(called create; echo $?)"

opened() { # pull request #7 open for the bump branch on current master
  world; run; H="$(remote)"
  pull 7 open "$H" "$V" master "Verified for commit $H: the release is published."
}
# A stop that needs a person fails the run and changes nothing.
stopped() { [ "$RC" = 1 ] && grep -qF -- "$1" "$TMP/err" && grep -q 'To resume' "$TMP/err" && [ "$(remote)" = "$H" ] && quiet; }

# A closed pull request keeps its branch; the next release is built over the job's own head.
later_release() { { rel v1.2.0; rel v1.10.0; rel v1.11.0; } | releases; assets v1.11.0 binary; echo "$C1" > "$STUB/commit.v1.11.0"; }
closed_pr() { jq '.[0].state = "closed"' "$STUB/pulls.json" > "$STUB/p" && mv "$STUB/p" "$STUB/pulls.json"; }
named() { grep -qF "Verified for commit $1:" "$STUB/gh.log"; } # the body names the verified commit
t_body() { world; run; named "$(remote)" && grep -qF 'merges by itself' "$STUB/gh.log" && grep -qF 'a person merges it' "$STUB/gh.log"; }
t_body; check "the pull request names the verified commit and says who merges it" $?

# Rebuild.
rebuilt() { [ "$RC" = 0 ] && says "pushed $1 to pull request #7" && [ "$(remote)" != "$H" ] &&
  [ "$(remote bot/mtf-facts-pin^)" = "$(remote master)" ] && [ "$(pin_on | jq -r .version)" = "$1" ]; }
t_rebase() { opened; advance; run; rebuilt v1.10.0 && called 'edit 7 ' && ! called create; }
t_rebase; check "rebuilds on a moved master and edits the pull request" $?
t_newer_came() {
  opened; { rel v1.2.0; rel v1.10.0; rel v1.11.0; } | releases; assets v1.11.0 binary; echo "$C1" > "$STUB/commit.v1.11.0"
  run; rebuilt v1.11.0 && called 'edit 7 --title fix.pr-review.: Pin mtf-facts v1.11.0'
}
t_newer_came; check "rebuilds for a release that came after the pull request" $?
t_current_pr() { opened; run
  [ "$RC" = 0 ] && says 'pull request #7 is current; a person merges it' && quiet && [ "$(remote)" = "$H" ] && [ ! -e "$STUB/curl.log" ]; }
t_current_pr; check "leaves a current pull request and its commit alone" $?
t_current_branch() { opened; echo '[]' > "$STUB/pulls.json"; sleep 1; run
  [ "$RC" = 0 ] && says 'opened pull request #7 for the current' && called create && ! called edit && [ "$(remote)" = "$H" ] && named "$H"; }
t_current_branch; check "opens the pull request for a current branch without replacing its commit" $?
t_other_pin() { # the job's shape and subject, another hash
  opened; echo '[]' > "$STUB/pulls.json"; G checkout -q -B edit "$H"
  jq '.platforms.linux_amd64.sha256 = ("0" * 64)' "$TMP/clone/$PIN" > "$STUB/p" && cp "$STUB/p" "$TMP/clone/$PIN"
  G add -A; T commit -q --amend --no-edit; G push -qf origin HEAD:refs/heads/bot/mtf-facts-pin; H="$(remote)"; run
  stopped 'no open or closed pull request says'
}
t_other_pin; check "leaves a current branch with no pull request whose pin is not the verified one" $?
t_behind_no_pr() { opened; echo '[]' > "$STUB/pulls.json"; advance; run; stopped 'no open or closed pull request says'; }
t_behind_no_pr; check "does not overwrite a branch that is behind master and has no pull request" $?
amend() { # a person changes the pin and keeps the commit's subject and shape
  G checkout -q -B edit "$H"
  jq '.platforms.linux_amd64.sha256 = ("0" * 64)' "$TMP/clone/$PIN" > "$STUB/p" && cp "$STUB/p" "$TMP/clone/$PIN"
  G add -A; T commit -q --amend --no-edit; G push -qf origin HEAD:refs/heads/bot/mtf-facts-pin; H="$(remote)"
}
unnamed() { stopped 'is not the commit pull request #7 names'; }
t_amended() { opened; amend; advance; run; unnamed; }
t_amended; check "does not overwrite an amended commit when master moves" $?
t_amended_closed() { opened; amend; closed_pr; later_release; advance; run; stopped 'no open or closed pull request says'; }
t_amended_closed; check "does not overwrite a commit a person amended before the pull request was closed" $?
opened; amend; run; check "does not call an amended commit current" "$(unnamed; echo $?)"
text() { jq --arg y "$1" '.[0].body = $y' "$STUB/pulls.json" > "$STUB/p" && mv "$STUB/p" "$STUB/pulls.json"; }
unreadable() { opened; text "$1"; advance; run; unnamed; }
unreadable ''; check "stops on an empty pull request text" "$(unnamed; echo $?)"
unreadable 'Pins mtf-facts.'; check "stops on a text that names no commit" "$(unnamed; echo $?)"
opened; text "Verified for commit $H: a"$'\n'"Verified for commit $C0: b"; advance; run
check "stops on a text that names two commits" "$(unnamed; echo $?)"
opened; text "Verified for commit $H: edited on the web."$'\r'; advance; run
check "reads a text with CRLF line ends" "$(rebuilt v1.10.0; echo $?)"
t_edit_failed() { # the push succeeds and the edit fails: the text names the old commit
  opened; advance; touch "$STUB/edit.fail"; run; [ "$RC" != 0 ] && [ "$(remote)" != "$H" ] || return 1
  rm "$STUB/edit.fail"; H="$(remote)"; run; unnamed && grep -qF 'editing the text after a push failed' "$TMP/err"
}
t_edit_failed; check "stops for a person after a push whose text edit failed" $?
t_lease() { opened; advance; touch "$STUB/race"; run; [ "$RC" != 0 ] && [ "$(remote)" = "$(remote master)" ] && quiet; }
t_lease; check "does not overwrite a branch that moved after it was read" $?

t_closed_then_newer() {
  opened; closed_pr; later_release; advance; run
  [ "$RC" = 0 ] && says 'pushed v1.11.0' && [ "$(remote)" != "$H" ] && called create && ! called edit &&
    [ "$(remote bot/mtf-facts-pin^)" = "$(remote master)" ] && [ "$(pin_on | jq -r .version)" = v1.11.0 ]
}
t_closed_then_newer; check "builds a newer release over the branch of a closed pull request" $?

# A branch that is not one commit of the job changing only the pin file.
foreign() { # label, commands that change the branch from the job's commit
  opened; G checkout -q -B edit "$H"; eval "$2"; G push -qf origin HEAD:refs/heads/bot/mtf-facts-pin; H="$(remote)"; advance; run
  stopped 'is not one commit of this job'
}
t_extra_commit() { foreign x 'echo "x" >> "$TMP/clone/$PIN"; G add -A; T commit -qm "fix(pr-review): Pin mtf-facts v1.10.0"'; }
t_extra_commit; check "leaves a branch with a second commit alone" $?
t_other_file() { foreign x 'echo x > "$TMP/clone/extra"; G add extra; T commit -q --amend --no-edit'; }
t_other_file; check "leaves a commit that changes another file alone" $?
t_subject() { foreign x 'T commit -q --amend -m "chore: something else"'; }
t_subject; check "leaves a commit with another subject alone" $?
t_parent() { foreign x 'G checkout -q --orphan lone; T commit -qm lone; echo y >> "$TMP/clone/$PIN"; G add -A; T commit -qm "fix(pr-review): Pin mtf-facts v1.10.0"'; }
t_parent; check "leaves a commit whose parent is not on master alone" $?

# Auto-merge: on only for the head this run verified, and only while master requires the checks.
rules() { # [jq filter that weakens the ruleset the script asks for]
  jq -n '[{type: "deletion"}, {type: "required_status_checks", parameters: {strict_required_status_checks_policy: true,
    required_status_checks: [{context: "test", integration_id: 15368}, {context: "title", integration_id: 15368}]}}]' |
    jq "${1:-.}" > "$STUB/rules.json"
}
set_pr() { jq ".[0] |= ($1)" "$STUB/pulls.json" > "$STUB/p" && mv "$STUB/p" "$STUB/pulls.json"; }
armed() { set_pr '.auto_merge = {merge_method: "squash"}'; }
merges() { grep '^pr merge' "$STUB/gh.log" || true; }
on() { echo "pr merge 7 --auto --squash --match-head-commit $1"; }
OFF='pr merge 7 --disable-auto'
line() { grep -n -- "$1" "$STUB/gh.log" | head -n 1 | cut -d : -f 1; }
t_on() { world; rules; run; [ "$RC" = 0 ] && [ "$(merges)" = "$(on "$(remote)")" ] && [ "$(cat "$STUB/merge.token")" = write ] &&
  [ "$(line '^pr create')" -lt "$(line '^pr merge')" ]; }
t_on; check "enables auto-merge for the commit it pushed, after its pull request names it" $?
t_off() { world; rules "$1"; run; [ "$RC" = 0 ] && called create && [ -z "$(merges)" ] && says 'a person merges'; }
t_no_rules() { t_off 'map(select(.type != "required_status_checks"))'; }
t_no_rules; check "leaves the pull request for a person when master requires no check" $?
t_loose() { t_off '.[1].parameters.strict_required_status_checks_policy = false'; }
t_loose; check "needs branches to be up to date" $?
t_no_test() { t_off '.[1].parameters.required_status_checks |= map(select(.context != "test"))'; }
t_no_test; check "needs the test check" $?
t_no_title() { t_off '.[1].parameters.required_status_checks |= map(select(.context != "title"))'; }
t_no_title; check "needs the title check" $?
t_lookalike() { t_off '.[1].parameters.required_status_checks[0].context = "test-docs"'; }
t_lookalike; check "a check whose name only starts with test does not count" $?
t_any_app() { t_off '.[1].parameters.required_status_checks[1] |= del(.integration_id)'; }
t_any_app; check "needs each check to come from GitHub Actions" $?
world; rm "$STUB/rules.json"; run
check "rules that cannot be read leave the pull request for a person" "$([ "$RC" = 0 ] && [ -z "$(merges)" ]; echo $?)"
t_on_failed() { world; rules; touch "$STUB/on.fail"; run; [ "$RC" = 1 ] && grep -qF 'cannot enable auto-merge' "$TMP/err" && [ "$(merges | wc -l)" -eq 4 ]; }
t_on_failed; check "fails the run when auto-merge cannot be enabled" $?

t_on_rebuild() {
  opened; armed; rules; advance; run
  rebuilt v1.10.0 && [ "$(merges)" = "$OFF"$'\n'"$(on "$(remote)")" ] && [ "$(line '^pr edit')" -lt "$(line 'match-head-commit')" ]
}
t_on_rebuild; check "a rebuild turns auto-merge off, then on for the new commit" $?
t_off_first() { opened; armed; rules; advance; touch "$STUB/off.fail"; run; [ "$RC" = 1 ] && [ "$(remote)" = "$H" ] && ! called edit; }
t_off_first; check "pushes nothing when auto-merge cannot be turned off" $?
t_on_current_branch() { opened; rules; echo '[]' > "$STUB/pulls.json"; run; [ "$RC" = 0 ] && [ "$(merges)" = "$(on "$H")" ]; }
t_on_current_branch; check "enables auto-merge for a current branch after verifying its pin" $?
t_waits_off() { opened; rules; run; [ "$RC" = 0 ] && quiet && says 'a person merges it'; }
t_waits_off; check "does not enable auto-merge for a commit this run did not verify" $?
t_waits_on() { opened; armed; rules; run; [ "$RC" = 0 ] && quiet && says 'merges by itself'; }
t_waits_on; check "leaves auto-merge on for a current pull request" $?
t_rules_gone() { opened; armed; run; [ "$RC" = 0 ] && [ "$(merges)" = "$OFF" ] && says 'a person merges it'; }
t_rules_gone; check "turns auto-merge off once master no longer requires the checks" $?
t_draft_held() { opened; set_pr '.draft = true'; rules; advance; run; rebuilt v1.10.0 && [ -z "$(merges)" ] && says 'is a draft'; }
t_draft_held; check "does not enable auto-merge for a draft" $?
t_stop_amended() { opened; armed; rules; amend; advance; run; [ "$RC" = 1 ] && [ "$(merges)" = "$OFF" ] && [ "$(remote)" = "$H" ]; }
t_stop_amended; check "turns auto-merge off when a person amended the commit" $?
t_stop_pushed() {
  opened; armed; rules; G checkout -q -B edit "$H"; echo x > "$TMP/clone/extra"; G add extra; T commit -qm extra
  G push -q origin HEAD:refs/heads/bot/mtf-facts-pin; H="$(remote)"; run
  [ "$RC" = 1 ] && [ "$(merges)" = "$OFF" ] && [ "$(remote)" = "$H" ]
}
t_stop_pushed; check "turns auto-merge off when a person pushed another commit" $?

# Steps of the two required checks, run from the workflow files.
step_of() { # workflow, step name -> its script
  awk -v n="      - name: $2" '$0 == n {s = 1; next}
    s && /^        run: \|$/ {r = 1; next} r && !/^          / && !/^$/ {exit} r {print substr($0, 11)}' "$1"
}
STEP="$TMP/step.sh"; step_of "$LINT" 'A pin bump is merged only at its verified commit' > "$STEP"
TSTEP="$TMP/test-step.sh"; step_of "$TESTWF" 'Every suite passed' > "$TSTEP"
A=$(printf %040d 1); B=$(printf %040d 2)
step() { # head ref, body -> exit status of the step for head $A
  STUB="$TMP/stub"; export STUB; mkdir -p "$STUB"; : > "$STUB/gh.log"; rm -f "$STUB/body"
  [ "$#" -lt 2 ] || printf '%s\n' "$2" > "$STUB/body"
  PATH="$TMP/bin:$PATH" PR=repos/o/r/pulls/7 HEAD_REF="$1" HEAD_SHA="$A" bash -e "$STEP" > "$TMP/out" 2>&1
}
s_named() { step bot/mtf-facts-pin "Pins."$'\n\n'"Verified for commit $A: ok"$'\r'; }
s_other() { ! step bot/mtf-facts-pin "Verified for commit $B: ok"; }
s_none() { ! step bot/mtf-facts-pin "Pins."; }
s_two() { ! step bot/mtf-facts-pin "Verified for commit $A: a"$'\n'"Verified for commit $B: b"; }
s_quoted() { ! step bot/mtf-facts-pin "> Verified for commit $A: ok"; }
s_unread() { ! step bot/mtf-facts-pin; }
s_elsewhere() { step fix/something && [ ! -s "$STUB/gh.log" ]; }
[ -s "$STEP" ] && s_named; check "the title check passes a bump whose text names its head" $?
s_other; check "the title check fails a head the text does not name" $?
s_none; check "the title check fails a text that names no commit" $?
s_two; check "the title check fails a text that names two commits" $?
s_quoted; check "the title check fails a quoted line" $?
s_unread; check "the title check fails when the text cannot be read" $?
s_elsewhere; check "the title check ignores other branches" $?
agg() { # head ref, ladder live result, [suites result] -> exit status of the test check
  LIST=success SUITES="${3:-success}" LADDER="$2" HEAD_REF="$1" bash -e "$TSTEP" > "$TMP/out" 2>&1
}
a_pass() { agg bot/mtf-facts-pin success && agg fix/something skipped && agg '' skipped; }
a_red() { ! agg bot/mtf-facts-pin failure; }
a_skip() { ! agg bot/mtf-facts-pin skipped; }
a_suite() { ! agg bot/mtf-facts-pin success failure; }
[ -s "$TSTEP" ] && a_pass; check "the test check passes a bump with ladder live green, and other changes without it" $?
a_red; check "the test check fails a bump whose ladder live failed" $?
a_skip; check "the test check fails a bump whose ladder live did not run" $?
a_suite; check "the test check still fails a failed suite" $?
check "test.yml runs ladder live for the bump branch and needs it, apart from its own run" "$(
  grep -qx "    if: github.head_ref == 'bot/mtf-facts-pin'" "$TESTWF" &&
    grep -qx '    uses: ./.github/workflows/ladder-live.yml' "$TESTWF" && grep -qx '    needs: \[list, suite, bump-ladder\]' "$TESTWF" &&
    grep -qx '  workflow_call: # test.yml, for the mtf-facts pin bump' "$SRC/.github/workflows/ladder-live.yml" &&
    grep -qF 'group: ladder-live-${{ github.workflow }}-' "$SRC/.github/workflows/ladder-live.yml"; echo $?)"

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
mutate "a second commit taken as ours" 's/\[\[ -n \$parent && -z \$more \]\] && git merge-base --is-ancestor "\$parent" "\$base" &&\n    \[ "\$\(git diff[^\n]*\n/true \&\&\n/' t_extra_commit
mutate "another file taken as ours" 's/    \[ "\$\(git diff --no-renames[^\n]*\n//' t_other_file
mutate "another subject taken as ours" 's/ &&\n    \[\[ \$\(git log[^\n]*\|\|\n/ ||\n/' t_subject
mutate "a parent off master taken" 's/ && git merge-base --is-ancestor "\$parent" "\$base"//' t_parent
mutate "no rebuild on a moved master" 's/ && \[ "\$parent" = "\$base" \]//' t_rebase
mutate "no rebuild for a newer release" 's/ && \[ "\$\(git log -1 --format=%s "\$old"\)" = "\$subject" \]//' t_newer_came
mutate "a plain force push" 's/--force-with-lease=refs\/heads\/\$BRANCH:\$old/--force/' t_lease
mutate "the draft check of the release dropped" 's/die "\$version is a draft or a prerelease"/true/' t_turned_draft
mutate "a current pull request rebuilt" 's/if \[ -n "\$pr" \] && is_current; then.*?\nfi\n//s' t_current_pr
mutate "a current branch replaced" 's/if is_current && git show[^\n]*; then/if false; then/' t_current_branch
mutate "an amended head taken" 's/  \[ "\$named" = "\$old" \] \|\|\n[^\n]*\n/  true\n/' t_amended
mutate "a branch with no pull request overwritten" 's/  die "stops: no open or closed pull request[^\n]*\n/  true\n/' t_behind_no_pr
mutate "a closed pull request's head not taken" 's/any\(\.\[\]; \.state == "closed"/any(.[]; .state == "none"/' t_closed_then_newer
mutate "any closed pull request taken as naming the head" 's/ and\n    \(\.body \/\/ "" \| test\([^\n]*\)\)\)\x27/)\x27/' t_amended_closed
mutate "a stop that needs a person exits 0" 's/(\ndie\(\) \{[^\n]*)exit 1; \}/$1exit 0; }/' t_behind_no_pr
mutate "another pin opened as verified" 's/ && git show "\$old:\$PIN" \| cmp -s - "\$TMPD\/pin\.json"//' t_other_pin
mutate "the verified commit not named" 's/Verified for commit \$1:/Verified:/' t_body
mutate "auto-merge without the rules" 's/  required \|\| \{[^\n]*\n//' t_no_rules
mutate "a loose branch accepted" 's/ and \.parameters\.strict_required_status_checks_policy == true//' t_loose
mutate "the test check not needed" 's/\["test", "title"\]/["title"]/' t_no_test
mutate "the title check not needed" 's/\["test", "title"\]/["test"]/' t_no_title
mutate "a check matched by prefix" 's/\| \.context\]/| .context[0:4], .context]/' t_lookalike
mutate "a check of any app accepted" 's/select\(\.integration_id == 15368\) \| //' t_any_app
mutate "auto-merge not pinned to the head" 's/ --match-head-commit "\$1"//' t_on
mutate "a failed enable ignored" 's/die "cannot enable auto-merge[^"]*"/true/' t_on_failed
mutate "auto-merge left on over a push" 's/\nauto_off\ngit checkout/\ngit checkout/' t_on_rebuild
mutate "a failed disable ignored" 's/die "cannot turn auto-merge off[^"]*"/true/' t_off_first
mutate "auto-merge left on without the rules" 's/  else\n    auto_off\n/  else\n    true\n/' t_rules_gone
mutate "a draft armed" 's/  \[ "\$draft" != true \] \|\| \{[^\n]*\n//' t_draft_held
mutate "auto-merge left on for an amended commit" 's/(\[ "\$named" = "\$old" \] \|\|\n\s*)stop /$1die /' t_stop_amended
mutate "auto-merge left on for another commit" 's/(\n\s*)stop ("stops: \$BRANCH is not one commit)/$1die $2/' t_stop_pushed
mutate "no auto-merge for a current branch" 's/(open_pr "\$old"\n)\s*auto_on "\$old"\n/$1/' t_on_current_branch

mutate_step() { # label, perl substitution on a workflow step, its case, [STEP or TSTEP]
  local var="${4:-STEP}" keep s
  keep="${!var}"
  cp "$keep" "$TMP/mutant.step"; perl -0pi -e "$2" "$TMP/mutant.step"
  if cmp -s "$TMP/mutant.step" "$keep" || ! bash -n "$TMP/mutant.step"; then check "self-check: $1 (the mutation is no script change)" 1; return; fi
  printf -v "$var" %s "$TMP/mutant.step"; ( "$3" ) > /dev/null 2>&1; s=$?; printf -v "$var" %s "$keep"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
mutate_step "the head not compared" 's/\[ "\$named" = "\$HEAD_SHA" \]/[ -n "\$named" ]/' s_other
mutate_step "any named line taken" 's/\[ "\$named" = "\$HEAD_SHA" \]/grep -q "\$HEAD_SHA" <<< "\$named"/' s_two
mutate_step "a quoted line taken" 's/\^Verified/.*Verified/' s_quoted
mutate_step "every branch checked" 's/\[ "\$HEAD_REF" = bot\/mtf-facts-pin \] \|\| exit 0\n//' s_elsewhere
mutate_step "a red ladder live passed" 's/ && \[ "\$LADDER" = "\$want" \]//' a_red TSTEP
mutate_step "a skipped ladder live passed for the bump" 's/want=success/want=skipped/' a_skip TSTEP

# The workflow: pinned actions, nothing at the top level, the secret only in its environment,
# and one step of the script per run.
check "the workflow pins every action by SHA, grants nothing by default and uses release-automation" "$(
  [ "$(grep -c 'uses:' "$WF")" = "$(grep -cE 'uses: [^@]+@[0-9a-f]{40} # v' "$WF")" ] &&
    grep -qx 'permissions: {}' "$WF" && grep -qx '    environment: release-automation' "$WF" &&
    [ "$(grep -c 'mtf-facts-pin-bump.sh$' "$WF")" = 1 ] &&
    ! grep -E 'secrets\.' "$WF" | grep -qv 'secrets\.RELEASE_TOKEN'; echo $?)"
check "the script merges only through GitHub's auto-merge" "$(
  [ "$(grep -cE '^[^#]*pr merge' "$BUMP")" = 2 ] && grep -q -- 'pr merge "$pr" --disable-auto' "$BUMP" &&
    grep -q -- 'pr merge "$pr" --auto --squash --match-head-commit "$1"' "$BUMP" && ! grep -qE '/merge"|--admin' "$BUMP"; echo $?)"
# A required check that does not run on every pull request would block merges for ever.
check "the two checks to require run on every pull request under their job names" "$(
  grep -qx '  test:' "$SRC/.github/workflows/test.yml" && grep -qx '  title:' "$LINT" &&
    grep -qx '    types: \[opened, edited, synchronize, reopened\]' "$LINT" &&
    ! grep -qE '^ +(paths|paths-ignore|branches-ignore):' "$SRC/.github/workflows/test.yml" "$LINT"; echo $?)"
check "the shipped pin records its source commit" "$(jq -e '.commit | test("^[0-9a-f]{40}$")' "$SRC/$PIN" > /dev/null; echo $?)"

if [ "$fails" = 0 ]; then echo "all mtf-facts-pin-bump checks passed"; else echo "$fails mtf-facts-pin-bump check(s) FAILED"; exit 1; fi
