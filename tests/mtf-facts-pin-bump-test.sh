#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for .github/scripts/mtf-facts-pin-bump.sh with gh and curl stubbed and a local
# bare repository as origin: the release choice and each refusal of its checks, the one pull
# request and its branch, the closed version rule and the rebuild; the merge in a later run and
# each refusal of it; then a negative self-check on mutated copies of the script, and the shape
# of the workflows. No network.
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
  "api $facts/commits/"*) cat "$STUB/commit.${2##*/}"; [ ! -f "$STUB/partial.${2##*/}" ] ;;
  "api $facts/compare/"*...heads/master) cat "$STUB/status" ;;
  "api $facts/compare/"*) echo "$2" >> "$STUB/descend.log"; cat "$STUB/descend" ;;
  "api repos/o/r/pulls?head=o:bot/mtf-facts-pin&state=all&per_page=100") echo "$GH_TOKEN" >> "$STUB/list.token"; cat "$STUB/pulls.json" ;;
  "attestation verify") [ ! -f "$STUB/attest.fail" ] || ! grep -qF -- "$(cat "$STUB/attest.fail")" <<< "$3" || exit 1
    cat "$STUB/subjects.json" ;;
  "pr create") echo "$GH_TOKEN" >> "$STUB/write.token"; echo https://github.com/o/r/pull/7 ;;
  "pr edit") echo "$GH_TOKEN" >> "$STUB/write.token"; [ ! -f "$STUB/edit.fail" ] ;;
  "pr merge") [ "$4" = --disable-auto ] && [ ! -f "$STUB/off.fail" ] ;;
  "api repos/o/r/commits/"*/check-runs\?filter=latest\&per_page=100) s="${2%/check-runs*}"
    [ ! -f "$STUB/moves" ] || git -C "$STUB/../origin" update-ref refs/heads/master refs/heads/bot/mtf-facts-pin
    cat "$STUB/checks.${s##*/}" ;;
  "api repos/o/r/commits/"*/status) s="${2%/status}"; cat "$STUB/combined.${s##*/}" ;;
  "api -X") echo "$GH_TOKEN" >> "$STUB/merge.token"; [ ! -f "$STUB/merge.fail" ] ;;
  *) exit 1 ;;
esac
EOF
# git runs the real one; with $STUB/race, the branch moves just before a push.
cat > "$TMP/bin/git" << EOF
#!/bin/bash
case "\$*" in ls-remote*refs/heads/master) [ ! -f "\$STUB/unreadable" ] || exit 128 ;; esac
case "\$*" in "rev-parse "*"{tree}" | write-tree)
  [ ! -f "\$STUB/tree.empty" ] || exit 0
  [ ! -f "\$STUB/tree.fail" ] || exit 128
  [ ! -f "\$STUB/tree.partial.\$1" ] || { $(command -v git) "\$@"; exit 128; } ;;
