#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for references/stage-contract.jq of terraform-module-pr-review: the pin grammar,
# pin_diff, the stage file key sets, the owner-decisions file and its pin keys, the live pin, the
# checks classifier and the merge commit title, with a negative self-check that mutates a temp copy of the library. No network.
# Run: tests/stage-contract-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$SRC/tests/helpers/mutations.sh" || { echo "FAIL cannot load the mutation helper"; exit 1; }
SC="$SRC/.agents/skills/terraform-module-pr-review/references/stage-contract.jq" # the library under test
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/stage-contract-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fails=0
check() { if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
[ -f "$SC" ] || { echo "FAIL no $SC"; exit 1; }
JL() { jq -L "$(dirname "$SC")" "$@"; } # the library under test; the self-check swaps in a mutated copy
INC='include "stage-contract";'

S40=0123456789abcdef0123456789abcdef01234567
B40=89abcdef0123456789abcdef0123456789abcdef
M40=fedcba9876543210fedcba9876543210fedcba98
PIN="$(jq -c -n --arg h "$S40" --arg b "$B40" --arg m "$M40" '{target: "o/r#7", number: 7, base_repo: "o/r", head_repo: "f/r",
  base_ref: "main", head_ref: "fix/x", head_sha: $h, base_sha: $b, merge_base: $m}')"

# pin_ok on a pin edited by a jq filter: prints true or false.
pok() { JL -r -n --argjson p "$PIN" "$INC \$p | $1 | pin_ok"; }

[ "$(pok .)" = true ]; check "pin_ok accepts the fixture pin" $?
[ "$(pok '. + {run_id: "r1", skill_version: "0.8.0", diff_hash: "abc"}')" = true ]; check "pin_ok accepts the information keys" $?
[ "$(pok '.head_repo = null')" = true ]; check "pin_ok accepts a null head_repo (a deleted fork)" $?
for k in target number base_repo head_repo base_ref head_ref head_sha base_sha merge_base; do
  [ "$(pok "del(.$k)")" = false ]; check "pin_ok rejects a missing $k" $?
done
[ "$(pok '. + {extra: 1}')" = false ]; check "pin_ok rejects an extra key" $?
[ "$(pok '.head_sha = (.head_sha | .[0:39])')" = false ]; check "pin_ok rejects a 39-char SHA" $?
[ "$(pok '.head_sha = (.head_sha | ascii_upcase)')" = false ]; check "pin_ok rejects an upper-case SHA" $?
[ "$(pok '.merge_base = ""')" = false ]; check "pin_ok rejects an empty merge base" $?
[ "$(pok '.head_ref = "fix x"')" = false ]; check "pin_ok rejects a ref with a space" $?
[ "$(pok '.base_ref = "a..b"')" = false ]; check "pin_ok rejects a ref with .." $?
[ "$(pok '.base_repo = "o/r/x"')" = false ]; check "pin_ok rejects a bad repo" $?
[ "$(pok '.number = "7"')" = false ]; check "pin_ok rejects a string number" $?
[ "$(pok '.number = 8')" = false ]; check "pin_ok rejects a target that names another number" $?
[ "$(pok '.run_id = 5')" = false ]; check "pin_ok rejects a non-string information key" $?
[ "$(JL -r -n "$INC [] | pin_ok")" = false ]; check "pin_ok rejects a non-object" $?

# pin_diff
pd() { JL -r -n --argjson p "$PIN" --argjson l "$1" "$INC \$p | pin_diff(\$l)"; }
[ "$(pd "$PIN")" = null ]; check "pin_diff is null for an identical pin" $?
[ "$(pd "$(jq -c '.base_ref = "release"' <<< "$PIN")")" = base_ref ]; check "pin_diff names a retargeted base ref with equal SHAs" $?
[ "$(pd "$(jq -c '.head_sha = "'"$B40"'" | .base_ref = "x"' <<< "$PIN")")" = base_ref ]; check "pin_diff names the first differing key in pin order" $?
[ "$(pd "$(jq -c '. + {run_id: "other"}' <<< "$PIN")")" = null ]; check "pin_diff ignores the information keys" $?
[ "$(pd "$(jq -c 'del(.merge_base)' <<< "$PIN")")" = merge_base ]; check "pin_diff names a key the live pin lacks" $?

