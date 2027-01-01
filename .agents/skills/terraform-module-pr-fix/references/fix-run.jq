# fix-run.jq: the decision functions of terraform-module-pr-fix, as write-path.md states them.
# Each one is pure: it reads only the JSON it is given. fix-run.sh and tests/pr-fix-test.sh
# include this file with `jq -L <dir> -L <pr-review references> 'include "fix-run"; ...'`. The
# pin grammar (sha_ok, repo_ok, ref_ok) and checks_class live in the pr-review skill's
# stage-contract.jq, which this file includes.

include "stage-contract";

# Text from the host or a model on its way to a terminal: control and direction characters become "?".
def shown: gsub("[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]"; "?");

# --- Identity --------------------------------------------------------------------------------

# A canonical positive decimal id: a JSON integer of at least 1. A string is never one, so no
# coercion can make "12" equal 12.
def canon: type == "number" and . == floor and . >= 1 and . <= 9007199254740991;
def same_id($a; $b): ($a | canon) and ($b | canon) and $a == $b;
def is_bot: (.user.type == "Bot") or ((.user.login | type) == "string" and (.user.login | endswith("[bot]")));

# Origins, in the order written: self, bot, change-author, maintainer, other.
def origin($tok; $author):
  if same_id(.user.id; $tok) then "self"
  elif is_bot then "bot"
  elif same_id(.user.id; $author) then "change-author"
  elif (.author_association | IN("OWNER", "MEMBER", "COLLABORATOR")) then "maintainer"
  else "other" end;
# The origin the maintainer's feedback set takes: the same order without self.
def role($author):
  if is_bot then "bot"
  elif same_id(.user.id; $author) then "change-author"
  elif (.author_association | IN("OWNER", "MEMBER", "COLLABORATOR")) then "maintainer"
  else "other" end;

# --- Write path ------------------------------------------------------------------------------

def bool_ok: type == "boolean";
def push_perm: type == "object" and (.push == true or .maintain == true or .admin == true);

# The merge base check: the compare read's sha against `git merge-base --all` in the fix clone.
def merge_base_check:
  if (.compare | sha_ok | not) then {ok: false, reason: "the compare read gave no merge base"}
  elif (.local | length) == 0 then {ok: false, reason: "the fix clone has no merge base"}
  elif (.local | length) > 1 then {ok: false, reason: "the fix clone has several merge bases"}
  elif .local[0] != .compare then {ok: false, reason: "the compare read and the fix clone disagree"}
  else {ok: true, reason: "one merge base", sha: .compare} end;

# The fields the write path reads, each of its type; a missing one is unknown.
def unknown_fields:
  .pr as $p | .base_repo as $b | .head_repo as $h |
  [ (if ($p.state | type) != "string" then "pr.state" else empty end),
    (if ($p.merged | bool_ok | not) then "pr.merged" else empty end),
    (if ($p.draft | bool_ok | not) then "pr.draft" else empty end),
    (if ($p.maintainer_can_modify | bool_ok | not) then "pr.maintainer_can_modify" else empty end),
    (if ($p.head.sha | sha_ok | not) then "pr.head.sha" else empty end),
    (if ($p.base.repo.full_name | repo_ok | not) then "pr.base.repo" else empty end),
    (if ($p.user.id | canon | not) then "pr.user.id" else empty end),
    (if ($b.archived | bool_ok | not) then "base.archived" else empty end),
    (if ($b.permissions | type) != "object" then "base.permissions" else empty end),
    (if $p.head.repo != null and (($p.head.repo.full_name | repo_ok | not)
       or ($h.archived | bool_ok | not) or ($h.permissions | type) != "object"
       or ($h.default_branch | type) != "string") then "head.repo" else empty end) ];

