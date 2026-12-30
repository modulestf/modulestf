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
# (rule_id, repository-relative file, block address or "", severity); never a line.
def fp($prefix):
  [.rule_id, (if $prefix == "" then .file elif .file == "." then $prefix else $prefix + "/" + .file end), addr, .severity];
def open_sev: IN("CRITICAL", "HIGH", "MEDIUM");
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

# Input {history, round, limit, verdict, nonactionable}: history is the open set of each reviewed
# round, round 0 first, each a list of strings (a fingerprint as JSON text, or "item:<id>").
def loop_decision:
  .history as $h | ($h | length - 1) as $n | $h[$n] as $now |
  ([range(0; [$n - 1, 0] | max) | . as $k | msub($h[$k]; $h[$k + 1])[]] | unique) as $closed |
  if .verdict == "clean" or .verdict == "nits" then {stop: true, finished_review: true,
    reason: "the local verdict is \(.verdict): finished among attributable findings, \(.unattributed // 0) unattributed"}
  elif .nonactionable then {stop: true, finished_review: false, reason: "every open item is non-actionable"}
  elif $n >= 1 and any($now[]; IN($closed[])) then {stop: true, finished_review: false, reason: "no progress: a closed item reappears"}
  elif $n >= 1 and (msub($h[$n - 1]; $now) | length) == 0
  then {stop: true, finished_review: false, reason: "no progress: no item of the open set closed"}
  elif .round >= .limit then {stop: true, finished_review: false, reason: "round \(.round) is the last"}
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
# refs the indexes of those whose file names a declaration the fix dropped or changed (A6).
def attribution:
  .prefix as $x | .changed as $ch | (.same // []) as $sm | (.refs // []) as $rf |
  [.pinned[] | [.rule_id, .file, addr]] as $pk |
  [.findings | to_entries[] | .key as $i | .value | .file as $f | ([.rule_id, fp($x)[1], addr] | IN($pk[])) as $a3 |
    ( ($f != "." and ($f | path_grammar | not))
      or ($f | IN($ch[]))
      or ($f != "" and $f != "." and (($f | dir_of) as $d | any($ch[]; endswith(".tf") and dir_of == $d)))
      or $a3
      or (.severity | IN("HIGH", "CRITICAL"))
      or ($i | IN($rf[])) ) as $a
    | ($a and ($i | IN($sm[]))) as $late
    | {a: $a, late: $late, f: (.file = fp($x)[1])}]
  | {attributable: map(select(.a) | .f), unattributed: map(select(.a | not) | .f), late: map(select(.late) | .f)};
# The multiset union by maximum of lists of values: a tuple late in two rounds counts once.
def mmax: [.[] | counts] as $c | [$c[] | keys[]] | unique
  | [.[] as $k | ([$c[] | .[$k] // 0] | max) as $n | range($n) | $k | fromjson];
# The introduced tuples of a round: the round's attributable tuples less its late ones, against the
# pinned head's tuples and the earlier rounds' late ones, each at its larger count, less this round's late ones.
def introduced_late($pin; $lb; $now; $late): introduced(msub([$pin, $lb] | mmax; $late); msub($now; $late));

# Input: the open findings the fix did not introduce, $all the round's attributable ones. A line for each: already
# in the pull request while its tuple occurs no more often than among the $proven ones, else unproven.
def held_lines($proven; $all): ($proven | counts) as $c | ($all | map(fp("")) | counts) as $n |
  .[] | (fp("") | tojson) as $k
  | (if $n[$k] <= ($c[$k] // 0) then "already in the pull request" else "on code the fix did not change; the cause may be the fix" end)
    + ": \(.rule_id) \(.file | shown)" + (if .line then ":\(.line)" else "" end) + " \(.severity)";

# --- The user's decisions (write-path.md, Decisions) -------------------------------------------

# What names a finding: its fingerprint without the severity, which one review and the next may rate apart, or null
# for a comment item, which keeps its id.
def lineage: if . == null then null else fromjson | .[0:3] | tojson end;
# The same with the rule and the file alone.
def fkey: if . == null then null else fromjson | .[0:2] | tojson end;
# Input: the findings of one review. unique: no other one has its lineage; alone: none has its rule and file.
def marks: ([.[].fingerprint | lineage // empty] | counts) as $n | ([.[].fingerprint | fkey // empty] | counts) as $m
  | map(.lineage = (.fingerprint | lineage) | .fkey = (.fingerprint | fkey)
    | .unique = (.lineage != null and $n[.lineage | tojson] == 1) | .alone = (.fkey != null and $m[.fkey | tojson] == 1));

# Input {reviews, said}: every review of the run in order, {round, findings: [{id, fingerprint}]}. Output {<id>: {root,
# name, fkey, lineage, ...}}: findings with one root are certainly one finding. A finding takes the root of an earlier
# one in two cases only:
# - both name the same block, and it is the only one of its rule, file and block in each review;
# - it is the only one of its rule and file in this review and in the one just before, no round whose work is in the
#   tree applied the earlier one, and at most one block name was ever given to the two.
# An empty block name is no name, so two findings without one are never the same by that alone.
def findings_of_run:
  .said as $said
  | reduce .reviews[] as $r ({of: {}, roots: {}, before: null};
      .roots as $roots | .before as $p | ($r.findings | marks) as $f
      | [$f[] | . as $x | (if .lineage | fromjson | .[2] != "" then .lineage else null end) as $nm
         | ([$roots[] | select($nm != null and $x.unique and .sure and .name == $nm)]
            + [$roots[] | . as $e | select($x.alone and .alone and .seen == $p and .fkey == $x.fkey and (.name == null or $nm == null)
                and (any($said[]; .done and .id == $e.id and .decision == "apply") | not))] | first) as $e
         | {id, root: ($e.root // .id), name: ($nm // $e.name), fkey, lineage, alone, sure: (if $nm == null then .alone else .unique end), seen: $r.round}] as $n
      | [$f[] | select(.unique | not) | .lineage] as $twice
      | .before = $r.round | .of += ($n | map({(.id): .}) | add // {})
      | .roots |= (map_values(if .name | IN($twice[]) then .sure = false else . end) + ($n | map({(.root): .}) | add // {})))
  | .of;

# The one answer to "which decision is in force for which finding". decide, the round's items and task, the gate, compare
# and the drafts all read this output and nothing else. Input {reviews, said, refused, decisions, gone}: said is every
# round's dispositions, {round, done, counted, basis, id, decision, reason, question}, done when the round's work is in
# the tree and counted when it was reviewed too; refused the addresses a commit was refused for, {round, address};
# decisions what the user said, in order, never changed; gone what the pull request adds and the tree lost. Output
# {of, said, decisions, open_removals}. Each decision has:
# - root, the finding or comment it is about; replaced, a later one is about the same;
# - remove and keep, the addresses it still lets go or keeps: the last decision about an address wins, and a later one on
#   the same finding, or on one named alike, takes its permissions back; lost, the others, {address, was, by};
# - held: the tree has it already, since a round applied it or an address it let go is gone;
# - row, the latest counted round's answer after it; state: replaced, held, open (no counted round acted on it),
#   closed (one closed it with no edit) or applied.
def in_force:
  . as $l | findings_of_run as $of | def root($id): $of[$id].root // $id;
  [$l.said[] | .root = root(.id)] as $said
  | [range($l.decisions | length) as $k | $l.decisions[$k] | . as $x | root(.item) as $r | $of[.item].lineage as $n
     | [$l.decisions[$k + 1:][] | .about = (root(.item) == $r) | .alike = (.about or ($n != null and $of[.item].lineage == $n))] as $later
     | [$said[] | select(.root == $r and .round > $x.rounds)] as $rows
     | .root = $r | .fkey = $of[.item].fkey | .replaced = any($later[]; .about)
     | .lost = [($x.remove[] as $a | [$later[] | select(.alike or (.keep | index($a)))] | last | select(.) | {address: $a, was: "remove", by: .item}),
                ($x.keep[] as $a | [$later[] | select(.remove | index($a))] | last | select(.) | {address: $a, was: "keep", by: .item})]
     | .remove -= [.lost[] | select(.was == "remove") | .address] | .keep -= [.lost[] | select(.was == "keep") | .address]
     | .held = (any($rows[]; .done and .decision == "apply") or any($x.remove[]; IN($l.gone[])))
     | .row = ([$rows[] | select(.counted)] | last)
     | .state = (if .replaced then "replaced" elif .held and .row.decision != "apply" then "held"
         elif .row == null or .row.reason == "wrapper-inputs" or (.row.decision | closing | not) then "open"
         elif .row.decision == "apply" then "applied" else "closed" end)] as $d
  | [$d[].remove[]] as $may
  | [$l.refused[] | select(.address | IN($may[]) | not)] as $no
  | {$of, decisions: $d, open_removals: ([$no[].address] | unique),
     said: [$said[] | .removal = ((.counted | not) and .decision == "apply" and (.round | IN($no[].round)))]};
# A decision in the user's words, with what a later one took back.
def words: .choice + (.lost | map("\(.address), which a later answer on \(.by) " + (if .was == "keep" then "lets go" else "keeps" end)) | unique
  | if length == 0 then "" else " (no longer so for " + join("; ") + ")" end);
# Whether two findings with different roots may still be one: the rule and file are the same, and no two block names differ.
def may_be($a; $b): $a.fkey == $b.fkey and ($a.name == null or $b.name == null or $a.name == $b.name);
# Input: a round's items; $f the output of in_force, $at the reviewed round they come from. decided: the decision in force
# for the item, with earlier, the item it was made on, when that is another id. answered: the choice on a finding of the
# same rule and file that is not certainly this one. rows: the latest round's answers on the item, or on a finding of an
# earlier review that may be it while no decision is in force.
def with_decisions($f; $at):
  [.[].id | $f.of[.].root // .] as $here
  | map($f.of[.id] as $n | ($n.root // .id) as $r | .id as $id
    | ([$f.decisions[] | select(.root == $r and (.replaced | not))] | last) as $d
    | .decided = (if $d == null then null else {choice: ($d | words), keep_inputs: $d.keep_inputs, rounds: $d.rounds, remove: $d.remove, state: $d.state, held: $d.held}
        + (if $d.item == $id then {} else {earlier: $d.item} end) end)
    | .carried = ($d != null and $d.held)
    | .answered = (if $d != null or $n == null then null else [$f.decisions[] | select((.replaced | not) and .fkey == $n.fkey and .basis < $at) | words] | last end)
    | .rows = ([$f.said[] | .own = (.root == $r)
        | select(.own or ($d == null and $n != null and (.root | IN($here[]) | not) and $f.of[.id] != null and may_be($f.of[.id]; $n)))]
        | (map(.round) | max) as $l | map(select(.round == $l))));
# Input: a round's items. What a decision on $id with these addresses meets: {id, was} to record it on that item, was the
# id the user named when an earlier review gave it, or {refuse}. An id of an earlier review is taken only for a finding
# that is certainly the same and that no round applied.
def take($f; $id; $addresses; $gone): [.[].id] as $now | ($f.of[$id].root // $id) as $r
  | ([$now[] | select(($f.of[.].root // .) == $r)] | first) as $same
  | [$now[] | select($f.of[.] != null and $f.of[$id] != null and $f.of[.].fkey == $f.of[$id].fkey)] as $like
  | if any($addresses[]; IN($gone[])) or any($f.decisions[]; .root == $r and .held)
    then {refuse: "this run has carried it out already, so nothing is recorded: do not push, start a new run and give the answer there"}
    elif $id | IN($now[]) then {$id}
    elif $same != null and (any($f.said[]; .done and .root == $r and .decision == "apply") | not) then {id: $same, was: $id}
    elif ($like | length) > 0
    then {refuse: "\($id) is a finding of an earlier review. \($like | join(" or ")) may be another one, or a round worked on it since, so nothing is recorded: ask the user about \($like | join(" or ")) and give that id"}
    else {refuse: "no open item \($id), so nothing is recorded: for another answer on an item this run has closed, do not push, start a new run and give the answer there"} end;
# The permissions that stand, a line each.
def standing: .[] | .item as $i | .remove[] | "may remove: \(shown) (\($i | shown))";
# The addresses of $added, what the pull request adds, that a finding's fix says to remove: a sentence that opens with
# the verb, and its code spans up to the first word that says where they stand.
def removes($added): (.file // "" | dir_of | in_dir) as $d
  | [.text | sub("^[\\s\\S]*?\nFix: "; "") | split(". ")[] | select(test("^\\s*(remove|delete|drop|disable)\\b"; "i")) | split("`") as $t
      | (first(range(0; $t | length; 2) | select($t[.] | test("\\b(from|in|inside|of|under)\\b"; "i"))) // ($t | length)) as $end | range(1; $end; 2) | $t[.]
      | if test("^(resource|data) \"[^\"]+\" \"[^\"]+\"$") then capture("^(?<k>[a-z]+) \"(?<t>[^\"]+)\" \"(?<n>[^\"]+)\"$") | (if .k == "data" then "data." else "" end) + "\(.t).\(.n)"
        elif test("^(variable|output|module) \"[^\"]+\"$") then capture("^(?<k>[a-z]+) \"(?<n>[^\"]+)\"$") | (if .k == "variable" then "var" else .k end) + ".\(.n)"
        else ., "var." + ., "output." + . end | $d + . | select(IN($added[]))] | unique;
# Input: a round's items. removes: what the fix of an item would take away, and who names it, one string or null.
def with_removes($added; $f): . as $all | map(. as $i | .removes = (if .source != "finding" then null else removes($added) | if length == 0 then null else . as $a
  | ([$a[] | sub("^[^:]*:"; "") | if test("^(var|output|module)\\.") then sub("^[^.]*\\."; "") else ., split(".")[-2] end] | unique) as $w
  | [($all[] | select(.id != $i.id and (.text as $t | any($w[]; . as $x | $t | contains($x)))) | .id), ($f.decisions[] | select((.replaced | not) and any(.keep[]; IN($a[]))) | "your answer on \(.item)")] as $by
  | "\($a[0:4] | join(", "))" + (if ($a | length) > 4 then " and \(($a | length) - 4) more" else "" end)
    + (if ($by | length) == 0 then "" else "; named by " + ($by[0:6] | join(", ")) end) end end));
# person: the item's fix changes the inputs of a module with a generated wrapper, which no round can do;
# it is then no item to edit for. open: why the item waits for the user, or null. settled: no round has work on it, since
# the user answered it and a counted round closed it on that answer with no edit, or it is a person's. One a round edited
# for and the review raises again still has work, and so has one that only a refused round answered.
def with_state:
  map(.rows as $rows | (.decided.rounds // -1) as $dr
    | .person = (any($rows[]; .own and .reason == "wrapper-inputs") and (.decided.keep_inputs != true or any($rows[]; .round > $dr)))
    | .open = (if (.apply | not) then null
        elif any($rows[]; .round > $dr and (.decision | IN("needs-decision", "unclear"))) then "the last round left it to the user"
        elif any($rows[]; .round > $dr and .removal) then "commit refused a removal that this item may have asked for"
        elif .answered != null then "you answered a finding of this rule in this file before: \(.answered | shown); does it hold here?"
        elif .decided == null and .source == "finding" and (.text | test("\nFix: needs decision:")) then "its fix is a choice"
        elif .decided == null and .removes != null then "its fix removes what the pull request adds: \(.removes | shown)"
        else null end)
    | .question = ([$rows[].question | strings] | first // null)
    | .settled = (.person or (.open == null and .decided.state == "closed"))
    | del(.answered, .removes, .rows, .decided.state?, .decided.held?)
    | if .person then .apply = false else . end);
# Input: the items after a comparison. Whether the next round would have nothing to do for any item that blocks.
def no_work: [.[] | select(if .source == "finding" then .fingerprint | fromjson[3] | open_sev else .apply or .person end)] | length > 0 and all(.[]; .settled);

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
# The addresses a changes report adds and removes, per directory. A block that moves to another file of its
# directory is neither. moved, import, removed and provider blocks share an address, so they are counted.
def net:
  [.files[] | (.path | dir_of | in_dir) as $d | .blocks[]
   | select(.kind | IN("resource", "data", "ephemeral", "action", "variable", "output", "module", "moved", "import", "removed", "check", "provider"))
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
# The names the fix gives a reason to look at, as {re, dir, scope}: a pattern, the directory of the declaration, and
# the files it counts in. "any": the declaration was dropped or changed. "callers": it only gained a validation,
# which can break a file of another directory and none of its own. "docs": only its description or a comment
# changed, which can make a file other than .tf wrong. A new declaration gives none; what cannot be named is in every file.
def changed_names($b):
  net as $n | . as $c
  | def pat: if test("\\A[A-Za-z0-9_.-]+\\z") | not then "" elif test("^(var|output)\\.") then "(?<![A-Za-z0-9_-])" + (sub("^[a-z]+\\."; "") | gsub("\\."; "\\.")) + "(?![A-Za-z0-9_-])"
      elif test("\\.") then "(?<![A-Za-z0-9_-])" + gsub("\\."; "\\.") + "(?![A-Za-z0-9_-])" else empty end;
  def validation: .category == "type-validation-change" and .attribute == "validation" and .change_kind == "added" and ((.also_categories // []) | length) == 0;
  [ (if $b.capped > 0 or any($c.files[]; .parsed | not) then {re: "", dir: null, scope: "any"} else empty end),
    ($n.removed[] | capture("\\A(?:(?<d>[^:]*):)?(?<a>[\\s\\S]*)\\z") | {re: (.a | pat), dir: (.d // ""), scope: "any"}),
    ($c.files[] | (.path | dir_of) as $d | .blocks[] | select((.kind | IN("variable", "output")) and .status == "edited") | {re: (.address | pat), dir: $d, scope: "docs"}),
    ($b.triggers[] | select(.file | test("\\.tf\\z")) | (.file | dir_of) as $d
     | select(.address == null or ((($d | in_dir) + .address) | IN($n.added[]) | not))
     | {re: (if .address == null then "" else .address | pat end), dir: $d, scope: (if validation then "callers" else "any" end)}) ] | unique;
# Whether the text $t of the file $path names one of them.
def names_in($path; $t): ($path | dir_of) as $d
  | any(.[]; (.scope == "any" or (.scope == "callers" and .dir != $d) or (.scope == "docs" and ($path | endswith(".tf") | not))) and (.re as $re | $t | test($re)));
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
def drafts_ok: type == "array" and all(.[]; type == "object" and (.item | type == "string") and (.body | type == "string" and test("\\S"))) and (map(.item) | unique | length) == length;
# Input: the reply drafts, {item, body}, $want the ids to answer. Each with its endpoint; out says why one is not offered.
def reply_drafts($state; $want): [.[] | {item, body} | .endpoint = (.item as $i | $state | reply_endpoint($i))
  | .out = (if .item | IN($want[]) | not then "no comment to answer" elif .endpoint == null then "no thread to answer in" else null end)];

# --- What every caller feels ------------------------------------------------------------------

# Input: the behaviour report of the merge base against the tree to push; $pinned the same against the pinned head. A
# line for each provider or Terraform minimum and each default that differs, outside examples, tests and wrappers. Only a
# provider's constraint is read down to its version: a default with a version attribute is a value like any other.
def caller_lines($pinned):
  def ver($t): . as $e | (select($t.address == "terraform" and ($t.attribute // "" | startswith("required_providers."))) // "none" | capture("version\\s*=\\s*\"(?<v>[^\"]*)\"").v) // ($e // "none");
  def key: [.file, .address, .attribute, .head_expr];
  [$pinned.triggers[] | key] as $k
  | (.triggers[] | select([.category, .also_categories[]?] | any(IN("provider-version-floor-change", "default-change")))
    | select(.file | test("(^|/)(examples|tests|wrappers)/") | not) | . as $t | (.base_expr | ver($t)) as $b | (.head_expr | ver($t)) as $h | select(.base_expr != null and $b != $h)
    | ("every caller: \(.file | dir_of | in_dir)\(.address) \(.attribute // "")" | .[0:200]) + ": \($b[0:80]) -> \($h[0:80])" + (if key | IN($k[]) then "" else ", by the fix" end) | shown),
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