esac
case "\${1-}" in rev-list | diff | log) [ ! -f "\$STUB/partial.\$1" ] || { $(command -v git) "\$@"; exit 128; } ;; esac
[ "\${1-}" != push ] || [ ! -f "\$STUB/race" ] || $(command -v git) -C "\$STUB/../origin" update-ref refs/heads/bot/mtf-facts-pin master
exec $(command -v git) "\$@"
EOF
cat > "$TMP/bin/curl" << 'EOF'
#!/bin/bash
o=""; u=""; while [ "$#" -gt 0 ]; do case "$1" in -o) o="$2"; shift ;; https://*) u="$1" ;; esac; shift; done
printf '%s\n' "$u" >> "$STUB/curl.log"
cp "$STUB/assets/${u##*/}" "$o"
EOF
# sha256sum prints nothing with $STUB/nosha; jq takes an empty input as a success, as jq 1.6
# does, with $STUB/oldjq.
cat > "$TMP/bin/sha256sum" << 'EOF'
#!/bin/bash
[ -f "${STUB-}/nosha" ] || exec shasum -a 256 "$@"
EOF
cat > "$TMP/bin/jq" << EOF
#!/bin/bash
[ -f "\${STUB-}/oldjq" ] && [ "\$*" = "-e ." ] && exit 0
exec $(command -v jq) "\$@"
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
merged() { grep '^api -X PUT ' "$STUB/gh.log" || true; }
quiet() { ! called '(create|edit|merge)' && [ -z "$(merged)" ]; } # no write to any pull request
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
t_current() { world; masterpin latest; run; [ "$RC" = 1 ] && grep -q "pinned version 'latest'" "$TMP/err" && ! grep -q modulestf/facts "$STUB/gh.log"; }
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
t_body() { world; run; named "$(remote)" && grep -qF 'merges this by itself in a later run' "$STUB/gh.log" && grep -qF 'convert it to a draft' "$STUB/gh.log"; }
t_body; check "the pull request names the verified commit and says how it is merged and held" $?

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
# The check runs and statuses of the head: green as the job needs them, then a jq filter.
checks() { # [filter over the runs] [sha]
  local h="${2:-$H}"
  jq -n --arg h "$h" '[["test", 11], ["title", 12], ["linux", 13], ["skills-test.sh", 14]]
    | map({name: .[0], id: .[1], head_sha: $h, status: "completed", conclusion: "success", app: {id: 15368}})' |
    jq "${1:-.}" | jq '{total_count: length, check_runs: .}' > "$STUB/checks.$h"
  jq -n --arg h "$h" '{sha: $h, state: "pending", total_count: 0}' > "$STUB/combined.$h"
}
the() { echo "map(if .name == \"$1\" then $2 else . end)"; } # one run changed
ready() { opened; checks "$@"; }
t_current_pr() { ready "$(the test '.status = "in_progress" | .conclusion = null')"; run
  [ "$RC" = 0 ] && says 'waits: the checks of pull request #7 are not all green' && quiet && [ "$(remote)" = "$H" ]; }
t_current_pr; check "leaves a current pull request and its commit alone while CI runs" $?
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

# The merge: in a later run, of the head this run verified again, on current master.
t_merge() { ready; run
  [ "$RC" = 0 ] && says 'merged pull request #7' && [ "$(remote)" = "$H" ] && ! called '(create|edit|merge)' &&
    [ "$(merged)" = "api -X PUT repos/o/r/pulls/7/merge -f sha=$H -f merge_method=squash -f commit_title=$V (#7) -f commit_message=Pins mtf-facts v1.10.0." ] &&
    [ "$(cat "$STUB/merge.token")" = write ] && [ "$(grep -c '^attestation verify ' "$STUB/gh.log")" = 4 ]; }
t_merge; check "merges the verified head by SHA with a fixed subject and body" $?
# merges FILTER: the run merges with those check runs. held FILTER: it waits and writes nothing.
merges() { ready "$1"; run; [ "$RC" = 0 ] && [ -n "$(merged)" ]; }
held() { ready "$1"; run; [ "$RC" = 0 ] && says 'not all green' && quiet; }
t_neutral() { merges "$(the skills-test.sh '.conclusion = "neutral"')" && merges "$(the skills-test.sh '.conclusion = "skipped"')"; }
t_neutral; check "another check may be neutral or skipped" $?
superseded() { echo ". + [.[] | select(.name == \"$1\") | .id = $2 | .conclusion = \"cancelled\"]"; }
t_superseded() { merges "$(superseded title 2)"; }
t_superseded; check "a cancelled run does not count once a newer one of its name passed" $?
t_cancelled_later() { held "$(superseded title 99)"; }
t_cancelled_later; check "a cancelled run newer than the passed one holds it" $?
t_cancelled_elsewhere() { held "$(superseded title 2) | map(if .id == 2 then .head_sha = \"0\" else . end)"; }
t_cancelled_elsewhere; check "a cancelled run of another commit holds it" $?
t_old_failure() { held '. + [.[] | select(.name == "title") | .id = 2 | .conclusion = "failure"]'; }
t_old_failure; check "a failed run of the same name from another workflow run holds it" $?
for n in test title linux; do
  held "map(select(.name != \"$n\"))"; check "holds without the $n check" $?
  held "$(the $n '.conclusion = "skipped"')"; check "holds a skipped $n" $?
  held "$(the $n '.conclusion = "cancelled"')"; check "holds a cancelled $n" $?
  held "$(the $n '.app.id = 1')"; check "holds $n from another app" $?
