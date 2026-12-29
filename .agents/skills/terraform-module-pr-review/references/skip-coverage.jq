# skip-coverage.jq: the decision of skip-coverage.sh check, as jq functions. Every rule here is
# stated in skip-coverage.md (Conditions, The allow-list, Output). The shell reads, runs the
# gates and the allow-list parser; these functions decide.
# Loaded with: jq -L <references dir> 'include "skip-coverage"; ...'

def sha: type == "string" and test("^[0-9a-f]{40}$");
def safe_path: type == "string" and test("^[A-Za-z0-9._/-]{1,300}$");
def safe_address: type == "string" and length <= 300
  and test("^(module\\.[A-Za-z0-9_-]+\\.)*(data\\.)?(?!data\\.|module\\.)[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\z");
def attr_name: type == "string" and test("^[a-z0-9_]{1,128}$");

# The lines after a block's plan line that a design skip reads (skip-coverage.md, Design skips):
# every denied, base and base-denied line, and the runner's refused, validate and base-refused
# lines, kept as lists, so a second one of a kind is seen.
def design_lines($x):
  if .b[-1].plan == null then .
  elif ($x | startswith("denied: ")) then .b[-1].denied += [$x[8:]]
  elif ($x | startswith("base-denied: ")) then .b[-1].base_denied += [$x[13:]]
  elif ($x | startswith("refused: ")) then .b[-1].refused += [$x[9:]]
  elif ($x | startswith("base-refused: ")) then .b[-1].base_refused += [$x[14:]]
  elif ($x | startswith("validate: ")) then .b[-1].validate += [$x[10:]]
  elif ($x | startswith("base: ")) then .b[-1].base += [$x[6:]]
  else . end;