# stage_ok
PLAN="$(jq -c -n --argjson p "$PIN" '{kind: "review-plan", schema: 1, pin: $p, verdict: "approve", proposed_event: "APPROVE", findings: [],
  read_at: "2026-11-10T00:00:00Z", handover_block: "x", module_prefix: "", module_profile: "terraform-aws-modules", reviewer_id: "r"}')"
APPLIED="$(jq -c -n --argjson p "$PIN" --arg h "$S40" '{kind: "applied", schema: 1, pin: $p, new_sha: $h, plan_head_sha: $h, round_verdict: "clean"}')"
sok() { JL -r -n --argjson s "$1" "$INC \$s | $2 | stage_ok(\"$3\")"; }
[ "$(sok "$PLAN" . review-plan)" = true ]; check "stage_ok accepts a review-plan file" $?
[ "$(sok "$APPLIED" . applied)" = true ]; check "stage_ok accepts an applied file" $?
[ "$(sok "$APPLIED" . review-plan)" = false ]; check "stage_ok(review-plan) rejects kind applied" $?
[ "$(sok "$PLAN" . applied)" = false ]; check "stage_ok(applied) rejects kind review-plan" $?
[ "$(sok "$PLAN" '.schema = 2' review-plan)" = false ]; check "stage_ok rejects schema 2" $?
[ "$(sok "$PLAN" '.schema = "1"' review-plan)" = false ]; check "stage_ok rejects a string schema" $?
[ "$(sok "$PLAN" '. + {x: 1}' review-plan)" = false ]; check "stage_ok rejects an unknown field" $?
[ "$(sok "$PLAN" 'del(.reviewer_id)' review-plan)" = false ]; check "stage_ok rejects a missing field" $?
[ "$(sok "$PLAN" '.pin.head_sha = "x"' review-plan)" = false ]; check "stage_ok rejects an invalid pin" $?
[ "$(sok "$PLAN" . other)" = false ]; check "stage_ok rejects an unknown kind" $?

# live_pin: the pin of a pulls GET object plus the merge base
PR="$(jq -c -n --arg h "$S40" --arg b "$B40" '{number: 7, base: {ref: "main", sha: $b, repo: {full_name: "o/r"}}, head: {ref: "fix/x", sha: $h, repo: {full_name: "f/r"}}}')"
[ "$(JL -c -n --argjson pr "$PR" --arg m "$M40" "$INC {pr: \$pr, merge_base: \$m} | live_pin")" = "$PIN" ]; check "live_pin builds the pin from a pull request read" $?
[ "$(JL -r -n --argjson pr "$(jq -c '.head.repo = null' <<< "$PR")" --arg m "$M40" "$INC {pr: \$pr, merge_base: \$m} | live_pin | pin_ok")" = true ]; check "live_pin of a deleted fork is a valid pin" $?