done
t_no_linux() { held 'map(select(.name != "linux"))'; }
t_skipped() { held '. + [.[] | select(.name == "linux") | .id = 99 | .conclusion = "skipped"]'; }
t_skipped; check "holds a skipped linux run beside a passed one" $?
t_other_app() { held "$(the test '.app.id = 1')"; }
t_failed() { held "$(the skills-test.sh '.conclusion = "failure"')"; }
t_failed; check "holds on any other failed check" $?
t_pending() { held "$(the skills-test.sh '.status = "in_progress"')"; }
t_pending; check "holds on any other pending check" $?
t_wrong_sha() { held "$(the skills-test.sh '.head_sha = "0"')"; }
t_wrong_sha; check "holds on a check run of another commit" $?
t_short_page() { ready; jq '.total_count += 1' "$STUB/checks.$H" > "$STUB/p" && mv "$STUB/p" "$STUB/checks.$H"; run; [ "$RC" = 0 ] && quiet; }
t_short_page; check "holds when not every check run was read" $?
status() { ready; jq --arg s "$1" '.state = $s | .total_count = 1' "$STUB/combined.$H" > "$STUB/p" && mv "$STUB/p" "$STUB/combined.$H"; run; }
t_status() { status failure; [ "$RC" = 0 ] && quiet && status pending && quiet; }
t_status; check "holds on a failed or pending commit status" $?
status success; check "merges with a passed commit status" "$([ -n "$(merged)" ]; echo $?)"
t_unread_checks() { ready; rm "$STUB/checks.$H"; run; [ "$RC" = 1 ] && grep -q 'cannot read the checks' "$TMP/err" && quiet; }
t_unread_checks; check "fails the run when the check runs cannot be read" $?
t_unread_status() { ready; rm "$STUB/combined.$H"; run; [ "$RC" = 1 ] && grep -q 'cannot read the checks' "$TMP/err" && quiet; }
t_unread_status; check "fails the run when the statuses cannot be read" $?
set_pr() { jq ".[0] |= ($1)" "$STUB/pulls.json" > "$STUB/p" && mv "$STUB/p" "$STUB/pulls.json"; }
t_draft_held() { ready; set_pr '.draft = true'; run; [ "$RC" = 0 ] && says 'is a draft' && quiet; }
t_draft_held; check "does not merge a draft" $?
t_master_moves() { ready; touch "$STUB/moves"; run; [ "$RC" = 0 ] && says 'master moved during this run' && quiet; }
t_master_moves; check "does not merge when master moves during the run" $?
t_master_unread() { ready; touch "$STUB/unreadable"; run; [ "$RC" = 1 ] && grep -q 'cannot read master' "$TMP/err" && quiet; }
t_master_unread; check "fails the run when master cannot be read before the merge" $?
t_behind_green() { ready; advance; checks; run; [ "$RC" = 0 ] && says 'pushed v1.10.0' && [ -z "$(merged)" ]; }
t_behind_green; check "rebuilds a branch behind master and does not merge it in the same run" $?
t_no_longer_verified() { ready; echo tampered >> "$STUB/assets/mtf-facts_v1.10.0_linux_amd64"; run; [ "$RC" = 1 ] && quiet; }
t_no_longer_verified; check "does not merge a release that no longer verifies" $?
t_pin_changed() { ready; assets v1.10.0 rebuilt; run; [ "$RC" = 1 ] && grep -q 'is not master with the pin verified now' "$TMP/err" && quiet && [ "$(remote)" = "$H" ]; }
t_pin_changed; check "does not merge or replace a pin that differs from the one verified now" $?
t_mode() { # the verified bytes with another file mode, named as verified in the text
  opened; G checkout -q -B edit "$H"; chmod +x "$TMP/clone/$PIN"; G add -A; T commit -q --amend --no-edit
  G push -qf origin HEAD:refs/heads/bot/mtf-facts-pin; H="$(remote)"; text "Verified for commit $H: a"; checks; run
  [ "$RC" = 1 ] && grep -q 'is not master with the pin verified now' "$TMP/err" && quiet && [ "$(remote)" = "$H" ]
}
t_mode; check "does not merge the verified bytes under another file mode" $?
t_newer_no_merge() { ready; later_release; run; [ "$RC" = 0 ] && says 'pushed v1.11.0' && [ -z "$(merged)" ]; }
t_newer_no_merge; check "does not merge the older bump once a newer release came" $?
t_refused() { ready; touch "$STUB/merge.fail"; run
  [ "$RC" = 1 ] && grep -q 'not retried' "$TMP/err" && [ "$(merged | wc -l)" -eq 1 ]; }