# --- The plan record: a laptop record only, read by its "example:" lines in order, as
# verify-pass.sh coverage reads it. Blocks {n, dir, plan, hit, hits}: plan is the class with the
# kept line cut, hit the first recorded gate hit {gate, path, line} or null, and hits every
# "gate-hit" line of the block the same way, a line that does not parse as {gate: null}.
def record_blocks:
  split("\n") as $l
  | if any($l[]; . == "plan pass mode: laptop") and (any($l[]; startswith("host example ")) | not) then
      reduce $l[] as $x ({b: [], n: 0};
        if ($x | startswith("example: ")) then .n += 1 | .b += [{n: .n, dir: $x[9:], plan: null, hit: null, hits: [], denied: [], base: [], base_denied: [], refused: [], base_refused: [], validate: []}]
        elif (.b | length) == 0 then .
        elif ($x | startswith("gate-hit ")) and .b[-1].plan == null then
          .b[-1].hits += [$x[9:] | capture("^(?<gate>G[0-3]) (?<path>[^ :]+)(?<line>:[^ ]*)?$") // {gate: null}]
        elif ($x | startswith("plan: ")) and .b[-1].plan == null then
          ($x[6:] | split(" | ")[0]) as $p
          | .b[-1].plan = $p
          | .b[-1].hit = ($p | capture("^plan gate (?<gate>G[0-3]) (?<path>[^ :]+)(?<line>:[^ ]*)? \\([0-9]+ hits\\)$") // null)
        else . | design_lines($x) end)
      | .b
    else null end;

# --- A gate record of skip-coverage.sh gates: {dir: {lines, done}} for the SHA it names, or
# null when it names another SHA or has no end line. A directory without its done line is partial.
def gate_record_h($header):
  split("\n") | map(select(length > 0))
  | if length >= 2 and .[0] == $header and .[-1] == "end" then
      reduce .[1:-1][] as $x ({d: {}, cur: null};
        if ($x | startswith("dir ")) then .cur = $x[4:] | .d[.cur] = {lines: [], done: false}
        elif .cur == null then .
        elif $x == "done " + .cur then .d[.cur].done = true | .cur = null
        else .d[.cur].lines += [$x] end)
      | .d
    else null end;
def gate_record($sha): gate_record_h("skip-gates 1 " + $sha);
# A runner-mode record names its mode, so a laptop record never stands for it, nor it for one.
def gate_record_runner($sha): gate_record_h("skip-gates 1 " + $sha + " runner");

# A local module source resolved against the example directory, repository-relative, or null
# when it climbs out of the repository: the same resolution as verify-pass.sh coverage.
def resolve($d): ($d + "/" + .) | split("/")
  | reduce .[] as $p ([]; if . == null then null elif $p == "" or $p == "." then .
      elif $p == ".." then (if length == 0 then null else .[:-1] end) else . + [$p] end)
  | if . == null then null elif length == 0 then "." else join("/") end;

# --- Condition 2: the witnesses of one changed attribute {dir, address, attribute}, in example
# path order. Each candidate is {example, address, ok}: ok when the record is for $head and its
# sensitive bit is known and clear; a candidate for another head is no candidate at all.
def candidates($c; $blocks; $addr; $head):
  [$blocks | sort_by(.dir)[] | select(.plan == "planned" and (.dir | safe_path)) as $b
   # an added policy statement: the witness leaves every variable it reads at its default
   | select(($c.named // []) | index($b.dir) | not)
   | ($addr[$b.n | tostring] // null) as $r
   | select($r | type == "object" and .head_sha == $head and .example == $b.dir and (.addresses | type == "array"))
   | ($r.module_calls | if type == "object" then to_entries | sort_by(.key)[] else empty end)
   | select((.key | test("^[A-Za-z0-9_-]{1,64}$"))
            and (.value | type == "string" and test("^[.][.]?(/[A-Za-z0-9_.-]+)*/?$"))
            and (.value | resolve($b.dir)) == $c.dir)
   | ("module." + .key + "." + $c.address) as $full
   | select(($full | safe_address) and ($r.addresses | index($full)) != null
            and (($r.attributes[$full] // []) | type == "array" and index($c.attribute) != null))
   | ($r.sensitive | if type == "object" then .[$full] else null end) as $s
   | {example: $b.dir, address: $full,
      ok: ($s | type == "array" and length <= 500 and all(.[]; attr_name) and (index($c.attribute) == null))}];

# A gate hit the plan pass found in a downloaded registry module after init: G1 to G3, a path
# under downloaded/ that does not climb, and a line number (skip-coverage.md, Downloaded hits).
def downloaded_ok: .gate != null and .gate != "G0" and (.path | safe_path and startswith("downloaded/")
  and (test("(^|/)[.][.](/|$)") | not)) and ((.line // "") | test("^:[0-9]+$"));

# --- The decision. $cls: per changed file {file, dir, ok, attrs}; $addr: addresses-<n>.json by
# n; $rec: the plan record text; $hg, $bg: the head and base gate records; $headok: the clone is
# at $head; $nchanged: the pull request's changed file count.
# The part both modes share: whether the change is allowed, and the witnesses of its attributes,
# {allowed, nowit, wits}; nowit is null when every changed attribute has a witness.
def witness_part($cls; $blocks; $addr; $head):
  (($cls | length) > 0 and all($cls[]; .ok) and any($cls[]; .attrs | length > 0)) as $allowed
  | ([$cls[] | .dir as $d | .attrs[] | . + {dir: $d}] | unique) as $changed
  | (if $blocks == null then [] else [$changed[] | . as $c | {c: ., w: candidates($c; $blocks; $addr; $head)}] end) as $cand
  | {allowed: $allowed,
     nowit: (if all($cand[]; any(.w[]; .ok)) and all($changed[]; .attribute | attr_name) and ($cand | length) > 0 then null
       elif all($cand[]; any(.w[]; .ok) or (.w | length) > 0) and ($cand | length) > 0 then "witness-sensitive"
       else "no-witness" end),
     wits: [$cand[] | .c.attribute as $at | first(.w[] | select(.ok)) | {attribute: $at, example, address}]};

# Condition 5: a changed file, by its name or previous name, under the directory or its real one.
def dir_changed($paths; $d; $h; $b):
  any($paths[]; . as $p | any(([$d] + [($h.lines?, $b.lines?) | .[]? | select(startswith("real ")) | .[5:]])[]; . as $r | $p | startswith($r + "/")));

# An added policy statement reads a variable the skipped example's own scope names: another branch
# than the witness planned may run there (skip-coverage.md, An added policy statement).
def input_set($cls; $d): any($cls[].attrs[]; (.named // []) | index($d) != null);

# --- Design skips (skip-coverage.md, Design skips): an example that cannot plan by design, its
# plan class an environment reason of this closed list, a property of the example and the review
# role, never of the run. A transient reason (timeout, output-cap, network, throttling) is not here.
def design_kind: {"environment (access-denied)": "access-denied"}[.] // null;
# A host the plan proxy refuses by design: only the runner has a plan proxy, so runner mode alone.
def design_kind_runner: design_kind // ({"environment (refused-host)": "refused-host"}[.] // null);
# The closed list of hosts the plan proxy refuses by design, as run-pass.sh design_host_re, and
# per host the data source types whose read goes there (plan-runner/README.md, Refused hosts).
def design_host: test("^(sso|identitystore|api\\.ecr-public)\\.[a-z]{2,4}(-[a-z]+){1,2}-[0-9]{1,2}\\.(amazonaws\\.com|amazonaws\\.com\\.cn|c2s\\.ic\\.gov|sc2s\\.sgov\\.gov|cloud\\.adc-e\\.uk|csp\\.hci\\.ic\\.gov|amazonaws\\.eu):443\\z");
def host_reads($t): {"sso": "^aws_ssoadmin_instances$", "identitystore": "^aws_identitystore_[a-z0-9_]+$",
  "api": "^aws_ecrpublic_authorization_token$"}[split(".")[0]] as $re | $re != null and ($t | test($re));
# The hosts of one refused or base-refused line, or null for a line outside the grammar.
def refused_set: split(" ") | if length > 0 and length <= 20 and all(.[]; design_host) and . == (unique) then . else null end;
# The data addresses of one denied or base-denied line, or null for a line outside the grammar.
def denied_set: split(" ") | if length > 0 and length <= 50 and all(.[]; safe_address and test("(^|\\.)data\\."))
  and . == (unique) then . else null end;
# One design-skipped directory in either mode: {covered} or {uncovered}. $x holds the directory's
# reasons, record block and head gate record, what the whole change gave, and $x.refs, the
# "<address> <attribute>" pairs of changed attributes some .tf file of the clone reads.
def design_entry($x):
  ($x.rs[0] | design_kind_runner) as $k
  | (if ($x.rs | length) > 1 then "not-sole-reason"
     elif ($x.headok | not) then "head-mismatch"
     elif ($x.files | length) != $x.nchanged or ($x.cls | length) != ($x.files | length) then "files-incomplete"
     elif $x.blk == null or $x.blk.plan != $x.rs[0] or ($x.d | safe_path | not) then "plan-record-unusable"
     # every error of the head plan an access denial on a data source read, one line of them
     elif $k == "access-denied" and (($x.blk.denied | length) != 1 or ($x.blk.denied[0] | denied_set) == null) then "denial-unproven"
     # every refusal of the head plan a host refused by design, one line of them from the runner,
     # and each host read by a data source of a mapped type declared in the example directory
     elif $k == "refused-host" and (($x.blk.refused | length) != 1 or ($x.blk.refused[0] | refused_set) == null
       or any($x.blk.refused[0] | refused_set | .[]; . as $h | any($x.types[]; . as $t | $h | host_reads($t)) | not)) then "denial-unproven"
     # the head validates there, so the early end hides no type error
     elif $k == "refused-host" and $x.blk.validate != ["passed"] then "not-validated"
     # a changed data source can change what the plan reads, and so what the role is denied; an added
     # policy statement cannot, its document being local and used by managed resources alone
     elif ($x.wp.allowed | not) or any($x.cls[].attrs[]; (has("named") | not) and (.address | startswith("data."))) then "change-not-allowed"
     elif input_set($x.cls; $x.d) then "input-set"
     # a changed attribute some expression reads, into a local, a count, a for_each or a data source
     elif any($x.cls[].attrs[]; "\(.address) \(.attribute)" | IN($x.refs[])) then "attribute-referenced"
     elif dir_changed($x.paths; $x.d; $x.h; null) then "dir-changed"
     elif ($x.base | sha | not) then "merge-base-unresolved"
     # the merge base, planned the same way, denied on the same data sources
     elif $k == "access-denied" and ($x.blk.base != ["environment (access-denied)"] or $x.blk.base_denied != $x.blk.denied) then "base-not-denied"
     # the merge base, planned the same way, refused the same hosts
     elif $k == "refused-host" and ($x.blk.base != ["environment (refused-host)"] or $x.blk.base_refused != $x.blk.refused) then "base-not-denied"
     # the head gate record gives the real directory; a gate hit there means the record does not match the clone
     elif $x.h == null or $x.h.done != true or any($x.h.lines[]; startswith("hit ")) then "hit-set-differs"
     elif $x.wp.nowit != null then $x.wp.nowit
     else null end) as $why
  | if $why == null then {covered: {dir: $x.d, gate: "design", reason: $k, witnesses: $x.wp.wits}}
    else {uncovered: {dir: $x.d, why: $why}} end;

def skip_coverage($cov; $files; $cls; $addr; $rec; $hg; $bg; $head; $base; $headok; $nchanged; $refs):
  ($rec | record_blocks) as $blocks
  | witness_part($cls; $blocks; $addr; $head) as $wp
  | $wp.allowed as $allowed | $wp.nowit as $nowit | $wp.wits as $wits
  | ($hg | gate_record($head)) as $H
  | (if $base | sha then $bg | gate_record($base) else null end) as $B
  | [$files[] | .filename, (.previous_filename // empty)] as $paths
  | reduce ($cov.unplanned[] | .dir) as $d ([]; if index($d) == null then . + [$d] else . end)
  | map(. as $d
      | [$cov.unplanned[] | select(.dir == $d) | .reason] as $rs
      | ($rs[0] | if type == "string" then (capture("^plan gate (?<g>G[1-3])$") // null) else null end) as $g
      | (if $blocks == null then null else first($blocks[] | select(.dir == $d)) // null end) as $blk
      | ($blk.hit.path? // "" | startswith("downloaded/")) as $dl
      | (if $blk == null then [] elif ($blk.hits | length) == 0 then [$blk.hit] else $blk.hits end) as $hits
      | ($H[$d]? // null) as $h
      | ($B[$d]? // null) as $b
      | if ($rs[0] | type == "string" and design_kind != null) then
          design_entry({rs: $rs, d: $d, blk: $blk, h: $h, wp: $wp, cls: $cls, files: $files, paths: $paths,
                        headok: $headok, nchanged: $nchanged, base: $base, refs: $refs})
        else
        (if ($rs | length) > 1 then "not-sole-reason"
         elif $g == null then "wrong-gate-class"
         elif ($headok | not) then "head-mismatch"
         elif ($files | length) != $nchanged or ($cls | length) != ($files | length) then "files-incomplete"
         elif $blk == null or $blk.hit == null or $blk.hit.gate != $g.g or ($d | safe_path | not)
           then "plan-record-unusable"
         elif ($allowed | not) then "change-not-allowed"
         elif input_set($cls; $d) then "input-set"
         elif dir_changed($paths; $d; $h; $b) then "dir-changed"
         elif ($base | sha | not) then "merge-base-unresolved"
         elif $b == null or $b.done != true then "base-record-missing"
         elif $h == null or $h.done != true or ($h.lines | sort) != ($b.lines | sort) then "hit-set-differs"
         elif $dl and any($hits[]; .gate == "G0") then "wrong-gate-class"
         elif $dl and (all($hits[]; downloaded_ok) and ($blk.hit | downloaded_ok) and (any($h.lines[]; startswith("hit ")) | not) | not)
           then "hit-set-differs"
         elif ($dl | not) and (($blk.hit.path | safe_path | not)
           or ($h.lines | index("hit " + $blk.hit.gate + " " + $blk.hit.path)) == null) then "hit-set-differs"
         elif any($h.lines[]; startswith("hit G0 ")) then "wrong-gate-class"
         elif $nowit != null then $nowit
         else null end) as $why
      | if $why == null then {covered: ({dir: $d, gate: $g.g, path: $blk.hit.path} + (if $dl then {downloaded: true} else {} end) + {witnesses: $wits})}
        else {uncovered: {dir: $d, why: $why}} end end)
  | {format: 1, head_sha: $head, base_sha: (if $base | sha then $base else null end),
     covered: [.[] | .covered // empty], uncovered: [.[] | .uncovered // empty]};

# --- Recorded exceptions (skip-coverage.md, Recorded exceptions): a runner-mode pass records an
# exception, not a gate hit, for an example that assumes a role in another account or needs a
# Docker daemon. The runner record carries only the class, under the host's own "host example
# <n>:" line; the hits come from the gate records, the head's computed here in runner mode.
def exception_kind: {"exception: example assumes a role in another account": "role",
  "exception: needs a Docker daemon": "docker"}[.] // null;
def runner_blocks:
  split("\n") as $l
  | if any($l[]; . == "plan pass mode: runner") and any($l[]; startswith("host example ")) then
      reduce $l[] as $x ({b: []};
        if ($x | startswith("host example ")) then
          (($x | capture("^host example (?<n>[1-9][0-9]{0,5}): (?<p>.*)$")) // null) as $h
          | if $h == null then . else .b += [{n: ($h.n | tonumber), dir: $h.p, plan: null, denied: [], base: [], base_denied: [], refused: [], base_refused: [], validate: []}] end
        elif (.b | length) == 0 then .
        elif ($x | startswith("plan: ")) and .b[-1].plan == null then .b[-1].plan = ($x[6:] | split(" | ")[0])
        else . | design_lines($x) end)
      | .b
    else null end;

def skip_coverage_runner($cov; $files; $cls; $addr; $rec; $hg; $bg; $head; $base; $headok; $nchanged; $refs; $types):
  ($rec | runner_blocks) as $blocks
  | witness_part($cls; $blocks; $addr; $head) as $wp
  | ($hg | gate_record_runner($head)) as $H
  | (if $base | sha then $bg | gate_record_runner($base) else null end) as $B
  | [$files[] | .filename, (.previous_filename // empty)] as $paths
  | reduce ($cov.unplanned[] | .dir) as $d ([]; if index($d) == null then . + [$d] else . end)
  | map(. as $d
      | [$cov.unplanned[] | select(.dir == $d) | .reason] as $rs
      | ($rs[0] | if type == "string" then exception_kind else null end) as $k
      | (if $blocks == null then null else first($blocks[] | select(.dir == $d)) // null end) as $blk
      | ($H[$d]? // null) as $h
      | ($B[$d]? // null) as $b
      | [($h.lines? // [])[] | select(startswith("hit X"))] as $xh
      | ($xh | sort | .[0] // "" | sub("^hit X[a-z]+ "; "")) as $path
      | if ($rs[0] | type == "string" and design_kind_runner != null) then
          design_entry({rs: $rs, d: $d, blk: $blk, h: $h, wp: $wp, cls: $cls, files: $files, paths: $paths,
                        headok: $headok, nchanged: $nchanged, base: $base, refs: $refs, types: ($types[$d] // [])})
        else
        (if ($rs | length) > 1 then "not-sole-reason"
         elif $k == null then "wrong-gate-class"
         elif ($headok | not) then "head-mismatch"
         elif ($files | length) != $nchanged or ($cls | length) != ($files | length) then "files-incomplete"
         elif $blk == null or $blk.plan != $rs[0] or ($d | safe_path | not) then "plan-record-unusable"
         elif ($wp.allowed | not) then "change-not-allowed"
         elif input_set($cls; $d) then "input-set"
         elif dir_changed($paths; $d; $h; $b) then "dir-changed"
         elif ($base | sha | not) then "merge-base-unresolved"
         elif $b == null or $b.done != true then "base-record-missing"
         elif $h == null or $h.done != true or ($h.lines | sort) != ($b.lines | sort) then "hit-set-differs"
         # any gate hit at head would have made the example a gate skip, never an exception
         elif any($h.lines[]; startswith("hit G")) then "wrong-gate-class"
         # every exception hit in the clone scope, of the recorded kind; none is a lock file or downloaded
         elif $xh == [] or any($xh[]; startswith("hit X" + $k + " ") | not) or ($path | safe_path | not) then "hit-set-differs"
         elif $wp.nowit != null then $wp.nowit
         else null end) as $why
      | if $why == null then {covered: {dir: $d, gate: $k, path: $path, witnesses: $wp.wits}}
        else {uncovered: {dir: $d, why: $why}} end end)
  | {format: 1, head_sha: $head, base_sha: (if $base | sha then $base else null end),
     covered: [.[] | .covered // empty], uncovered: [.[] | .uncovered // empty]};