# Input {state, merge_base}: merge_base is merge_base_check's output, or null before the clone.
def write_path:
  .state as $s | .merge_base as $m | $s.pr as $p |
  [ (if ($s.failed | length) > 0 then "a read failed: " + ($s.failed | join(", ")) else empty end),
    (if ($s.token.id | canon) and $s.token.type == "User"
        and ($s.token.login | type) == "string" and ($s.token.login | test("^[A-Za-z0-9][A-Za-z0-9-]{0,38}$"))
     then empty else "the token user is not a person" end),
    (if $s.ci != false then "a CI environment is set" else empty end),
    (($s | unknown_fields) as $u | if ($u | length) > 0 then "a field is unknown: " + ($u | join(", ")) else empty end),
    (if $p.head.repo == null then "the head repository is gone" else empty end),
    (if ($p.head.ref | ref_ok | not) then "the head ref is missing" else empty end),
    (if $s.base_repo.archived == true or $s.head_repo.archived == true then "a repository is archived" else empty end),
    (if $p.state != "open" or $p.merged != false then "the pull request is closed or merged" else empty end),
    (if $m == null then "the merge base is not checked yet"
     elif $m.ok != true then "the merge base is not exactly one: " + ($m.reason // "unknown") else empty end) ] as $why |
  if ($why | length) > 0 then {path: "render-only", reasons: $why}
  else
    $p.head.repo.full_name as $dest |
    { dest: {repo: $dest, url: "https://github.com/\($dest).git", ref: $p.head.ref, expected_sha: $p.head.sha},
      flags: {draft: $p.draft, default_branch: ($p.head.ref == $s.head_repo.default_branch)} } +
    if ($s.head_repo.permissions | push_perm) then {path: "A", via: "head-permission", reasons: []}
    elif $dest != $p.base.repo.full_name and $p.maintainer_can_modify == true and ($s.base_repo.permissions | push_perm)
    then {path: "A", via: "maintainer-can-modify", reasons: []}
    else {path: "B", reasons: ["the token user cannot push to the head ref"]} end
    | if .path == "A" and $s.commit_identity == null
      then .path = "B" | del(.via) | .reasons = ["no commit identity in the user's git config: patch only"] else . end
  end;

# The fresh read with the pinned run's own facts: token, CI, commit identity and merge base.
def write_path_input($pinned):
  {state: (. + {token: $pinned.state.token, ci: $pinned.state.ci, commit_identity: $pinned.state.commit_identity}),
   merge_base: $pinned.merge_base} | write_path;

# Pre-push: the pinned state against a fresh read. Every reason aborts; comments are not read.
def prepush_abort($pinned; $path):
  . as $f | ($f | write_path_input($pinned)) as $w |
  [ (if ($f.failed | length) > 0 then "a read failed: " + ($f.failed | join(", ")) else empty end),
    (($f | unknown_fields) as $u | if ($u | length) > 0 then "a field is unknown: " + ($u | join(", ")) else empty end),
    (if $f.pr.head.sha != $path.dest.expected_sha then "the head ref moved" else empty end),
    (if $f.pr.state != "open" then "the pull request is not open" else empty end),
    (if $f.pr.merged != false then "the pull request is merged" else empty end),
    (if $f.base_repo.archived != false or $f.head_repo.archived != false then "a repository is archived" else empty end),
    (if $f.pr.head.repo.full_name != $path.dest.repo or $f.pr.head.ref != $path.dest.ref then "the destination changed" else empty end),
    (if $path.via == "maintainer-can-modify" and $f.pr.maintainer_can_modify != true then "maintainer_can_modify is false" else empty end),
    (if $w.path != "A" then "the destination permission is lost" else empty end) ]
  | unique;

# --- Findings, fingerprints and the local verdict ---------------------------------------------

def findings_ok: type == "array" and all(.[]; type == "object"
  and (.id | type == "string" and test("^[A-Za-z0-9._-]{1,32}\\z"))
  and (.rule_id | type == "string" and test("^[a-z]+\\.[a-z0-9-]+\\z"))
  and (.line == null or (.line | type == "number" and . == floor and . >= 0))
  and (.severity | IN("CRITICAL", "HIGH", "MEDIUM", "LOW"))
  and (.file | type == "string" and length > 0 and (test("^/|(^|/)\\.\\.(/|$)") | not))
  and (.summary | type == "string") and (.suggested_fix | type == "string")) and (map(.id) | unique | length) == length;

# The block address of a finding: the first code span of its summary, then of its fix, that is one.
def addr:
  [(.summary // ""), (.suggested_fix // "") | [scan("`([^`]+)`")[0]] | .[]
   | select(test("^(resource|data) \"[^\"]+\" \"[^\"]+\"$|^(variable|output|module) \"[^\"]+\"$|^(locals|terraform)$"))]
  | .[0] // "";
# A block's header as the engine's address: resource "x" "y" as x.y, variable "z" as var.z; anything else as it is.
def dotted: if test("^(resource|data) \"") then capture("^(?<k>[a-z]+) \"(?<t>[^\"]+)\" \"(?<n>[^\"]+)\"$") | (if .k == "data" then "data." else "" end) + "\(.t).\(.n)"
  elif test("^(variable|output|module) \"") then capture("^(?<k>[a-z]+) \"(?<n>[^\"]+)\"$") | (if .k == "variable" then "var" else .k end) + ".\(.n)" else . end;
# (rule_id, repository-relative file, block address or "", severity); never a line.
def fp($prefix):
  [.rule_id, (if $prefix == "" then .file elif .file == "." then $prefix else $prefix + "/" + .file end), addr, .severity];
def open_sev: IN("CRITICAL", "HIGH", "MEDIUM");
def rank: {"LOW": 0, "MEDIUM": 1, "HIGH": 2, "CRITICAL": 3}[.severity];
# Whether a finding may stand for $o: the same first $n of rule, file and block, rated as high or higher.
def like($o; $n): fp("")[0:$n] == ($o | fp("")[0:$n]) and rank >= ($o | rank);
def verdict: if length == 0 then "clean" elif all(.[]; .severity == "LOW") then "nits" else "open" end;
def counts: group_by(.) | map({key: (.[0] | tojson), value: length}) | from_entries;
# The MEDIUM or higher tuples whose count at $now is above their count at $pin.
def introduced($pin; $now):
  ($pin | counts) as $a |
  [$now | counts | to_entries[] | select((.key | fromjson)[3] | open_sev) | select(.value > ($a[.key] // 0))
   | .key | fromjson];
# Multiset difference $a - $b of lists of strings.
def msub($a; $b): ($b | counts) as $c |
  [$a | counts | to_entries[] | .key as $k | (.value - ($c[$k] // 0)) as $n | select($n > 0) | range($n) | $k | fromjson];

# --- The loop --------------------------------------------------------------------------------

def closing: IN("apply", "already-addressed", "duplicate", "reject", "out-of-scope", "no-request");
def decisions: IN("apply", "reject", "unverified", "already-addressed", "duplicate", "out-of-scope", "needs-decision", "unclear", "no-request");
# Input: a disposition table; $items the round's items. Every row names an item of the round and a
# decision, and no-request stands only on a bot's comment: a finding or a person's comment always
# gets a decision that answers it.
def dispositions_ok($items): type == "array" and all(.[]; .item as $i
  | ([$items[] | select(.id == $i)] | first) as $it
  | $it != null and (.decision | decisions) and (.question == null or (.question | type == "string")) and (.decision != "no-request" or ($it.origin == "bot" and $it.source != "finding")));

# Input {history, round, used, limit, verdict, nonactionable}: used is how many rounds edited, limit how many may;
# history is the open set of each reviewed round, round 0 or the final review first, each a list of strings (a fingerprint as JSON text, or "item:<id>").
def loop_decision:
  .history as $h | ($h | length - 1) as $n | $h[$n] as $now |
  ([range(0; [$n - 1, 0] | max) | . as $k | msub($h[$k]; $h[$k + 1])[]] | unique) as $closed |
  if .verdict == "clean" or .verdict == "nits" then {stop: true, finished_review: true,
    reason: "the local verdict is \(.verdict): finished among attributable findings, \(.unattributed // 0) unattributed"}
  elif .nonactionable then {stop: true, finished_review: false, reason: "every open item is non-actionable"}
  elif $n >= 1 and any($now[]; IN($closed[])) then {stop: true, finished_review: false, reason: "no progress: a closed item reappears"}
  elif $n >= 1 and (msub($h[$n - 1]; $now) | length) == 0
  then {stop: true, finished_review: false, reason: "no progress: no item of the open set closed"}
  elif (.used // .round) >= .limit then {stop: true, finished_review: false, reason: "round \(.round) is the last"}
  else {stop: false, finished_review: false, reason: "the next round may start"} end;

# --- Allowed paths ---------------------------------------------------------------------------

def path_grammar: test("^[A-Za-z0-9_][A-Za-z0-9._-]*(/[A-Za-z0-9_][A-Za-z0-9._-]*)*$") and length <= 255;
# The module root prefix as clone froze it: the empty string, or the grammar's components.
def prefix_ok: type == "string" and (. == "" or path_grammar);
# Under the module root: the slash-boundary test.
def under($prefix): $prefix == "" or startswith($prefix + "/");

# The directory of a path: the bytes before its last slash, or "" when it has none.
def dir_of: rindex("/") as $i | if $i == null then "" else .[0:$i] end;
# A directory as the start of an address in it.
def in_dir: if . == "" then "" else . + ":" end;
# The NUL-separated output of git diff-tree --name-only as module-relative paths.
def module_paths($x): [split("\u0000")[] | select(. != "" and under($x)) | if $x == "" then . else .[($x | length) + 1:] end];
# The rules whose verdict reads the cited text alone (write-path.md, Already in the Pull Request), each with
# its evidence span as raw bytes: "item", the top-level item that holds the line, or "file", the whole file.
def late_rules: {"structure.comment-redundant": "item", "structure.comment-unsourced": "item",
  "structure.suppression-unexplained": "item", "structure.argument-order": "item", "structure.grouping": "file"};
# Every other rule reads "whole", its whole file, beside what the fix changed elsewhere.
def span_kind: .rule_id as $r | late_rules[$r] // "whole";
# Attribution (write-path.md, Fingerprints and the Local Verdict). Input {findings, pinned, changed,
# prefix, same, refs}: findings the round's list with module-relative files, pinned the pinned head's
# list, repository-relative, changed the round's changed paths, module-relative, same the indexes
# of the findings whose evidence span is byte-identical at the pinned head. Output {attributable,
# unattributed, late}, repository-relative; late are the attributable findings the pull request
# already held. A5 comes first, so a malformed file never reaches A2.
# refs the indexes of those whose file names a declaration the fix dropped or changed (A6). asked, by index, those the user is
# asked about, each {untouched, why}, which the finding takes as may; the output has them in beside too, but one with stop.
def attribution:
  .prefix as $x | .changed as $ch | (.same // []) as $sm | (.asked // {}) as $q | (.refs // []) as $rf |
  [.pinned[] | [.rule_id, .file, addr]] as $pk |
  [.findings | to_entries[] | .key as $i | .value | .file as $f | ([.rule_id, fp($x)[1], addr] | IN($pk[])) as $a3 |
    ( ($f != "." and ($f | path_grammar | not))
      or ($f | IN($ch[]))
      or ($f != "" and $f != "." and (($f | dir_of) as $d | any($ch[]; endswith(".tf") and dir_of == $d)))
      or $a3
      or (.severity | IN("HIGH", "CRITICAL"))
      or ($i | IN($rf[])) ) as $a
    | ($a and ($i | IN($sm[]))) as $late
    | {a: $a, late: $late, beside: ($a and ($late | not) and $q[$i | tostring] != null and ($q[$i | tostring].stop | not)), f: ((.file = fp($x)[1]) + ($q[$i | tostring] | if . then {may: .} else {} end))}]
  | {attributable: map(select(.a) | .f), unattributed: map(select(.a | not) | .f), late: map(select(.late) | .f), beside: map(select(.beside) | .f)};
# The multiset union by maximum of lists of values: a tuple late in two rounds counts once.
def mmax: [.[] | counts] as $c | [$c[] | keys[]] | unique
  | [.[] as $k | ([$c[] | .[$k] // 0] | max) as $n | range($n) | $k | fromjson];
# The introduced tuples of a round: the round's attributable tuples less its late ones, against the
# pinned head's tuples and the earlier rounds' late ones, each at its larger count, less this round's late ones.
def introduced_late($pin; $lb; $now; $late): introduced(msub([$pin, $lb] | mmax; $late); msub($now; $late));
# Whether a finding is known to be another one than the earlier ones of its tuple: asked about, or the fix's on evidence.
def another: .may.prior == true or .may.stop == true;
# Input: a round's review {attributable, late, beside}; $pin and $lb as above. The introduced tuples with the findings beside
# the fix's lines left to the user, and asks, the ids of those: each one whose tuple would be introduced without that, but for one
# the user decided already. One known to be another finding takes no place of the earlier ones.
def new_of($pin; $lb): [.late[]? | fp("")] as $late | [.beside[]? | select(another | not) | fp("")] as $bs
  | [.attributable[] | select(another | not) | fp("")] as $now
  | introduced_late($pin; $lb; $now; $late) as $all
  | {introduced: (introduced_late($pin; $lb; $now; $late + $bs) + [.attributable[] | select(.may.stop and (.severity | open_sev)) | fp("")] | unique),
     asks: [.beside[]? | select(.may.decided | not) | select(if .may.prior then .severity | open_sev else fp("") | IN($all[]) end) | .id]};
# Input: the findings of round 0 and each counted round's late ones, a list of lists. The earlier findings, each once: one a later
# round repeated is no second one, nor is one that an earlier finding stood for.
def earlier: reduce (.[] | .[] | select(.may.said | not)) as $f ({k: {}, l: []}; ($f | [fp(""), .summary, .suggested_fix] | tojson) as $k
  | if .k[$k] then . else .k[$k] = true | .l += [$f] end) | .l;
# Input: the round's findings, $e the earlier ones, repository-relative, $i the index of a finding with no line, $x the prefix.
# Whether an earlier finding of its rule and file, rated as high or higher, stands for it: one for one, the highest first.
def said_before($e; $i; $x): . as $f | $f[$i] as $m | ($m | fp($x)[0:2]) as $k
  | [$e[] | select(fp("")[0:2] == $k)] as $old | [$f | to_entries[] | select(.value | fp($x)[0:2] == $k)] as $now
  | ([$now[].value.summary] | unique) as $said | ([$old[].summary] | unique) as $told
  | [$old[] | select((.summary | IN($said[]) | not) and rank >= ($m | rank))] as $left | [$now[] | select(.value.summary | IN($told[]) | not)] | sort_by(-(.value | rank), .key) | map(.key) | . as $new
  | ($new | index($i)) as $at | $at != null and $at < ($left | length);

# Input: the open findings the fix did not introduce, $all the round's attributable ones. A line for each: already in the pull
# request while its tuple occurs no more often than among the $proven ones, or when an earlier one or the user's answer stands for it, else unproven,
# with what ties it to the fix when that is known. $more is what stands under each line.
def held_lines($proven; $all; more): ($proven | counts) as $c | ($all | map(select(another | not) | fp("")) | counts) as $n |
  .[] | (fp("") | tojson) as $k
  | (.may.said == true or .may.decided == true or ((another | not) and $n[$k] <= ($c[$k] // 0))) as $was
  | (if $was then "already in the pull request" elif .may.untouched == false then "the fix may be the cause" else "on code the fix did not change; the cause may be the fix" end)
    + ": \(.rule_id) \(.file | shown)" + (if .line then ":\(.line)" else "" end) + " \(.severity)", (select($was | not) | .may.why | strings | "  may be the fix\u0027s: \(shown)"), more;
def held_lines($proven; $all): held_lines($proven; $all; empty);
# A finding's own words under its line.
def finding_text: "  | " + (.summary, "Fix: " + .suggested_fix | split("\n") | join(" ") | shown);

# --- The user's decisions (write-path.md, Decisions) -------------------------------------------

# decisions.json is a log that is only added to, and the one place that says who answered what. Two kinds of record:
# {kind: "decision", item, text, fingerprint, basis, rounds, choice, remove, keep, keep_inputs}, written by decide: the
# user's answer on one finding, with its own text, basis the last reviewed round and rounds the rounds started by then;
# {kind: "carry", round, item, from, file, line, text, fingerprint}, written by compare: an answered finding came again in
# that round's review as item, with its whole summary and fix; from is the id it had before.
# A decision has leave, true, when the user's answer is to leave the code as it is, and late, true, with its line, when the last review
# did not have the finding: an earlier one of the same tree did.

# A finding as an item: its place, its whole text and its fingerprint.
def finding: {id, file, line, text: (.summary + "\nFix: " + .suggested_fix), fingerprint: (fp("") | tojson)};
# Of a fingerprint: the rule and the file, and the same with the block it names, or null for a comment or for no block.
def rule_of: if . == null then null else fromjson | .[0:2] end;
def block_of: if . == null then null else fromjson | .[0:3] | if .[2] == "" then null else tojson end end;
# The block an answer may go on by to a later finding: one with a name of its own. A file can hold two locals blocks.
def named_block: if . == null or (fromjson | .[2] | contains("\"") | not) then null else block_of end;

# The one reading of the log. in_force's output is all that decide, the round's items and task, the gate, compare and the
# drafts know of the user's answers. Input {records, reviewed, said, refused, gone}: records the log; reviewed the rounds
# with a review, 0 included; said every round's dispositions, {round, done, counted, id, fingerprint, decision, reason,
# question}, done when the round's work is in the tree and counted when it was reviewed too; refused the addresses a
# commit was refused for, {round, address}; gone what the pull request adds and the tree lost; scope the rules answer_holds takes. Output {at, links, decisions,
# said, open_removals}, at the last reviewed round. links is {new id: the id it had}; a finding is named by its first id,
# in finding. Each decision has:
# - finding, the one it answers; replaced, once a later one answers the same finding, for good;
# - takes, the carries it went on with, each with holds, whether the answer settles that finding too, and last, {id, text, fingerprint} the finding had in the latest of them;
# - remove and keep, the addresses it still lets go or keeps, until a later decision names the address the other way;
#   lost, those, {address, was, by};
# - held: the tree has it already, since a round applied its finding or an address it let go is gone;
# - row, the latest counted round's answer on the finding after it, but for one that closed without an edit what the answer does not hold for; state: replaced, held, left (at_once, and no round spoke of
#   it since), open (no counted round acted on it) or done.
# Each entry of said has finding, removal, a removal it was refused for and nobody allowed since, and pending: it is that
# or a question, and no answer on its finding came after.
# The one condition for an answer to settle a finding it was not given on. Input: the finding, {text, fingerprint, intact}; $d the answer, $scope
# the rules of which the block itself is the question. It comes in the very words the user answered, or is of $scope on a block the
# fix left alone, intact; and it is rated no higher than then. Any other may be another defect. An answer that fails it still goes
# to the round and is shown, and closes nothing.
def answer_holds($d; $scope): (.fingerprint | fromjson) as $p | $d != null and $d.fingerprint != null
  and ({severity: $p[3]} | rank // 9) <= ({severity: ($d.fingerprint | fromjson | .[3])} | rank // -1) and (.text == $d.text or ($p[0] | IN($scope[])) and .intact == true);
# Input: a finding of a round's review; $late the ids of those the review has on code the fix left alone. The finding as answer_holds reads it:
# intact when the engine calls its block unchanged by the fix and no caller of what the fix changed holds it.
def judged($late): finding + {intact: ((.id | IN($late[])) or (.may.block == "same" and .may.caller != true))};
# Whether an answer closes its item with no round: it leaves the code as it is, on a note or a finding. A comment still gets its round.
def at_once: .leave == true and .fingerprint != null;
def root($links): . as $i | $links[$i] // null | if . == null then $i else root($links) end;
# Input: a finding as answer_holds reads it; $id its id, $f the output of in_force. The last answer on its history that holds for it,
# also when the user answered the history again since, on other words; or null.
def answer_for($id; $f; $scope): . as $x | ($id | root($f.links)) as $g | [$f.decisions[] | . as $d | select(.finding == $g and ($x | answer_holds($d; $scope)))] | last;
def in_force:
  . as $l | (.scope // []) as $scope | [.records | to_entries[] | .value + {n: .key}] as $log
  # A carry of a round with no review is one a stop left behind: it speaks of nothing.
  | [$log[] | select(.kind == "carry" and (.round | IN($l.reviewed[])))] as $ca
  | ($ca | map({(.item): .from}) | add // {}) as $links
  | [$log[] | select(.kind == "decision") | .finding = (.item | root($links))] as $dc
  | [range($dc | length) as $k | $dc[$k] | . as $x | $dc[$k + 1:] as $later
     | ([$later[] | select(.finding == $x.finding) | .n] | first) as $next
     | [$l.said[] | select(.round > $x.rounds and (.id | root($links)) == $x.finding)] as $rows
     | .replaced = ($next != null)
     | .takes = [$ca[] | select((.item | root($links)) == $x.finding and .n > $x.n and ($next == null or .n < $next)) | .holds = answer_holds($x; $scope)]
     | [.takes[] | select(.holds | not) | .item] as $other
     | .last = ([{id: .item, text, fingerprint}, (.takes[] | {id: .item, text, fingerprint})] | last)
     | .lost = [("remove", "keep") as $was | $x[$was][] as $a | [$later[] | select(.[{remove: "keep", keep: "remove"}[$was]] | index($a))] | last | select(.) | {address: $a, $was, by: .item}]
     | .remove -= [.lost[] | select(.was == "remove") | .address] | .keep -= [.lost[] | select(.was == "keep") | .address]
     | .held = (any($rows[]; .done and .decision == "apply") or any($x.remove[]; IN($l.gone[])))
     | .row = ([$rows[] | select(.counted and ((.id | IN($other[])) and .decision != "apply" and (.decision | closing) | not))] | last)
     # An answer on other words of the same history takes nothing from one that left these words as they are.
     | .state = (if .row == null and at_once and (.held | not) and (any($later[]; . as $y | .finding == $x.finding and ($x | answer_holds($y; $scope))) | not) then "left"
         elif .replaced then "replaced" elif .held and .row.decision != "apply" then "held"
         elif .row == null or .row.reason == "wrapper-inputs" or (.row.decision | closing | not) then "open" else "done" end)] as $d
  | [$d[].remove[]] as $may
  | [$l.refused[] | select(.address | IN($may[]) | not)] as $no
  | {at: ($l.reviewed | max), $links, gone: $l.gone, decisions: $d, open_removals: ([$no[].address] | unique),
     said: [$l.said[] | . as $s | .finding = (.id | root($links)) | .removal = ((.counted | not) and .decision == "apply" and (.round | IN($no[].round)))
       | .pending = ((.removal or (.decision | IN("needs-decision", "unclear"))) and (.finding as $g | any($d[]; .finding == $g and .rounds >= $s.round) | not))]};
# The decision that stands on the finding that has or had the id $id, or null. Input: the output of in_force.
def stands_on($id): .links as $k | ($id | root($k)) as $g | [.decisions[] | select(.finding == $g and (.replaced | not))] | last;
# Input: a round's items. Those that are the finding that has or had the id $id: one, or none.
def current($f; $id): ($id | root($f.links)) as $g | [.[] | select((.id | root($f.links)) == $g)];
# A decision in the user's words, with what a later one took back.
def words: .choice + (.lost | map("\(.address), which a later answer on \(.by) " + (if .was == "keep" then "lets go" else "keeps" end)) | unique
  | if length == 0 then "" else " (no longer so for " + join("; ") + ")" end);
# Input: a text. Its lettered options as they stand, {l: "a", t: <text>} each: an (a) with a (b) after it starts a list, and the
# letters go on from there. A letter out of turn, as in "I recommend (a)", is text. This is for show: nothing is read from it.
def options: . as $t | [match("(?<![A-Za-z0-9_])\\(([A-Za-z])\\)"; "g") | {o: .offset, l: (.captures[0].string | ascii_downcase)}] as $m
  | (reduce range($m | length) as $i ({next: "", s: []}; $m[$i] as $x
      | if ($x.l == "a" and $m[$i + 1].l == "b") or $x.l == .next then {next: ([($x.l | explode[0]) + 1] | implode), s: (.s + [$x])} else . end) | .s) as $s
  | [range($s | length) as $k | {l: $s[$k].l, t: ($t[$s[$k].o + 3:($s[$k + 1].o // ($t | length))] | gsub("\\s+"; " ") | sub("^ "; "") | sub("[;,]?\\s*(?:\\b(?:or|and))?\\s*$"; "") | shown)}];
# Input: a round's item. The options of its summary, of its fix and of the question it waits with.
def item_options: [(.text | split("\nFix: ")[]), (.question | strings | split("\non ")[]) | options[]];
# Input: an answer; $letters those of its item's options, none when it has none. Whether it refers to an option by its letter,
# which means something else on the next finding. Only a letter that is an option counts: on its own, in either case, where an
# apostrophe of any kind is part of a word; an a, which is a word too, alone, in brackets, first before a mark or right after the
# word option. With no options it is any letter in brackets or after that word. It is wide on purpose: a false hit costs one rewrite.
def by_letter($letters): "\\w\u0027\u2018\u2019\u00b4" as $w | ($letters | map(., ascii_upcase) | join("")) as $all | ($all | gsub("[aA]"; "")) as $own
  | if $letters == [] then test("(?<!\\w)[(\\[][A-Za-z][)\\]]|\\b[Oo]ption\\s+[A-Za-z](?![" + $w + "])")
    else test("[(\\[][" + $all + "][)\\]]|\\b[Oo]ption\\s+[" + $all + "](?![" + $w + "])|^\\s*[aA]\\s*(?:[).,:;!?/-]|$)") or ($own != "" and test("(?<![" + $w + "])[" + $own + "](?![" + $w + "])")) end;
# Input: the findings of each review. Each value of g that one review has more than once.
def twice(g): [.[] | map(g) | counts | to_entries[] | select(.value > 1) | .key | fromjson];
# Input: a review's findings to edit for, as finding gives them; $f the output of in_force, $reviews every finding of every
# review up to this one, itself included, those that are not to edit for among them, $round its round. The carry records to
# add: a finding is an answered one come again with the same rule, file and named block, whatever its words and severity;
# when one of the reviews holds two such findings, only with the words the answer was given on or went on to, and never
# when a review holds those words there twice. One answer for one finding: when two of the whole review could take it, none
# does, also when a round may edit for one of them alone. Which ones are to edit for is asked last, of the records to write.
def carries($f; $reviews; $round):
  def worded: . as $i | .fingerprint | named_block // empty | [., $i.text];
  ($reviews | twice(.fingerprint | named_block // empty)) as $two | ($reviews | twice(worded)) as $same
  | [.[].id] as $edit
  | [$reviews[-1][] | . as $x | .text as $t | (.fingerprint | named_block) as $b | select($b != null and ([$b, $t] | IN($same[]) | not))
     # Other words go on by the first half of this "or" alone; the second half is the same words.
     | [$f.decisions[] | select((.replaced | not) and (.fingerprint | named_block) == $b and (($b | IN($two[]) | not) or any(.text, .takes[].text; . == $t)))]
     | select(length == 1) | {$x, d: .[0]}] as $m
  | [$m[] | .d as $d | select([$m[] | select(.d.finding == $d.finding)] | length == 1) | .x | select(.id | IN($edit[]))
     | {kind: "carry", $round, item: .id, from: $d.last.id, file, line, text, fingerprint} + (if .intact then {intact} else {} end)];
# Input: a round's items; $f the output of in_force. decided: the decision that stands on the item, with earlier, the id it
# was made on, when the finding had another, and before, that text, when its words were others. answered: the last answer
# given in an earlier review on another finding of the rule and file, {item, text, choice, same}, offered as a choice and
# never taken; one given on these very words, same, goes before a later one. rows: every answer of the maintainer on the
# finding, own; and, while no answer of the user stands on it, each pending one on a finding of the rule and file that this
# review no longer has. Those are shown and keep the item open, and decide nothing else about it: nobody can say whose they are.
def with_decisions($f): . as $now | [.[].id | root($f.links)] as $here
  | map(. as $i | (.fingerprint | block_of) as $b | (.fingerprint | rule_of) as $u | (.id | root($f.links)) as $g | ($f | stands_on($i.id)) as $d
    | .decided = (if $d == null then null else {choice: ($d | words), keep_inputs: $d.keep_inputs, rounds: $d.rounds, remove: $d.remove}
        + (if $d.item == .id then {} else {earlier: $d.item} end) + (if $d.text == .text then {} else {before: $d.text} end) end)
    | .carried = ($d != null and $d.held and .decided.before == null)
    # Asked because of an answer of an earlier review on the rule and file, replaced or not: a new answer there ends nothing here.
    | .answered = (if $d != null or $u == null then null else [$f.decisions[] | select(.basis < $f.at and (.fingerprint | rule_of) == $u) | {item, text, choice: words, same: (.text == $i.text and (.fingerprint | block_of) == $b)}] | (map(select(.same)) | last) // last end)
    | .rows = ([$f.said[] | select(.finding == $g) | .own = true] + [$f.said[] | (.fingerprint | block_of) as $sb
        | select(.pending and $d == null and $u != null and (.fingerprint | rule_of) == $u and (.finding | IN($here[]) | not)
            and ($sb == null or $sb == $b or (any($now[]; (.fingerprint | block_of) == $sb) | not)))]));
def carried_out: "this run has carried it out already, so nothing is recorded: do not push, start a new run and give the answer there";
# Input: a round's items. Whether the decision $o takes no other answer in this run: carried out, and its finding did not
# come again in words the user has not answered.
def settled($f; $o): $o.held == true and (current($f; $o.item) | length == 0 or any(.[]; .text == $o.text));
# Input: a round's items. The ids of those an answer on which can take the place of $o, on the same block, with --replaces.
def replacers($f; $o): . as $now | ($o.fingerprint | block_of) as $b
  | .[] | select($b != null and (.fingerprint | block_of) == $b) | .id | select(. as $i | $now | settled($f; $f | stands_on($i)) | not);
# Input: a round's items. Why no answer on $id is taken, whatever its addresses, or null: the one test for decide and for
# the gate, which says how to give another answer.
def no_answer($f; $id): ($f | stands_on($id)) as $o | current($f; $id) as $c
  | if settled($f; $o) then carried_out
    elif $o != null and ($c | length == 0) and ([replacers($f; $o)] | length > 0)
    then "the last review does not have \($id), so nothing is recorded for it alone; its answer stands, and a new answer on \([replacers($f; $o)] | join(" or ")) can take its place: name that --item, with --replaces \($id)"
    elif $c | length != 1
    then "no open item \($id), so nothing is recorded; for another answer on an item this run has closed, do not push, start a new run and give the answer there"
    elif $c[0].id != $id and $o.held
    then "\($id) is a finding of an earlier review and a round worked on it since, so nothing is recorded: ask the user about \($c[0].id) and give that id"
    else null end;
# The addresses the decisions $ds still let go, but for those the tree lost already: a new answer names each.
def unsaid($f; $ds): [$ds[].remove[]] - $f.gone | unique;
# Input: a round's items. What a decision on $id with these addresses meets: {id, entries, others}, with was, the id the
# user named, when the finding has another now; or {refuse}. entries, {item, text, fingerprint}, one for each finding that
# gets the answer: that of $id, and those of the ids $also, which the user named, whose answers stand on the same block,
# each with the id and the words it had last. others: the answers that stand on the block beside it, to be named to the user.
def take($f; $id; $addresses; $gone; $also): . as $now | (current($f; $id) | first) as $i | ($i.fingerprint | block_of) as $b
  | ($f | stands_on($id)) as $own | ($id | root($f.links)) as $g | [$also[] | root($f.links)] as $a
  | [$f.decisions[] | select((.replaced | not) and .finding != $g and $b != null and (.fingerprint | block_of) == $b)] as $near
  | [$near[] | select(.finding | IN($a[]))] as $named
  | (unsaid($f; [$own // empty, $named[]]) - $addresses) as $unsaid
  | (if any($addresses[]; IN($gone[])) or any($named[]; . as $o | $now | settled($f; $o)) then carried_out else no_answer($f; $id) end) as $no
  | if $no != null then {refuse: $no} + (if $i == null then {none: true} else {} end)
    elif any($a[]; IN(($own // empty, $near[]).finding) | not)
    then {refuse: "--replaces names no answer that stands on the block of \($i.id), so nothing is recorded"}
    elif ($unsaid | length) > 0
    then {refuse: "an earlier answer on this item lets \($unsaid | join(", ")) go, so nothing is recorded: ask the user about each address and name it with --keep or --remove"}
    else {id: $i.id, entries: [($i | {item: .id, text, fingerprint} + (if .late then {late, line} else {} end)), ($named[].last | {item: .id, text, fingerprint})],
      others: [$near[] | select(.finding | IN($a[]) | not) | . as $o | {item, choice: words, settled: ($now | settled($f; $o))}]} + (if $i.id == $id then {} else {was: $id} end) end;
# Input: {basis, rounds, choice, remove, keep, keep_inputs}, with leave or not, the user's answer; $t what take gave. The records, one for each finding.
def decision($t): . as $c | [$t.entries[] | {kind: "decision"} + . + $c];
# Input: the output of in_force. Every answer of the user, for owner-decisions.json (write-path.md, Owner Decisions File):
# each under its finding's own rule, file and block, ids every id the finding had, round the counted round that acted on
# it, and acted why its state keeps it out of the file, or null: a round left the pull request as it is on that answer.
def owner_candidates: .links as $k | . as $f
  | [.decisions[] | select(.replaced | not) | ((.last.fingerprint // "[\"\",\"\",\"\",\"\"]") | fromjson) as $p | .finding as $g
     | {item: .last.id, ids: ([.finding] + [$k | keys[] | select(root($k) == $g)] | unique), rule_id: $p[0], file: $p[1], address: $p[2], severity: $p[3], choice, keep, remove,
        round: (if .state == "done" then .row.round elif .state == "left" then .rounds else null end),
        acted: (if .fingerprint == null then "an answer on a comment, and the review reads findings"
          elif .item | test("^N-[0-9]+$") then "an answer on a note, and the review reads findings"
          elif any(.takes[]?; .holds | not) then "a later review has another finding on that block, and the answer was not given on it"
          elif .lost != [] then "a later answer took part of it back"
          elif .state == "open" then "no round carried the answer out" elif .remove != [] then "the answer lets an address go"
          elif .state == "left" then null
          elif .row.decision == "apply" and .state == "done" and .keep != [] then null
          elif .state == "held" or .row.decision == "apply" then "a round edited the code on this answer"
          elif .row.decision | IN("reject", "out-of-scope") then null
          else "the round closed the finding as \(.row.decision), not on this answer" end)}];
# Input {rules, answers}: the rules the review may match, and owner_candidates, each with named, whether the review matches its
# address, and fits, whether the review's own
# checks take it. Output {take, left}: the answers for the file, within its caps of 20 and of 65536 bytes, of which the pin
# and the keys take a part, still to be held to the review's match; and the others, each with why the review cannot take it.
def owner_split: .rules as $rules
  | reduce (.answers[] | . as $d | .why = (
      if .acted then .acted
      elif .rule_id | IN($rules[]) | not then "the review takes no decision on this rule"
      elif .severity == "CRITICAL" then "a CRITICAL finding is always asked again"
      elif .address == "" then "the finding names no block"
      elif .named | not then "its block has no name of its own, and a file can hold two of them"
      elif .fits | not then "it does not fit the file's form"
      else null end)) as $d ({take: [], left: [], n: 0};
      ($d | tojson | utf8bytelength) as $b
      | if $d.why then .left += [$d]
        elif (.take | length) >= 20 or .n + $b > 60000 then .left += [$d | .why = "the file is full"]
        else .take += [$d] | .n += $b end)
  | {take, left};
# Input: the answers the review's match agreed with; $pin the pin of the pushed head, $user the token user's id. The stage file.
def owner_file($pin; $user): {kind: "owner-decisions", schema: 1, pin: $pin, user_id: $user, decisions: [.take[] | del(.item, .ids, .acted, .named, .fits, .why)]};
# An item in one line, its text whole.
def place: "\(.id | shown)" + (if .file then " \(.file | shown)" + (if .line then ":\(.line)" else "" end) else "" end);
def at: "\(place): \(.text | split("\n") | join(" ") | shown)";
# Input: a round's items. A line for each answer that goes on to a finding in other words, with the answer.
def reworded: .[] | select(.decided.before) | "answered as \(.decided.earlier // .id | shown), new words: \(at); your answer: \(.decided.choice | shown)";
# Input: the output of in_force. A block for each answer a later finding of the run took over: the answer, each text it was
# given or taken for once and whole, with the ids of that text, and how to give another one; $now the items of the last
# review, $no why no round can take an answer, or "", $run the run directory.
def carried_over($now; $no; $run): . as $f | .decisions[] | . as $x | select(.takes != [])
    | "your answer on \(.item | shown): \(words | shown)",
      ([{text, at: "\(.item | shown)"}] + (.takes | map({text, at: (.id = .item | place)})) | reduce .[] as $t ([]; if any(.[]; .text == $t.text) then map(if .text == $t.text then .at += ", " + $t.at else . end) else . + [$t] end)
        | .[] | "  for \(.at):", (.text | split("\n")[] | "    | " + shown)),
      (($now | current($f; $x.item) | first | .id) as $i
       | if .replaced then ($f | stands_on($x.item)) as $n | ([$now[] | select(.answered.same and .answered.item == $x.item) | .id | shown] | join(", ")) as $w
           | if $w == "" then "  replaced since by your answer on \($n.item | shown): \($n | words | shown)"
             else "  \($w) has the words you gave it on and is asked again; your later answer was on other words, on \($n.item | shown): \($n | words | shown)" end
         elif $no != "" then "  for another answer: do not push, start a new run, since \($no)"
         elif $i == null then "  for another answer: do not push, start a new run, since the last review no longer has this finding"
         elif ($now | no_answer($f; $i)) != null then "  for another answer: do not push, start a new run, since this run has carried it out"
         else "  for another answer: decide \($run) --item \($i | shown) --choice <the user's words>" + (unsaid($f; [$x]) | if . == [] then "" else ", with --keep or --remove for \(join(", "))" end) + ", then a round, not this push" end);
# The permissions that stand, a line each.
def standing: .[] | .item as $i | .remove[] | "may remove: \(shown) (\($i | shown))";
# The addresses of $added, what the pull request adds, that a finding's fix says to remove: a sentence that opens with
# the verb, and its code spans up to the first word that says where they stand.
def removes($added): (.file // "" | dir_of | in_dir) as $d
  | [.text | sub("^[\\s\\S]*?\nFix: "; "") | split(". ")[] | select(test("^\\s*(remove|delete|drop|disable)\\b"; "i")) | split("`") as $t
      | (first(range(0; $t | length; 2) | select($t[.] | test("\\b(from|in|inside|of|under)\\b"; "i"))) // ($t | length)) as $end | range(1; $end; 2) | $t[.]
      | if test("^(resource|data) \"[^\"]+\" \"[^\"]+\"$|^(variable|output|module) \"[^\"]+\"$") then dotted
        else ., "var." + ., "output." + . end | $d + . | select(IN($added[]))] | unique;
# Input: a round's items. removes: what the fix of an item would take away, and who names it, one string or null.
def with_removes($added; $f): . as $all | map(. as $i | .removes = (if .source != "finding" then null else removes($added) | if length == 0 then null else . as $a
  | ([$a[] | sub("^[^:]*:"; "") | if test("^(var|output|module)\\.") then sub("^[^.]*\\."; "") else ., split(".")[-2] end] | unique) as $w
  | [($all[] | select(.id != $i.id and (.text as $t | any($w[]; . as $x | $t | contains($x)))) | .id), ($f.decisions[] | select((.replaced | not) and any(.keep[]; IN($a[]))) | "your answer on \(.item)")] as $by
  | "\($a[0:4] | join(", "))" + (if ($a | length) > 4 then " and \(($a | length) - 4) more" else "" end)
    + (if ($by | length) == 0 then "" else "; named by " + ($by[0:6] | join(", ")) end) end end));
# person: the item's fix changes the inputs of a module with a generated wrapper, which no round can do;
# it is then no item to edit for. open: why the item waits for the user, or null.
def with_state:
  map(.rows as $rows | (.decided.rounds // -1) as $dr
    | .person = (any($rows[]; .own and .reason == "wrapper-inputs") and (.decided.keep_inputs != true or any($rows[]; .round > $dr)))
    | .open = (if (.apply | not) then null
        elif any($rows[]; .pending and (.removal | not)) then "the last round left it to the user"
        elif any($rows[]; .pending) then "commit refused a removal that this item may have asked for"
        elif .answered != null then "you answered a finding of this rule in this file before, and this one may be another"
        elif .decided == null and .source == "finding" and (.text | test("\nFix: needs decision:")) then "its fix is a choice"
        elif .decided == null and .removes != null then "its fix removes what the pull request adds: \(.removes | shown)"
        else null end)
    # A question of another finding is shown as that finding's, never as the item's own.
    | .question = ([$rows[] | select(.own) | .question | strings] + [$rows[] | select(.own | not) | (.question // (select(.reason == "wrapper-inputs") | "its fix changes the inputs of a module with a generated wrapper, which only a person can do")) as $q | "on \(.id), a finding of an earlier review: \($q)"] | if length == 0 then null else join("\n") end)
    | del(.removes, .rows)
    | if .person then .apply = false else . end);
# Input: an item of the round after a review. Whether the last review does not have it: a note, or a finding of an earlier review, that
# the user wants dealt with. It stays until a round closes it.
def stays: .note == true or .late == true;
# Input: a round's review.json; $items the items it leaves, $f the output of in_force, $pin and $lb as for new_of, $scope the rules
# of which the block itself is the question. A finding is ruled when nothing waits about it and the code was left as it is on the answer
# that holds for it, by a round that counts or by the answer itself. loop is the decision of the review alone, from which each run of this
# starts, since decide runs it again after an answer and a later answer can take one back. One of
# those that is asked about needs no id before a push, may.decided. The loop stops when nothing else of MEDIUM or higher is open, whatever became of an item that stays: decision.settled.
def settle($items; $f; $pin; $lb; $scope): [$items[] | select(.source == "finding" and (stays | not) and .open == null) | .id] as $ok | [.late[]?.id] as $late
  | def ruled: .id as $i | (.id | IN($ok[])) and (judged($late) | answer_for($i; $f; $scope) | . != null and (.state == "left" or (.state == "done" and (.row.decision | IN("reject", "out-of-scope")))));
  def freed: ruled and (.may | type == "object" and has("untouched"));
  def marked: if freed then .may.decided = true else . end;
  def fresh: if .may | type == "object" then del(.may.decided) else . end;
  (.loop // .decision) as $loop | .loop = $loop | .decision = $loop
  | .attributable |= map(fresh | marked) | .beside |= map(fresh | marked) | . + new_of($pin; $lb)
  # An id is asked for only on a finding of MEDIUM or higher that is not ruled, so the next test covers it too.
  | if .verdict == "open" and .introduced == [] and all(.attributable[] | select(.severity | open_sev); ruled)
      and all($items[]; stays or (.open == null and (.source == "finding" or ((.apply or .person) | not))))
    then .decision = {stop: true, finished_review: false, settled: true, reason: "nothing is open but what the user decided"} else . end;

# --- What the facts engine reports (write-path.md, Declarations) --------------------------------

def changes_ok: type == "object" and .schema_version == 1 and (.files | type == "array" and all(.[]; type == "object"
  and (.path | type == "string") and (.parsed | type == "boolean")
  and (.blocks | type == "array" and all(.[]; type == "object" and (.address | type == "string") and (.kind | type == "string")
    and (.status | IN("added", "removed", "edited")) and (.attributes | type == "array" and all(.[]; .name | type == "string"))))));
def behaviour_ok: type == "object" and .schema_version == 1 and (.capped | type == "number")
  and (.entries | type == "array" and all(.[]; type == "object" and (.path | type == "string") and (.inert | type == "boolean") and (.trigger_ids | type == "array")))
  and (.triggers | type == "array" and all(.[]; type == "object" and (.file | type == "string") and (.category | type == "string")
    and (.change_kind | type == "string") and (.address == null or (.address | type == "string"))));
# An address in the form it is shown, taken and compared in: "[<directory>:]<address>", one line of plain characters.
def address_ok: test("\\A([A-Za-z0-9_][A-Za-z0-9._/-]*:)?[A-Za-z][A-Za-z0-9_.-]*\\z");
# Input: NUL-separated paths, or the records of git diff-tree --raw -z. The .tf files of them, those Terraform ignores
# aside; of the records only the files whose content differs.
def tf_paths: [split("\u0000")[] | select(endswith(".tf") and (split("/")[-1] | startswith(".") | not))];
def tf_changed: split("\u0000") as $r | [range(0; ($r | length) - 1; 2) | select($r[.] | split(" ") | .[2] != .[3]) | $r[. + 1]] | join("\u0000") | tf_paths;
def holds($paths): $paths - [.files[].path] == [];
# Input: a changes report of two trees, $paths the .tf files whose content differs, $a and $b the reports that list every block
# of the two. Whether it is of exactly these trees and holds each file, with a changed block or a change outside them.
# Not held against the behaviour report: the address of its trigger can be another than the block's, as for a moved block.
def whole($paths; $a; $b): def sum: type == "string" and test("\\A[0-9a-f]{64}\\z");
  holds($paths) and (.base.tree_sha256 | sum) and (.head_tree_sha256 | sum) and .base.tree_sha256 == $a.head_tree_sha256 and .head_tree_sha256 == $b.head_tree_sha256
  and all(.files[] | select(.path | IN($paths[])); .outside == true or .blocks != []);
# The addresses a changes report adds and removes, per directory. A block that moves to another file of its
# directory is neither. moved, import, removed and provider blocks share an address, so they are counted.
def net:
  [.files[] | (.path | dir_of | in_dir) as $d | .blocks[]
   | select(.kind | IN("locals", "terraform") | not)
   | {a: ($d + .address), n: (if .status == "added" then 1 elif .status == "removed" then -1 else 0 end)}]
  | group_by(.a) | map({a: .[0].a, n: (map(.n) | add)})
  | {added: map(select(.n > 0) | .a), removed: map(select(.n < 0) | .a)};
# The changed files of the directories $dirs the engine did not read, or that hold an address outside its form.
def unread($dirs): .files[] | (.path | dir_of) as $d | select($d | IN($dirs[]))
  | if .parsed | not then "\(.path | shown) (\(.reason // "unknown" | tostring | shown))"
    elif any(.blocks[]; ($d | in_dir) + .address | address_ok | not) then "\(.path | shown) (a block with a name outside its form)" else empty end;
# The variables, as [directory, name], whose presence or default differs: $b is the behaviour report of the same trees.
def inputs($b):
  [(net | (.added + .removed)[] | capture("^(?:(?<d>[^:]*):)?var\\.(?<n>[^.]+)$") | [.d // "", .n]),
   ($b.triggers[] | select(((.address // "") | startswith("var.")) and ([.category, .also_categories[]?] | index("default-change")))
     | [(.file | dir_of), .address[4:]])] | unique;
# Input: a behaviour trigger. Whether it is a validation a variable gained and nothing else: it can break a caller, never the
# module's own code.
def validation: .category == "type-validation-change" and .attribute == "validation" and .change_kind == "added" and ((.also_categories // []) | length) == 0;
# The names the fix gives a reason to look at, as {a, re, dir, scope}: the address, a pattern, the directory of the declaration, and
# the files it counts in. "any": the declaration was dropped or changed. "callers": it only gained a validation,
# which can break a file of another directory and none of its own. "docs": only its description or a comment
# changed, which can make a file other than .tf wrong. A new declaration gives none; what cannot be named is in every file.
def changed_names($b):
  net as $n | . as $c
  | def pat: if test("\\A[A-Za-z0-9_.-]+\\z") | not then "" elif test("^(var|output)\\.") then "(?<![A-Za-z0-9_-])" + (sub("^[a-z]+\\."; "") | gsub("\\."; "\\.")) + "(?![A-Za-z0-9_-])"
      elif test("\\.") then "(?<![A-Za-z0-9_-])" + gsub("\\."; "\\.") + "(?![A-Za-z0-9_-])" else empty end;
  [ (if $b.capped > 0 or any($c.files[]; .parsed | not) then {a: null, re: "", dir: null, scope: "any"} else empty end),
    ($n.removed[] | capture("\\A(?:(?<d>[^:]*):)?(?<a>[\\s\\S]*)\\z") | {a, re: (.a | pat), dir: (.d // ""), scope: "any"}),
    ($c.files[] | (.path | dir_of) as $d | .blocks[] | select((.kind | IN("variable", "output")) and .status == "edited") | {a: .address, re: (.address | pat), dir: $d, scope: "docs"}),
    ($b.triggers[] | select(.file | test("\\.tf\\z")) | (.file | dir_of) as $d
     | select(.address == null or ((($d | in_dir) + .address) | IN($n.added[]) | not))
     | {a: .address, re: (if .address == null then "" else .address | pat end), dir: $d, scope: (if validation then "callers" else "any" end)}) ] | unique;
# Those the text $t of the file $path names.
def names_in($path; $t): ($path | dir_of) as $d
  | map(select((.scope == "any" or (.scope == "callers" and .dir != $d) or (.scope == "docs" and ($path | endswith(".tf") | not))) and (.re as $re | $t | test($re))));
# Input: a changes report of one file against itself with a comment line put in. The address of the one edited block, or "".
def one_edited: if (.files | length) == 1 and .files[0].parsed and (.files[0].blocks | length) == 1 and .files[0].blocks[0].status == "edited" then .files[0].blocks[0].address else "" end;
# Input: the changes report from the pinned head to the judged tree; $new and $pin the reports that list every block of the two
# trees. What became of the block $a of the file $p: "same", when its directory was read whole and no block of that address
# changed; "changed", when one did and it is the only one; else "unclear", as for two locals blocks of which one changed.
def block_state($p; $a; $new; $pin): ($p | dir_of) as $d | def here: .files[] | select((.path | dir_of) == $d);
  def n: [here | .blocks[] | select(.address == $a)] | length;
  if n > 0 then (if ($new | n) == 1 then "changed" else "unclear" end)
  elif all((., $new, $pin) | here; .parsed) and ($new | n) > 0 and ($new | n) == ($pin | n) then "same" else "unclear" end;
# Input: that report; $b the behaviour report of the same trees. Each address the fix changed, added or dropped, as {d, a, sure}
# with its directory; not sure is one of which only a comment or a description differs, or that gained a validation.
def touched($b): (net | .added + .removed) as $n
  | [(.files[] | (.path | dir_of) as $d | .blocks[] | {$d, a: .address, sure: (($d | in_dir) + .address | IN($n[]))}),
     ($b.triggers[] | select(.address != null and (.file | endswith(".tf"))) | (.file | dir_of) as $d | (validation | not) as $sure | .address
       | (., (select(startswith("local.")) | "locals")) | {$d, a: ., $sure})]
  | group_by([.d, .a]) | map(.[0] + {sure: any(.[]; .sure)});
# Input: an address with a name. The header of its block, as a finding writes it.
def header: split(".") as $p | if $p[0] == "var" then "variable \"\($p[1])\"" elif ($p | length) > 2 then "\($p[0]) \"\($p[1])\" \"\($p[2])\""
  elif $p[0] | IN("output", "module", "provider", "check") then "\($p[0]) \"\($p[1])\"" else "resource \"\($p[0])\" \"\($p[1])\"" end;
# Input: that report; $b as above. The variables and outputs by which the fix can break a caller, one for each directory: {d, what},
# the declaration by its header. Those are the ones it dropped or changed, a description alone aside, and a variable it added
# with no default. Any other added variable breaks nobody unless it holds a validation, and an added output unless it is
# sensitive or ephemeral: $strict lists the files that may hold such a one, as "<kind> <path>".
def faces($b; $strict): net as $n
  | [.files[] | .path as $p | .blocks[] | select(.status == "added" and (.kind + " " + $p | IN($strict[]))) | ($p | dir_of | in_dir) + .address] as $hold
  | ([($n.added[] | select(test("(\\A|:)output\\."))),
    ($b.triggers[] | select(.declaration.added == true and (.declaration.default | IN("null", "literal", "other"))) | (.file | dir_of | in_dir) + .address)] - $hold) as $free
  | [(($n.added + $n.removed)[] | capture("\\A(?:(?<d>[^:]*):)?(?<a>(?:var|output)\\.[^.]+)\\z") | {d: (.d // ""), a}),
    ($b.triggers[] | select((.address // "" | test("\\A(var|output)\\.[^.]+\\z")) and (.file | endswith(".tf"))) | {d: (.file | dir_of), a: .address})]
  | map(select(((.d | in_dir) + .a | IN($free[])) | not)) | group_by(.d) | map({d: .[0].d, what: (map(.a) | max | header)});
# Input: that list. Evidence that a finding in the directory $d is the fix's: its text $t holds the whole address of something
# the fix surely changed there, dotted or as a header, or its own block address $own is a block with no name that it changed and
# that is the only one of $all, the report that lists every block of the judged tree.
def evidence($t; $own; $d; $all): any(.[] | select(.sure and .d == $d) | .a; . as $a | if contains(".") | not
  then $own == $a and ([$all.files[] | select((.path | dir_of) == $d) | .blocks[] | select(.address == $a)] | length) == 1
  else ($t | contains($a | header)) or ($t | test("(?<![A-Za-z0-9_.-])" + ($a | gsub("(?<c>[^A-Za-z0-9_])"; "\\" + .c)) + "(?![A-Za-z0-9_-])")) end);
# Input: that list. What only may tie the text $t to the fix, for the user to judge: the name of something it changed, with the
# other words of its address the text holds; or null. A word of one letter alone is no name, and neither is "this".
def hint($t): [$t | ascii_downcase | scan("[a-z0-9_-]+")] as $w
  | [.[] | . + {said: [.a | ascii_downcase | split(".") | select(.[-1] | IN($w[])) | reverse[] | select(IN($w[]))]} | select((.said | length) > 1 or ((.said[0] | length) > 1 and .said != ["this"]))] | sort_by([-(.said | length), .d, .a]) | first
  | if . == null then null else "its text says " + (.said | map("\"\(.)\"") | join(" and ")) + ", and the fix changed " + (if .a | contains(".") then (.d | in_dir) + .a else "a \(.a) block" end) end;
# Whether the fix changed any Terraform code, comments and descriptions aside.
def code_changed: .capped > 0 or any(.entries[]; (.path | endswith(".tf")) and ((.inert | not) or (.trigger_ids | length) > 0));
# Whether the engine sees no change of one file's code and no changed description: the caller compares the lines.
# A comment inside an expression is a changed value here, so any other changed value is left to behaviour.
def file_inert($b; $f): all(.files[] | select(.path == $f); .parsed and all(.blocks[]; .status == "edited" and all(.attributes[]; .name != "description")))
  and any($b.entries[]; .path == $f and .inert and (.trigger_ids | length) == 0);

# Clauses 1 to 3 of write-path.md, Allowed Paths, on one path: "" when they hold, else the clause.
def path_clause($prefix):
  if (path_grammar | not) or (under($prefix) | not) then "grammar"
  elif (test("\\.(tf|tfvars|md)$|\\.tftest\\.hcl$") | not) then "suffix"
  elif (split("/") | any(.[]; ascii_downcase == "wrappers")) or (split("/") | .[-1] | ascii_downcase) == "changelog.md" then "reserved"
  else "" end;

# The entries of `git ls-tree -r -t -z --full-tree` as {path: mode}; null when a record does not parse.
def tree_modes:
  if . == "" then [] else split("\u0000") | if .[-1] != "" then null else .[:-1] end end
  | if . == null then null else
      [.[] | index("\t") as $i | select($i != null) | {m: .[0:$i], p: .[$i + 1:]}
       | select((.m | test("^[0-7]{6} (blob|tree|commit) [0-9a-f]{40,64}$")) and .p != "")] as $e
      | if ($e | length) != length then null else ($e | map({(.p): .m[0:6]}) | add // {}) end
    end;
# The records of `git diff-tree -r -z --raw --no-renames` as [{path, om, nm}]; null when one does not parse.
def raw_records:
  if . == "" then [] else split("\u0000") | if (length % 2) != 1 or .[-1] != "" then null else .[:-1] end end
  | if . == null then null else
      [range(0; length; 2) as $i | {meta: .[$i], path: .[$i + 1]}
       | (.meta | capture("^:(?<om>[0-7]{6}) (?<nm>[0-7]{6}) [0-9a-f]{40,64} [0-9a-f]{40,64} [ADMT]$")) as $c
       | select(.path != "") | {path, om: $c.om, nm: $c.nm}] as $r
      | if ($r | length) != (length / 2) then null else $r end
    end;

# Clauses 1 to 5 on records [{path, om, nm}] between the parent tree $a and the new tree $b, both
# {path: mode}. $e lists the mapped wrappers the caller found to meet clause 3's exception; only a
# modified record of one passes clause 3. Output {refused: [{path, clause}], md: [{path, om, nm}]}:
# md, the .md paths clause 6 judges, only when nothing is refused.
def clauses($a; $b; $x; $e):
  [.[] | .path as $p
   | ($p | path_clause($x)) as $c0
   | (if $c0 == "reserved" and ($p | IN($e[])) and .om != "000000" and .nm != "000000" then "" else $c0 end) as $c
   | (if $c != "" then $c
      elif any(.om, .nm; IN("000000", "100644") | not) then "mode"
      elif any($p | split("/") | range(1; length) as $i | .[0:$i] | join("/") | ($a[.], $b[.]); . != null and . != "040000") then "ancestors"
      else "" end) as $why
   | {path: $p, om, nm, clause: $why}]
  | {refused: map(select(.clause != "") | {path, clause}),
     md: (if all(.[]; .clause == "") then map(select(.path | endswith(".md")) | {path, om, nm}) else [] end)};

# Input {raw, par, new, prefix, except}: the git output of one commit against its parent, and the
# wrappers clause 3 excepts. null when an input does not parse or the prefix is malformed.
def path_rule:
  (.raw | raw_records) as $r | (.par | tree_modes) as $a | (.new | tree_modes) as $b | .prefix as $x | (.except // []) as $e |
  if $r == null or $a == null or $b == null or ($x | prefix_ok | not) then null else $r | clauses($a; $b; $x; $e) end;

# The staging invariants: input {paths, par, new, prefix}, paths the NUL-separated changed and
# untracked paths of the work tree, new the work tree as a listing in ls-tree form (the paths and
# their existing components, by lstat), except the wrappers clause 3 excepts. The same clauses 1 to 5.
def stage_rule:
  (.par | tree_modes) as $a | (.new | tree_modes) as $b | .prefix as $x | (.except // []) as $e |
  if $a == null or $b == null or ($x | prefix_ok | not) then null
  else [.paths | split("\u0000")[] | select(. != "")] | unique | map({path: ., om: ($a[.] // "000000"), nm: ($b[.] // "000000")})
    | clauses($a; $b; $x; $e) end;

# The selection rule, shared by the docs step and clause 6. Input {tf, readme, links, prefix}: tf
# the NUL-separated paths changed between the frozen merge base and the documented tree, readme the
# README.md paths that exist in that tree, links the directories that hold a .tf that is a link.
# Output [{readme, entry, dir, label, stale}]: entry is the README relative to the module root, dir
# its directory in the docs pass's form ("." for the module root). Wrapper paths are not selected.
def docs_selection:
  .prefix as $x | .readme as $r | .links as $l |
  [.tf | split("\u0000")[] | select(endswith(".tf") and (split("/") | any(.[]; ascii_downcase == "wrappers") | not))
   | (split("/") | .[:-1] | join("/")) as $d
   | (if $d == "" then "README.md" else $d + "/README.md" end) as $m
   | select(($m | under($x)) and ($m | IN($r[])))
   | {readme: $m, d: $d}] | unique_by(.readme)
  | map((if $x == "" then .readme else .readme[($x | length) + 1:] end) as $e
    | (if $e == "README.md" then "." else $e[0:-10] end) as $dir
    | {readme, entry: $e, dir: $dir, label: (if ($dir | test("^[ -~]{1,200}\\z")) then $dir else "an unprintable path" end),
       stale: (if (.d | IN($l[])) then "a .tf in its directory is a symbolic link" else null end)});

# --- Captured state --------------------------------------------------------------------------

# What a pull request's body says about breaking changes: each line that names them, a heading with the line under it.
def breaking_lines: (. // "") | gsub("<!--[\\s\\S]*?-->"; "") | [split("\n")[] | gsub("^\\s+|\\s+$"; "") | select(. != "")] as $l
  | [range($l | length) as $i | select($l[$i] | test("breaking"; "i")) | $l[$i] + (if ($l[$i] | test("^#|:$")) and $l[$i + 1] != null then " " + $l[$i + 1] else "" end) | shown | .[0:200]] | .[0:3];
def user_of: {id: .user.id, login: .user.login, type: .user.type};
def repo_of: if . == null then null else {full_name, archived, private, default_branch, permissions} end;
# Input: the raw reads of prepare (or of pre-push), as one object; output: the state file.
def state_of:
  {format: 1, repo, number, failed, token: (.token | if . == null then null else {id, login, type} end),
   ci, commit_identity: .commit,
   pr: (.pr | {state, merged, draft, locked, active_lock_reason, maintainer_can_modify, user: user_of,
     breaking: (.body | breaking_lines),
     head: {sha: .head.sha, ref: .head.ref, repo: (if .head.repo == null then null else {full_name: .head.repo.full_name} end)},
     base: {sha: .base.sha, ref: .base.ref, repo: {full_name: .base.repo.full_name}}}),
   base_repo: (.base | repo_of), head_repo: (.head | repo_of),
   merge_base_compare: (.compare.merge_base_commit.sha // null),
   change_set: ([.files[]? | .filename, (.previous_filename // empty)] | unique),
   comments: [
     (.reviews[]? | select((.body // "") != "") | {kind: "review", id, commit: .commit_id, user: user_of, author_association, body,
        path: null, line: null, reply_to: null, created_at: .submitted_at, updated_at: .submitted_at}),
     (.rcomments[]? | {kind: "thread", id, commit: .original_commit_id, user: user_of, author_association, body, path,
        line: (.line // .original_line), reply_to: (.in_reply_to_id // .id), created_at, updated_at}),
     (.icomments[]? | {kind: "conversation", id, user: user_of, author_association, body,
        path: null, line: null, reply_to: null, created_at, updated_at})],
   checks_pinned: (if .pinned_ok then {total: ((.runs | length) + (.statuses | length))} else {total: null} end)};

# --- Feedback items --------------------------------------------------------------------------

# Input {state, findings}: the frozen item set. Findings are the round-0 review's, repository-relative.
# The role a finding item takes: that of the account the review is posted under.
def own_role:
  if same_id(.token.id; .pr.user.id) then "change-author" elif (.base_repo.permissions | push_perm) then "maintainer" else "other" end;
def items_of:
  .state as $s | $s.token.id as $tok | $s.pr.user.id as $au | ($s | own_role) as $own |
  [ (.findings[] | {id, source: "finding", origin: "reviewer", role: $own, eligible: true,
       file, line, text: (.summary + "\nFix: " + .suggested_fix), fingerprint: (fp("") | tojson), reply: null}),
    ($s.comments[] | select((.id | canon) and (.reply_to == null or (.reply_to | canon))) |
      (if .kind == "thread" then "T" elif .kind == "review" then "V" else "C" end) as $k |
      origin($tok; $au) as $o |
      # An own review speaks of the commit it was written for: on another head it is a comment like any other.
      ($o == "self" and .kind != "conversation" and .commit != $s.pr.head.sha) as $old |
      {id: "\($k)-\(.id)", source: (if .kind == "review" then "conversation" else .kind end), origin: $o, role: role($au),
       eligible: ($o == "self" and ($old | not)), written_for: (if $old then .commit // "an unknown commit" else null end), file: .path, line, text: (.body // ""), fingerprint: null,
       reply: (if .kind == "thread" then "repos/\($s.repo)/pulls/\($s.number)/comments/\(.reply_to)/replies"
               else "repos/\($s.repo)/issues/\($s.number)/comments" end)}) ];

# Input: the state. The comments a review plan covers: those created at or before $read_at (ISO-8601
# UTC with Z, so string order is time order). edited lists the item ids (T-, V- or C- and the id) of kept comments changed after
# $read_at; later counts the comments created after it. A time that is not in that form never
# proves a comment older: it counts as later, or as an edit of a kept comment.
def plan_comments($read_at):
  def ts: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z");
  [.comments[] | select((.created_at | ts) and .created_at <= $read_at)] as $k
  | {keep: $k,
     edited: [$k[] | select(((.updated_at | ts) and .updated_at <= $read_at) | not) | "\(if .kind == "thread" then "T" elif .kind == "review" then "V" else "C" end)-\(.id)"],
     later: ((.comments | length) - ($k | length))};

# Input: the state. The pin of the pinned head, from the state's own pull request read and the
# merge base clone froze (null before clone, which no plan's pin equals).
def state_pin: {pr: (.pr + {number: .number}), merge_base: .frozen.merge_base} | live_pin;

# The reply endpoint of a comment item, rebuilt from the pinned state and the item id alone.
def reply_endpoint($id):
  . as $s | ($id | capture("^(?<k>[TCV])-(?<n>[1-9][0-9]{0,18})$")? // null) as $m |
  if $m == null then null
  else ({"T": "thread", "V": "review", "C": "conversation"}[$m.k]) as $kind |
    [$s.comments[] | select(.kind == $kind and (.id | canon) and (.id | tostring) == $m.n)] as $c |
    if ($c | length) != 1 then null
    elif $kind == "thread" then ($c[0].reply_to | if canon then "repos/\($s.repo)/pulls/\($s.number)/comments/\(.)/replies" else null end)
    else "repos/\($s.repo)/issues/\($s.number)/comments" end
  end;

# Input: a table of answers, {item, decision, round}. The latest per item. A no-request answers a bot alone: on a
# person's item it is no answer, whoever wrote it.
def last_answers($items): ([$items[] | select(.role == "bot" and .source != "finding") | .id]) as $bots
  | reduce (.[] | select(.decision != "no-request" or (.item | IN($bots[])))) as $t ({}; .[$t.item | tostring] = $t);
# Input: the frozen items. The comment items one reply each is written for: all but a bot's notice that asks for nothing.
def to_answer($table): . as $items | ($table | last_answers($items)) as $last | [.[] | select(.source != "finding" and $last[.id].decision != "no-request")];
# Input: a finding of a review, with intact as judged has it; $rows the rows of every counted round, $f the output of in_force, $scope as for
# answer_holds. d is the answer of the user that holds for it, or null; closed whether the finding is closed on that answer, and left
# whether by the answer itself, with no round.
def user_on($rows; $f; $scope): . as $x | if $f.decisions == [] then {d: null, left: false, closed: false} else
  (finding + {intact} | answer_for($x.id; $f; $scope)) as $d | ([$rows[] | select($d != null and .item == $x.id and .round > $d.rounds)] | last) as $after
  | ($d != null and $after == null and ($d | at_once)) as $left | {$d, $left, closed: ($left or ($after != null and ($after.decision | closing)))} end;
# Input: the reviews of one tree, the last one first, each {round, findings}. The findings no later review repeats, each once. One
# finding is answered by one of its rule, file and block: with the same words, those of the fix too, that on the same line first,
# else by the only one of its rule on its line, when it is the only one there itself. The tree is the same, so the line is
# unchanged. But one that an answer of the user closed answers by its line alone only what that answer holds for: other words on the line
# may be another defect, and nobody decided it. In doubt both stay: one listed twice costs nothing, one lost does.
# $rows, $f and $scope as for unanswered.
def unrepeated($rows; $f; $scope): def at: [fp("")[0:2], .line]; def same($o): .summary == $o.summary and .suggested_fix == $o.suggested_fix;
  def pass(f): reduce .left[] as $x ({left: [], seen: .seen}; ([.seen | to_entries[] | select([.value, $x] | f) | .key] | first) as $i
    | if $i == null then .left += [$x] else .seen |= .[:$i] + .[$i + 1:] end);
  def rest($seen): [.[] | at] as $a | [$seen[] | at] as $b | {left: ., seen: $seen}
    | pass(.[1] as $x | .[0] | like($x; 3) and same($x) and .line == $x.line)
    | pass(.[1] as $x | .[0] | like($x; 3) and same($x))
    | pass((.[1] as $x | .[0] | like($x; 3) and .line != null and .line == $x.line and all($a, $b; map(select(. == ($x | at))) | length == 1))
        and (.[1] as $x | .[0] | user_on($rows; $f; $scope) as $u | ($u.closed | not) or ($x | finding + {intact} | answer_holds($u.d; $scope)))) | .left;
  . as $all | reduce $all[1:][] as $r ({seen: ($all[0].findings // []), out: []}; .seen as $s | ($r.findings | rest($s)) as $new | .out += ($new | map(. + {round: $r.round})) | .seen += $new) | .out;
# Input: a text that becomes public. Why it is not fit for that, one string for each reason: $w holds the ids and rules of
# the run, the user's answers and own, the text of the change itself; $commit says that it is a commit message, $owner that the
# user asked for their decisions in it. When in doubt a text passes: the gate prints it whole, and the user reads it.
def public_hits($w; $commit; $owner): . as $t | def plain: [ascii_downcase | scan("[a-z0-9_]+")] | " " + join(" ") + " ";
  def runs($n): [ascii_downcase | scan("[a-z0-9_]+")] | . as $a | range(0; length - $n + 1) | " " + ($a[.:. + $n] | join(" ")) + " ";
  ($t | plain) as $n | ($w.own // "" | plain) as $own | ($t | ascii_downcase | gsub("[ \\t]+"; " ")) as $l
  | ([$t | scan("[A-Za-z0-9-]+") | select(IN($w.ids[]) or test("^(R[0-9]-)?[FTCV]-[0-9]{3,}$"))] | unique | select(length > 0) | "it names \(.[0:3] | join(", ")), which nobody outside this run can look up"),
    ([$w.rules[] | select(. as $r | $t | contains($r))] | select(length > 0) | "it names the review rule \(.[0] | shown)"),
    (select($commit and ($t | test("(^|\\n)[ \\t]*\\|[^\\n]*\\|[ \\t]*(\\n|$)"))) | "it holds a table"),
    (select($l | test("\\b(review(er)?('s)?|duplicate( of)?( the| a)?) finding\\b|\\bfindings? (of|in|from) (the|a|an|this|our) ([a-z]+ )?review|\\bthe review(er)? (also )?(questioned|asked|found|flagged|noted|raised|says|said)\\b|\\bdisposition (table|row)|\\bdispositions\\.json|(^|\\n) ?disposition:")) | "it points at a review or a finding that its reader cannot see"),
    (select($owner | not) | ($l | gsub("\\s+"; " ")) as $one | [($one | match("\\b(decided|chosen|confirmed|approved|requested|asked for|preferred|wanted|answered) by (the |our )?(owners?(?! of\\b)|maintainers?)\\b|\\bthe (owner|maintainer)s? (has |have |had |also )?(decided|chose|chosen|prefers?|preferred|wants?|wanted|asked|asks|requested|requests|confirmed|agreed|picked|answered|approved)\\b|\\b(agreed|confirmed|approved|decided|chosen) with (the |our )?(owners?(?! of\\b)|maintainers?)\\b|\\bper (the (owners?(?! of\\b)|maintainers?)\\b|(owner|maintainer)('s)? (decision|request|choice|wish|answer))|\\bthe (owner|maintainer)'s ([a-z]+ )?(decision|choice|answer|wish|request|words)\\b").string),
        ($l | match("(^|[.!?:;(] ?|\\n ?)(- )?(owner|maintainer) (has |had |also )?(decided|chose|asked|wants|wanted|requested|prefers|preferred|confirmed|approved|agreed)\\b|(^|[.!?] |\\n ?)(- )?(the )?(owner|maintainer)('s)? (decision|choice|request|answer) ?:|(^|\\n)[^a-z\\n]*decided[^a-z\\n]*:").string),
        (select($w.choices | length > 0) | $l | match("(^|[.!?] |\\n ?)(- )?(the )?user (has |had |also )?(decided|chose|chosen|confirmed|approved|agreed|asked|wants|wanted|requested)\\b").string),
        ($w.choices[] | . as $c | first($c | runs(5) | select(. as $r | ($n | contains($r)) and ($own | contains($r) | not))),
          (([scan("[A-Za-z0-9_]+")] | length) as $all | select($all > 1 and ($one | test("\\bby the user\\b|\\bthe user (has |had |also )?(decided|chose|asked|wants|wanted|requested|answered)\\b"))) | first($c | runs([3, $all] | min) | select(. as $r | $n | contains($r)))))]
      | map(gsub("^\\s+|\\s+$"; "") | shown) | select(length > 0) | "it says who decided, or holds the user's own words: " + (unique | .[0:3] | map("\"\(.)\"") | join(", ")));
# A note of a review, what it saw and did not file, as the reviewer's findings-schema.md has it: {rule_id, file, line, reason}, a
# reason of at most 200 characters, a path inside the module and a line from 1 or none.
def note_ok: type == "object" and keys == ["file", "line", "reason", "rule_id"]
  and all(.file, .reason, .rule_id; type == "string" and test("\\S") and length <= 200) and (.file | test("^/|(^|/)\\.\\.(/|$)") | not)
  and (.line == null or (.line | type == "number" and . == floor and . >= 1));
# Input: a review's list of notes. Those in that form, 10 at most; the caller counts the rest. A name that is no rule of $rules,
# the registry, and no check is dropped, and the note stays: its place and its reason are what the user needs.
def notes_kept($rules): [.[] | select(note_ok) | if .rule_id | IN($rules[]) or test("^Check [A-H]\\z") then . else .rule_id = null end][:10];
# Input: a row of a disposition table with its round; $notes the notes of the run, $files {<round>: the files that round changed},
# $links as in in_force, $log decisions.json. A row that closes a note, under its own id or that of a finding it became, or a finding
# the user asked for work on when the last review did not have it, is work only when its round changed the file of that note or finding,
# or the other file the row names for it: changed is that file. One that leaves the code as it is closes it too when the user's latest
# answer before the round says so, leave. Else it stays open: the decision reads unworked, with at, that file, and of, the id it is known by.
def worked($notes; $files; $links; $log): . as $r | ($r.item | strings | root($links)) as $id | (first($notes[] | select(.id == $id)) // null) as $n
  | ([$log[] | select(.kind == "decision" and .rounds < $r.round and (.item | root($links)) == $id)] | last) as $d
  | (if $n then $n.file elif $d.late then $d.fingerprint | fromjson | .[1] else null end) as $at
  | if $at == null or (.decision | closing | not) then .
    else [($at, $r.file) | strings | select(IN($files[$r.round | tostring][]?))] as $c
      | if $c != [] then .changed = $c[0]
        elif (.decision | IN("reject", "out-of-scope")) and $d.leave == true then .
        else .decision = "unworked" | .at = $at | .of = (if $n then $id else $r.item end) end end;
# Input: the log; $links as in in_force. The latest answer on each finding, note and comment, in finding its first id. in_hand: of those, what
# a round has to work on, so none that closed its item itself.
def answered($links): [.[] | select(.kind == "decision") | .finding = (.item | root($links))] | group_by(.finding) | map(last);
def in_hand($links): answered($links) | map(select(at_once | not));
# Input: the rows of every counted round; $links as in in_force, $log decisions.json. {id, round, file} of each finding, note or comment
# a round closed, under the first id of its history, and {id, round, left} of each one the user's answer closed with no round, its round
# the last one started by then.
def closures($links; $log): [.[] | select(.decision | closing) | {id: (.item | root($links)), round, file: .changed}]
  + [$log | answered($links)[] | select(at_once) | {id: .finding, round: .rounds, left: true}] | unique_by(.id);
# Input: what unrepeated gives, each with intact as judged has it; $rows the rows of every counted round, $f the output of in_force, $scope
# as for answer_holds. Without those a round closed on an answer of the user that holds for them: the last one that does, also when they
# answered its finding again since, on other words. left marks one that such an answer closed with no round. One the maintainer closed
# with no such answer has that row in answer: no edit and no user stands behind it.
def unanswered($rows; $f; $scope): map(. as $x | user_on($rows; $f; $scope) as $u | ([$rows[] | select(.item == $x.id and (.decision | closing))] | last) as $r
  | if $u.left then .left = true elif $u.closed then empty
    elif $u.d == null and $r != null then .answer = ($r | {round, decision, reason}) else . end);
# Input: a finding of an earlier review. The item it is once the user answers it.
def late_item: finding + {source: "finding", late: true, apply: true};
# Input: the output of in_force; $have the first ids of the findings the last review has. The findings of earlier reviews the user asked
# for work on and no round did, each as its answer has it, so also when the tree changed since.
def late_items($have): .decisions[] | select(.late and .state == "open" and (.finding | IN($have[]) | not))
  | .last + {file: (.last.fingerprint | fromjson | .[1]), line: (if .takes == [] then .line else .takes[-1].line end), source: "finding", late: true, apply: true};
# The notes of the run, $RUN/notes.json: {id, round, tree, rule_id, file, line, reason} each, the file repository-relative and
# the id for good. Input: that list; $new a review's notes, $round and $tree its own, $over what closures gives. A note
# is one there is already, and not closed: first one with its words at its very place, or the only one of its rule on that line of
# the same tree where the new one is the only one too; then one with its words elsewhere in the file. One there is stands for one
# new one. It keeps the id and takes the later reason, line and tree. One that says again what a closed one said, by its words or
# its line, has that one in before.
def add_notes($new; $round; $tree; $over; $x):
  def at: [.rule_id, .file, .line]; def said: [.rule_id, .file, (.reason | ascii_downcase | [scan("[a-z0-9_]+")])];
  . as $all | (reduce ($new[] | .file = (if $x == "" then .file elif .file == "." then $x else $x + "/" + .file end)) as $n ([]; if any(.[]; at == ($n | at) and said == ($n | said)) then . else . + [$n] end)) as $new
  | [to_entries[] | select(.value.id | IN($over[].id) | not)] as $open
  # {<index of a new one>: the index of the one it is}, a pass for each test, whose input is [the one there, the new one].
  | def pass(same): reduce range($new | length) as $k (.; . as $t | $new[$k] as $n | if $t[$k | tostring] != null then . else
      (first($open[] | select((.key | IN($t[]) | not) and ([.value, $n] | same))) // null) as $m | if $m == null then . else .[$k | tostring] = $m.key end end);
  ({} | pass((.[0] | at) == (.[1] | at) and (.[0] | said) == (.[1] | said))
    | pass(.[1] as $n | $n.line != null and .[0].tree == $tree and (.[0] | at) == ($n | at) and ([$new[] | select(at == ($n | at))] | length) == 1 and ([$open[].value | select(at == ($n | at) and .tree == $tree)] | length) == 1)
    | pass((.[0] | said) == (.[1] | said))) as $is
  | reduce range($new | length) as $k ($all; $new[$k] as $n | $is[$k | tostring] as $i
    | if $i != null then .[$i] += {round: $round, tree: $tree, line: $n.line, reason: $n.reason}
      else ([$all[] | select((.id | IN($over[].id)) and (said == ($n | said) or ($n.line != null and at == ($n | at)))) | .id] | last) as $b
        | . + [{id: "N-\("00\(length + 1)"[-3:])", round: $round, tree: $tree} + $n + (if $b == null then {} else {before: first($over[] | select(.id == $b) | {id, round, file} + (if .left then {left} else {} end))} end)] end);
# Input: that list. Those the user has not taken: first one they took before under another id, then the latest review's.
def open_notes($taken): map(select(.id | IN($taken[]) | not)) | sort_by(.before == null, -.round, .id);
def note_line: "seen, not filed: \(.id) \(.rule_id // "rule: none named" | shown) \(.file | shown)" + (if .line then ":\(.line)" else "" end) + " (round \(.round))" + (.before | if . == null then "" else ", noted and taken before as \(.id), " + (if .left then "" else "round \(.round) " end) + (if .left then "left as you decided" elif .file then "changed \(.file | shown)" else "closed it" end) end) + ": \(.reason | split("\n") | join(" ") | shown)";
# Input: the open notes to print, 10 at most; $run the run directory, $no why no round can take one now, or "".
def note_lines($run; $no): (.[0:10][] | note_line), (select(length > 10) | "seen, not filed: \(length - 10) more in \($run)/notes.json"),
  (select(length > 0) | if $no == "" then "to have a round take one of them: decide \($run) --item <note id> --choice <the user\u0027s words>; the others ask nothing" else "no round can take a note now: \($no)" end);
# Input: a note the user took. The item a round gets for it: like a finding, and it stays until a round that counts closes it.
def note_item: {id, file, line, text: .reason, fingerprint: ({rule_id, file, summary: .reason, suggested_fix: "", severity: "NOTE"} | fp("") | tojson), source: "finding", note: true, apply: true};
def drafts_ok: type == "array" and all(.[]; type == "object" and (.item | type == "string") and (.body | type == "string" and test("\\S"))) and (map(.item) | unique | length) == length;
# Input: the reply drafts, {item, body}, $want the ids to answer. Each with its endpoint; out says why one is not offered.
def reply_drafts($state; $want): [.[] | {item, body} | .endpoint = (.item as $i | $state | reply_endpoint($i))
  | .out = (if .item | IN($want[]) | not then "no comment to answer" elif .endpoint == null then "no thread to answer in" else null end)];

# --- What every caller feels ------------------------------------------------------------------

# Input: the behaviour report of the merge base against the tree to push; $pinned the same against the pinned head. A
# line for each provider or Terraform minimum and each default that differs, outside examples, tests and wrappers. Only a
# provider's constraint is read down to its version: a default with a version attribute is a value like any other. Of a
# value it shows the part that differs, line by line when it has several, with ... where it was cut.
def caller_lines($pinned):
  def ver($t): . as $e | (select($t.address == "terraform" and ($t.attribute // "" | startswith("required_providers."))) // "none" | capture("version\\s*=\\s*\"(?<v>[^\"]*)\"").v) // ($e // "none");
  def key: [.file, .address, .attribute, .head_expr];
  def vis: gsub("\t"; "\\t") | gsub("\r"; "\\r") | shown;
  # 80 characters of a line, from just before the first one that differs in $o.
  def part($o): explode as $m | ($o | explode) as $n | (first(range(0; $m | length) | select($m[.] != $n[.])) // ($m | length)) as $p
    | (if $p < 60 then 0 else $p - 20 end) as $i | (if $i > 0 then "..." else "" end) + (.[$i:$i + 80] | vis) + (if length > $i + 80 then "..." else "" end);
  # The lines of a value that differ, with one line before and after them: $i lines are the same before, $s after.
  def side($t; $m; $n; $i; $s): ([$i - 1, 0] | max) as $a | ([($m | length) - $s + 1, ($m | length)] | min) as $z
    | "  \($t) | " + ((if $a > 0 then "..." else empty end), (range($a; [$z, $a + 12] | min) | . as $j | $m[$j] | part($n[$j] // "")), (if $z < ($m | length) or $z > $a + 12 then "..." else empty end));
  [$pinned.triggers[] | key] as $k
  | (.triggers[] | select([.category, .also_categories[]?] | any(IN("provider-version-floor-change", "default-change")))
    | select(.file | test("(^|/)(examples|tests|wrappers)/") | not) | . as $t | (.base_expr | ver($t)) as $b | (.head_expr | ver($t)) as $h | select(.base_expr != null and $b != $h)
    | ("every caller: \(.file | dir_of | in_dir)\(.address) \(.attribute // "")" | .[0:200] | shown) as $what | (if key | IN($k[]) then "" else ", by the fix" end) as $by
    | ($b | split("\n")) as $x | ($h | split("\n")) as $y
    | if ($x | length) == 1 and ($y | length) == 1 then "\($what): \($b | part($h)) -> \($h | part($b))\($by)"
      else (first(range(0; $x | length) | select($x[.] != $y[.])) // ($x | length)) as $i
        | (first(range(0; [($x | length), ($y | length)] | min - $i) | select($x[-1 - .] != $y[-1 - .])) // ([($x | length), ($y | length)] | min - $i)) as $s
        | "\($what)\($by):", side("old"; $x; $y; $i; $s), side("new"; $y; $x; $i; $s) end),
    (if .capped > 0 then "every caller: more changes than mtf-facts reports" else empty end);
# Input: text. Whether it names the path $p, whole or relative to the module root $x.
def names_path($p; $x): [splits("[^A-Za-z0-9._/-]+") | sub("[.]+$"; "")] | any(.[]; . == $p or ($x != "" and $x + "/" + . == $p));

# Input: the reply drafts, each with its endpoint. The items whose body the token user already posted to
# that thread or conversation: $threads and $conv are the pull request's review and issue comments, read now.
# $old is the state's comments: one that was there at prepare is no post of this run.
def posted_already($me; $threads; $conv; $old):
  def norm: gsub("\\r"; "") | sub("\\s+$"; "");
  [$old[] | select(.kind == "thread") | .id] as $ot | [$old[] | select(.kind == "conversation") | .id] as $oc |
  [.[] | .endpoint as $e | (.body | norm) as $b
   | select(any((if ($e | endswith("/replies")) then ($threads[] | select(.id | IN($ot[]) | not) | select(.id as $id | (.in_reply_to_id // $id) as $top | $e | endswith("/comments/\($top)/replies"))) else ($conv[] | select(.id | IN($oc[]) | not)) end);
       same_id(.user.id; $me) and ((.body // "") | norm) == $b))
   | .item];

# The verification record in the line form of pr-review's verify-pass.md, Records, as review-run.sh
# writes it into the handover (its VERIFY_LINES_JQ); tests/pr-fix-test.sh holds the two equal.
def verify_lines:
  def side_base: if . == null then ""
    elif .record == "code-result" then (if .validate == 0 then "new under this change" else "already failing at the base" end)
    elif .record == "init-failed" then "already failing at the base"
    elif .record == "absent-at-base" then "absent at base"
    elif .record == "base-unavailable" then "merge base not available"
    elif .record == "not-run-environment" then "merge base not run: environment"
    elif .record == "not-run-limit" then "merge base not run: command limit"
    elif .record == "not-run-budget" then "merge base not run: budget"
    else "merge base not available" end;
  def ln: if .line then ": " + .line else "" end;
  "example selection: \(.selection.tool)" + (if .selection.fallback then ", fallback \(.selection.fallback)" else "" end)
    + (if .selection.inert then ", inert: nothing to verify" else "" end),
  (.dirs[] | "\(.dir) (\(.affected)): " + (
    if .reason == "skipped-version-bump" then "not run: version bump only"
    elif .reason == "skipped-symlink" then "not run: symbolic link"
    elif .head.record == "code-result" then "terraform init -backend=false exit \(.head.init), terraform validate exit \(.head.validate)"
      + (if .head.validate != 0 then (.head | ln) + "; at the merge base: " + (.base | side_base) else "" end)
    elif .head.record == "init-failed" then "terraform init -backend=false exit \(.head.init), init failed" + (.head | ln)
    elif .head.record == "not-run-environment" then "not run: environment" + (.head | ln)
    elif .head.record == "terraform-absent" then "terraform absent"
    elif .head.record == "not-run-limit" then "not run: command limit"
    elif .head.record == "not-run-budget" then "not run: budget"
    else "verification input refused" end)
    + (if .outside then ", outside the sandbox, by authorization" else "" end));