t_refused; check "a refused merge fails the run and is not retried" $?

# A comparison never passes on two reads that failed or printed nothing.
t_tree() { ready; touch "$STUB/tree.$1"; run; [ "$RC" = 1 ] && grep -q 'cannot read the tree' "$TMP/err" && quiet; }
t_trees_fail() { t_tree fail; }
t_trees_fail; check "does not merge when both tree reads fail" $?
t_trees_empty() { t_tree empty; }
t_trees_empty; check "does not merge when both tree reads print nothing" $?
t_head_partial() { t_tree partial.rev-parse; }
t_head_partial; check "does not merge when the head's tree read fails after its answer" $?
t_want_partial() { t_tree partial.write-tree; }
t_want_partial; check "does not merge when building the expected tree fails after its answer" $?
# A read that printed the right answer and then failed does not pass either.
t_partial() { ready; touch "$STUB/partial.$1"; run; [ "$RC" = 1 ] && grep -qF "$2" "$TMP/err" && quiet; }
t_tag_partial() { t_partial v1.2.0 'cannot resolve the tag v1.2.0'; }
t_tag_partial; check "does not merge when the pinned tag's read fails after its answer" $?
t_parents_partial() { t_partial rev-list 'cannot read the parents'; }
t_parents_partial; check "does not merge when the parents' read fails after its answer" $?
t_diff_partial() { t_partial diff 'cannot read the files'; }
t_diff_partial; check "does not merge when the changed files' read fails after its answer" $?
t_log_partial() { t_partial log 'cannot read the subject'; }
t_log_partial; check "does not merge when the subject's read fails after its answer" $?
t_no_draft() { ready; set_pr 'del(.draft)'; run; [ "$RC" = 0 ] && says 'is a draft, or that cannot be read' && quiet; }
t_no_draft; check "does not merge a pull request whose draft state cannot be read" $?
t_unhashed() { # no hash at all, and a SHA256SUMS that lists none either
  world; touch "$STUB/nosha"
  for p in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do echo "  mtf-facts_v1.10.0_$p"; done > "$STUB/assets/SHA256SUMS"
  run; kept && grep -q 'cannot hash' "$TMP/err"
}
t_unhashed; check "does not compare a missing hash with a missing hash" $?
t_old_jq() { ready; touch "$STUB/oldjq"; run; [ "$RC" = 1 ] && grep -q 'jq 1.7' "$TMP/err" && quiet && [ ! -e "$STUB/curl.log" ]; }
t_old_jq; check "refuses a jq that takes an empty reply as a success" $?

# An auto-merge request is turned off before anything can refuse.
armed() { ready; set_pr '.auto_merge = {merge_method: "squash"}'; }
disarmed() { grep -qx 'pr merge 7 --disable-auto' "$STUB/gh.log"; }
t_disarm_idle() { armed; releases <<< "$(rel v1.2.0)"; run; [ "$RC" = 0 ] && disarmed; }
t_disarm_idle; check "turns auto-merge off when there is nothing to do" $?
t_disarm_unlisted() { armed; rm "$STUB/releases.json"; run; [ "$RC" = 1 ] && disarmed; }
t_disarm_unlisted; check "turns auto-merge off when the releases cannot be listed" $?
t_disarm_refusal() { armed; echo linux > "$STUB/attest.fail"; run; [ "$RC" = 1 ] && disarmed && [ -z "$(merged)" ]; }
t_disarm_refusal; check "turns auto-merge off when the release no longer verifies" $?
t_disarm_failed() { armed; touch "$STUB/off.fail"; run; [ "$RC" = 1 ] && grep -q 'cannot turn auto-merge off' "$TMP/err" && [ -z "$(merged)" ]; }
t_disarm_failed; check "stops when auto-merge cannot be turned off" $?

t_disarm_old_jq() { armed; echo linux > "$STUB/attest.fail"; touch "$STUB/oldjq"; run
  [ "$RC" = 1 ] && disarmed && grep -q 'jq 1.7' "$TMP/err" && [ -z "$(merged)" ]; }