# checks_class: moved from fix-run.jq, unchanged
cc() { JL -r -n --argjson x "$1" "$INC \$x | checks_class | .class"; }
[ "$(cc '{"ok": false, "runs": [], "statuses": [], "pinned_total": 0}')" = "not finished" ]; check "checks_class: a failed read is not finished" $?
[ "$(cc '{"ok": true, "runs": [], "statuses": [], "pinned_total": 0}')" = passing ]; check "checks_class: no checks and none at the pinned head passes" $?
[ "$(cc '{"ok": true, "runs": [{"name": "a", "id": 1, "status": "completed", "conclusion": "success"}], "statuses": [], "pinned_total": 1}')" = passing ]; check "checks_class: a successful run passes" $?
[ "$(cc '{"ok": true, "runs": [{"name": "a", "id": 1, "status": "completed", "conclusion": "failure"}], "statuses": [], "pinned_total": 1}')" = "not finished" ]; check "checks_class: a failed run is not finished" $?
t_waiting() { [ "$(JL -r -n "$INC"' {ok: true, pinned_total: 1, runs: [{name: "b", id: 1, status: "completed", conclusion: "failure"}, {name: "q", id: 2, status: "queued", conclusion: null}, {name: "a", id: 3, status: "completed", conclusion: "success"}, {name: "r", id: 4, status: "in_progress", conclusion: null}], statuses: [{context: "s", id: 1, state: "pending"}, {context: "e", id: 2, state: "error"}]}
  | ., (.runs |= .[1:] | .statuses |= .[:1]) | checks_class | "\(.class), \(.reason)"')" = "$(printf 'not finished, not passing: b, e; still running: q, r, s\nnot finished, still running: q, r, s')" ]; }
t_waiting; check "checks_class: a check still queued or running is not named with those that failed" $?

# commit_title
ct() { JL -c -n --arg t "$1" "$INC \$t | commit_title(7)"; }
[ "$(ct $'feat: x\a\n  y')" = '{"title":"feat: x y (#7)","cut":false}' ]; check "commit_title strips controls and collapses whitespace" $?
LONG="$(printf 'a%.0s' $(seq 1 90))"
[ "$(ct "$LONG")" = "{\"title\":\"$(printf 'a%.0s' $(seq 1 72)) (#7)\",\"cut\":true}" ]; check "commit_title cuts a 90-char title to 72 and flags it" $?
[ "$(ct "$(printf 'a%.0s' $(seq 1 72))" | jq -r .cut)" = false ]; check "commit_title does not flag a 72-char title" $?
[ "$(ct $'feat: x\ny')" = '{"title":"feat: x y (#7)","cut":false}' ]; check "commit_title turns a newline into a space" $?
[ "$(ct "$(printf 'a%.0s' $(seq 1 71)) bcd")" = "{\"title\":\"$(printf 'a%.0s' $(seq 1 71)) (#7)\",\"cut\":true}" ]; check "commit_title trims a trailing space after the cut" $?
for cp in 200B 200C 200D 200E 200F 202A 202B 202C 202D 202E 2066 2067 2068 2069; do
  [ "$(JL -c -n --arg cp "$cp" "$INC \"a\" + ([\$cp | explode | map(if . < 65 then . - 48 else . - 55 end) | reduce .[] as \$d (0; . * 16 + \$d)] | implode) + \"b\" | commit_title(7)")" = '{"title":"ab (#7)","cut":false}' ]
  check "commit_title strips U+$cp" $?
done

# owner-decisions: the file the pull request fix writes after its push (stage-contract.md, Owner decisions)
DEC='{"rule_id": "scope.boundary", "file": "modules/x/main.tf", "address": "resource \"aws_sns_topic\" \"this\"", "severity": "HIGH",
  "choice": "keep it", "keep": ["aws_sns_topic.this"], "remove": [], "round": 1}'
OD="$(jq -c -n --argjson p "$PIN" --argjson d "$DEC" '{kind: "owner-decisions", schema: 1, pin: $p, user_id: 5, decisions: [$d]}')"
odk() { JL -r -n --argjson s "$OD" "$INC \$s | $1 | owner_decisions_ok"; }
dk() { odk ".decisions[0] |= ($1)"; }
[ "$(sok "$OD" . owner-decisions)" = true ] && [ "$(odk .)" = true ]; check "owner_decisions_ok accepts the fixture file" $?
[ "$(sok "$OD" . review-plan)" = false ] && [ "$(sok "$PLAN" . owner-decisions)" = false ]; check "stage_ok keeps owner-decisions and review-plan apart" $?
[ "$(odk '.decisions = []')" = true ]; check "owner_decisions_ok accepts a file with no decision" $?
[ "$(odk '. + {note: "x"}')" = false ]; check "owner_decisions_ok rejects an unknown top-level key" $?
[ "$(odk '.schema = 2')" = false ]; check "owner_decisions_ok rejects schema 2" $?
[ "$(odk '.pin.head_sha = "x"')" = false ]; check "owner_decisions_ok rejects an invalid pin" $?
[ "$(odk '.user_id = "5"')" = false ] && [ "$(odk '.user_id = 0')" = false ] && [ "$(odk '.user_id = 1.5')" = false ]
check "owner_decisions_ok rejects a user id that is no integer from 1" $?
[ "$(odk '.decisions = [range(21) as $i | .decisions[0]]')" = false ] && [ "$(odk '.decisions = [range(20) as $i | .decisions[0]]')" = true ]
check "owner_decisions_ok takes 20 decisions and rejects 21" $?
[ "$(dk '. + {extra: 1}')" = false ] && [ "$(dk 'del(.round)')" = false ]; check "a decision with an extra or a missing key is rejected" $?
[ "$(dk '.rule_id = "other.rule"')" = false ] && [ "$(dk '.rule_id = "scope."')" = false ] && [ "$(dk '.rule_id = "structure.grouping"')" = true ]
check "a decision's rule_id has one of the prefixes of a finding" $?
for bad in '"/etc/x"' '"a/../b"' '"../b"' '"a//b"' '"a/"' '""' '"a\\b"' '"a`b"' '"a\nb"' '("a" * 301)'; do
  [ "$(dk ".file = $bad")" = false ] || { check "a decision's file $bad is rejected" 1; continue; }
done
check "a decision's file is one plain repository-relative path" "$([ "$(dk '.file = "."')" = true ] && [ "$(dk '.file = "a b/c.tf"')" = true ]; echo $?)"
[ "$(dk '.address = ""')" = true ] && [ "$(dk '.address = "variable \"a\""')" = true ] && [ "$(dk '.address = "locals"')" = true ] &&
  [ "$(dk '.address = "aws_sns_topic.this"')" = false ] && [ "$(dk '.address = "resource \"a\""')" = false ] &&
  [ "$(dk '.address = "resource \"a`\" \"b\""')" = false ] && [ "$(dk '.address = null')" = false ]
check "a decision's address is a block address or empty" $?
[ "$(dk '.severity = "INFO"')" = false ]; check "a decision's severity is one of the four" $?
[ "$(dk '.choice = ""')" = false ] && [ "$(dk '.choice = "a\nb"')" = false ] && [ "$(dk '.choice = ("x" * 1001)')" = false ] &&
  [ "$(dk '.choice = ("x" * 1000)')" = true ] && [ "$(dk '.choice = "keep @org/team `x`"')" = true ]
check "a decision's choice is one line of 1 to 1000 characters" $?
[ "$(dk '.keep = "x"')" = false ] && [ "$(dk '.remove = ["a\nb"]')" = false ] && [ "$(dk '.keep = [range(101) | "a"]')" = false ]
check "a decision's keep and remove are lists of at most 100 one-line addresses" $?
[ "$(dk '.round = 0')" = false ] && [ "$(dk '.round = "1"')" = false ] && [ "$(dk '.round = 100')" = false ]; check "a decision's round is an integer from 1 to 99" $?
# owner_pin_diff: the pull request and its head; the base may move after the push
opd() { JL -r -n --argjson p "$PIN" --argjson l "$1" "$INC \$p | owner_pin_diff(\$l)"; }
[ "$(opd "$PIN")" = null ]; check "owner_pin_diff is null for an identical pin" $?
[ "$(opd "$(jq -c '.head_sha = "'"$B40"'"' <<< "$PIN")")" = head_sha ]; check "owner_pin_diff names another head" $?
[ "$(opd "$(jq -c '.target = "o/r#8" | .number = 8' <<< "$PIN")")" = target ]; check "owner_pin_diff names another pull request" $?
[ "$(opd "$(jq -c '.head_ref = "other"' <<< "$PIN")")" = head_ref ] && [ "$(opd "$(jq -c '.head_repo = "g/r"' <<< "$PIN")")" = head_repo ]
check "owner_pin_diff names another head branch or head repository" $?
[ "$(opd "$(jq -c '.base_sha = "'"$S40"'" | .merge_base = "'"$S40"'" | .base_ref = "release"' <<< "$PIN")")" = null ]
check "owner_pin_diff does not read the base branch, its tip or the merge base" $?

# --- Negative self-check: each mutation of a temp copy must make its named case fail. ----------
oc=0
mutate() { # name, perl substitution, case command (run with SC at the copy)
  local d="$TMP/mut-$oc"; oc=$((oc + 1)); mkdir -p "$d"
  mutation_control "$1" eval "$3" || return 1
  cp "$SC" "$d/stage-contract.jq"
  mutate_files "$1" "$2" "${SC%/*}" "$d" stage-contract.jq ||
    { check "self-check: $1 (invalid mutation)" 1; return 1; }
  local SC="$d/stage-contract.jq" before="$fails"
  ( eval "$3" ) > /dev/null 2>&1; local s=$?
  fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
mutate "the extra-key test dropped" 's/  and \(keys - pin_keys - pin_info_keys \| length\) == 0\n//' \
  '[ "$(pok ". + {extra: 1}")" = false ]'
mutate "base_ref dropped from the pin keys" 's/"base_ref", "head_ref", "head_sha"/"head_ref", "head_sha"/' \
  '[ "$(pd "$(jq -c ".base_ref = \"release\"" <<< "$PIN")")" = base_ref ]'
mutate "the SHA length unchecked" 's/\{40\}\$"\);\ndef repo_ok/{39,41}\$");\ndef repo_ok/' \
  '[ "$(pok ".head_sha = (.head_sha | .[0:39])")" = false ]'
mutate "a running check named with those that failed" 's/select\(\.status == "completed" and \(\.conclusion/select((.status != "completed") or (.conclusion/' \
  't_waiting'
mutate "the schema check dropped" 's/  and \.schema == 1\n//' \
  '[ "$(sok "$PLAN" ".schema = 2" review-plan)" = false ]'
mutate "the key-set check dropped" 's/  and \(\(keys \| sort\) == \(stage_keys\[\$kind\] \| sort\)\);/;/' \
  '[ "$(sok "$PLAN" ". + {x: 1}" review-plan)" = false ]'
mutate "the bidi strip dropped" 's/ and \(\(\. >= 8203.*?\| not\)//' \
  '[ "$(JL -c -n "$INC \"a\u202Eb\" | commit_title(7)")" = "{\"title\":\"ab (#7)\",\"cut\":false}" ]'
mutate "the trailing-space trim dropped" 's/\(\$t\[0:72\] \| sub\(" \+\$"; ""\)\)/(\$t[0:72])/' \
  '[ "$(ct "$(printf "a%.0s" $(seq 1 71)) bcd" | jq -r .title)" = "$(printf "a%.0s" $(seq 1 71)) (#7)" ]'
mutate "the title cut dropped" 's/\$t\[0:72\]/\$t/' \
  '[ "$(ct "$LONG")" = "{\"title\":\"$(printf "a%.0s" $(seq 1 72)) (#7)\",\"cut\":true}" ]'

mutate "an owner decision with an extra key taken" 's/  and keys == \["address", "choice", "file", "keep", "remove", "round", "rule_id", "severity"\]\n//' \
  '[ "$(dk ". + {extra: 1}")" = false ]'
mutate "a climbing file taken in an owner decision" 's/\(\^\|\/\)\\\\\.\\\\\.\(\/\|\$\)"\) \| not\)\)\n  and \(\.address/x") | not))\n  and (.address/' \
  '[ "$(dk ".file = \"a/../b\"")" = false ]'
mutate "any rule prefix taken in an owner decision" 's/test\("\^\(compat\|coverage\|structure\|examples\|profile\|scope\|review\|claim\)\\\\\./test("^[a-z]+\\\\./' \
  '[ "$(dk ".rule_id = \"other.rule\"")" = false ]'
mutate "the owner decisions cap dropped" 's/length <= 20 and all\(\.\[\]; owner_decision_ok\)/all(.[]; owner_decision_ok)/' \
  '[ "$(odk ".decisions = [range(21) as \$i | .decisions[0]]")" = false ]'
mutate "the user id of an owner decisions file unchecked" 's/  and \(\.user_id \| type == "number" and \. == floor and \. >= 1 and \. <= 9999999999999\)\n//' \
  '[ "$(odk ".user_id = \"5\"")" = false ]'
mutate "the head left out of the owner pin keys" 's/"head_ref", "head_sha"\];\n# Input: the file/"head_ref"];\n# Input: the file/' \
  '[ "$(opd "$(jq -c ".head_sha = \"$B40\"" <<< "$PIN")")" = head_sha ]'
mutate "the pull request left out of the owner pin keys" 's/def owner_pin_keys: \["target", "number", /def owner_pin_keys: [/' \
  '[ "$(opd "$(jq -c ".target = \"o\/r#8\" | .number = 8" <<< "$PIN")")" = target ]'

if [ "$fails" = 0 ]; then echo "all stage-contract checks passed"; else echo "$fails stage-contract check(s) FAILED"; exit 1; fi