t_disarm_old_jq; check "turns auto-merge off before it refuses an old jq" $?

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
mutate "a second commit taken as ours" 's/\[\[ -n \$parent && -z \$more \]\] && git merge-base --is-ancestor "\$parent" "\$base" &&\n    \[ "\$changed"[^\n]*\n/true \&\&\n/' t_extra_commit
mutate "another file taken as ours" 's/    \[ "\$changed" = "\$PIN" \] &&\n//' t_other_file
mutate "another subject taken as ours" 's/ &&\n    \[\[ \$was =~[^\n]*\|\|\n/ ||\n/' t_subject
mutate "a parent off master taken" 's/ && git merge-base --is-ancestor "\$parent" "\$base"//' t_parent
mutate "no rebuild on a moved master" 's/ && \[ "\$parent" = "\$base" \]//' t_rebase
mutate "no rebuild for a newer release" 's/ && \[ "\$was" = "\$subject" \]//' t_newer_came
mutate "a plain force push" 's/--force-with-lease=refs\/heads\/\$BRANCH:\$old/--force/' t_lease
mutate "the draft check of the release dropped" 's/die "\$version is a draft or a prerelease"/true/' t_turned_draft
mutate "a current branch replaced" 's/if \[ "\$same" = true \]; then/if false; then/' t_current_branch
mutate "an amended head taken" 's/  \[ "\$named" = "\$old" \] \|\|\n[^\n]*\n/  true\n/' t_amended
mutate "a branch with no pull request overwritten" 's/  die "stops: no open or closed pull request[^\n]*\n/  true\n/' t_behind_no_pr
mutate "a closed pull request's head not taken" 's/any\(\.\[\]; \.state == "closed"/any(.[]; .state == "none"/' t_closed_then_newer
mutate "any closed pull request taken as naming the head" 's/ and\n    \(\.body \/\/ "" \| test\([^\n]*\)\)\)\x27/)\x27/' t_amended_closed
mutate "a stop that needs a person exits 0" 's/(\ndie\(\) \{[^\n]*)exit 1; \}/$1exit 0; }/' t_behind_no_pr
mutate "another pin opened as verified" 's/if \[ "\$same" = true \]; then/if is_current; then/' t_other_pin
mutate "only the pin bytes compared" 's/\[ "\$have" != "\$want" \] \|\| same=true/! git show "\$old:\$PIN" | cmp -s - "\$TMPD\/pin.json" || same=true/' t_mode
mutate "two empty tree ids taken as equal" 's/  \[\[ -n \$have && -n \$want \]\] \|\|[^\n]*\n//' t_trees_empty
mutate "a failed read of the head's tree ignored" 's/(rev-parse --verify "\$old\^\{tree\}"\)") \|\| die "[^"]*"/$1 || :/' t_head_partial
mutate "a failed build of the expected tree ignored" 's/(want="\$\(expected_tree\)") \|\| die "[^"]*"/$1 || :/' t_want_partial
mutate "a failed tag read compared" 's/(tag="\$\(commit_of "\$current"\)")/$1 || :/' t_tag_partial
mutate "a failed parents read taken" 's/(git rev-list --parents -n 1 "\$old"\)") \|\| die "[^"]*"/$1 || :/' t_parents_partial
mutate "a failed files read taken" 's/(git diff --no-renames --name-only "\$parent" "\$old"\)") \|\| die "[^"]*"/$1 || :/' t_diff_partial
mutate "a failed subject read taken" 's/(git log -1 --format=%s "\$old"\)") \|\| die "[^"]*"/$1 || :/' t_log_partial
mutate "a missing hash compared" 's/    \[\[ \$hash =~[^\n]*\n//' t_unhashed
mutate "an old jq refused before auto-merge is off" 's/(# Before anything can refuse.*?\ndone\n)((?:# jq 1\.6[^\n]*\n)! jq -e[^\n]*\n)/$2$1/s' t_disarm_old_jq
mutate "an old jq accepted" 's/! jq -e \. < \/dev\/null[^\n]*\n//' t_old_jq
mutate "an unreadable draft state merged" 's/\[ "\$draft" = false \]/[ "\$draft" != true ]/' t_no_draft
mutate "the verified commit not named" 's/Verified for commit \$1:/Verified:/' t_body
mutate "the merge not bound to the head" 's/ -f sha="\$1"//' t_merge
mutate "the squash text left to the pull request" 's/ -f commit_title="[^"]*" -f commit_message="[^"]*"//' t_merge
mutate "a required check not needed" 's/"test", "title", "linux"\] as \$need/"test", "title"] as \$need/' t_no_linux
mutate "a skipped required check taken" 's/\(\.name \| IN\(\$need\[\]\) \| not\) and //' t_skipped
mutate "a check of any app taken" 's/ and \.app\.id == 15368//' t_other_app
mutate "a failed check ignored" 's/all\(\$r\[\]; passed or superseded\)/true/' t_failed
mutate "any cancelled run superseded" 's/ and \.id > \$c\.id//' t_cancelled_later
mutate "a failed run superseded" 's/\.conclusion == "cancelled" and //' t_old_failure
mutate "a pending check taken" 's/\.status == "completed" and \(\.conclusion/true and (.conclusion/' t_pending
mutate "a check of another commit taken" 's/\.head_sha == \$sha and //' t_wrong_sha
mutate "a partial list of checks taken" 's/\.total_count == \(\$r \| length\) and //' t_short_page
mutate "a commit status ignored" 's/\.total_count == 0 or \.state == "success"/true/' t_status
mutate "unreadable check runs taken as not green" 's/die "cannot read the checks of[^"]*"/true/g' t_unread_checks
mutate "a draft merged" 's/  \[ "\$draft" = false \] \|\|[^\n]*\n//' t_draft_held
mutate "a moved master not read again" 's/  \[ "\$\{head%[^\n]*\n//' t_master_moves
mutate "an unreadable master read as moved" 's/die "cannot read master[^"]*"/head=/' t_master_unread
mutate "the check filter left to the default" 's/filter=latest&//' t_merge
mutate "a cancelled run of another commit superseded" 's/\| \.head_sha == \$sha and \.conclusion == "cancelled"/| .conclusion == "cancelled"/' t_cancelled_elsewhere
mutate "a changed pin not refused" 's/die "stops: the commit on[^"]*"/true/' t_pin_changed
mutate "a refused merge taken as done" 's/die "the merge of[^"]*"/true/' t_refused
mutate "auto-merge left on" 's/own pr merge "\$n" --disable-auto/true/' t_disarm_idle
mutate "a failed disable ignored" 's/die "cannot turn auto-merge off[^"]*"/true/' t_disarm_failed

# The workflow: pinned actions, nothing at the top level, the secret only in its environment,
# and one step of the script per run.
check "the workflow pins every action by SHA, grants nothing by default and uses release-automation" "$(
  [ "$(grep -cE '^ +(- )?uses:' "$WF")" = "$(grep -cE 'uses: [^@]+@[0-9a-f]{40} # v' "$WF")" ] &&
    grep -qx 'permissions: {}' "$WF" && grep -qx '    environment: release-automation' "$WF" &&
    [ "$(grep -c 'mtf-facts-pin-bump.sh$' "$WF")" = 1 ] &&
    ! grep -E 'secrets\.' "$WF" | grep -qv 'secrets\.RELEASE_TOKEN'; echo $?)"
check "the script merges only through the merge API, and arms nothing" "$(
  [ "$(grep -cE '^[^#]*/merge"' "$BUMP")" = 1 ] && [ "$(grep -cE '^[^#]*pr merge' "$BUMP")" = 1 ] &&
    ! grep -qE -- '--auto([ "]|$)|--admin|enablePullRequestAutoMerge' "$BUMP"; echo $?)"
W="$SRC/.github/workflows"
check "the workflow may read the check runs and statuses" "$(
  grep -qx '      checks: read' "$WF" && grep -qx '      statuses: read' "$WF"; echo $?)"
# Each check the job needs must exist by that name and report on every pin bump.
check "test and title run on every pull request, and ladder live's linux on every pin bump" "$(
  grep -qx '  test:' "$W/test.yml" && grep -qx '  title:' "$W/pr-title-lint.yml" && grep -qx '  linux:' "$W/ladder-live.yml" &&
    ! grep -qE '^ +(paths|paths-ignore|branches-ignore):' "$W/test.yml" "$W/pr-title-lint.yml" &&
    [ "$(grep -cx "      - ${PIN%/*}/mtf-facts-\*" "$W/ladder-live.yml")" = 2 ]; echo $?)"
check "the shipped pin records its source commit" "$(jq -e '.commit | test("^[0-9a-f]{40}$")' "$SRC/$PIN" > /dev/null; echo $?)"

if [ "$fails" = 0 ]; then echo "all mtf-facts-pin-bump checks passed"; else echo "$fails mtf-facts-pin-bump check(s) FAILED"; exit 1; fi
