# incremental.jq: the pure parts of host-pass.sh prior, record and accept, as jq functions.
# The rules are stated in host-pass.md, Incremental Review. The shell reads; these functions
# decide. Loaded with: jq -L <references dir> 'include "incremental"; ...'
import "render-comment" as render;

def sha40: type == "string" and test("^[0-9a-f]{40}$");
def sha64: type == "string" and test("^[0-9a-f]{64}$");

# A repository-relative path: valid text, no control character, not absolute, no empty,
# "." or ".." component, no backslash. The module root itself is ".".
def safe_path:
  type == "string" and length > 0 and length <= 1024
  and (test("[\\x00-\\x1f\\x7f\\\\]") | not)
  and (. == "." or (startswith("/") | not) and (split("/") | all(.[]; . != "" and . != "." and . != "..")));

# A path the host may name outside the untrusted block: a safe path of plain characters
# only, so no file name can read as words of a sentence.
def plain_path: safe_path and test("^[A-Za-z0-9._/-]+$");

# A rule name as the render takes it, so no finding it renders is refused here.
def rule_re: "^" + render::rule_pat + "$";

# One finding as the render contract writes it: exactly seven keys, or six with no id for
# a carried finding.
def finding($with_id):
  type == "object"
  and (keys == (if $with_id then ["file", "id", "line", "rule_id", "severity", "suggested_fix", "summary"]
                else ["file", "line", "rule_id", "severity", "suggested_fix", "summary"] end))
  and (if $with_id then (.id | type == "string" and test("^F-[0-9]{3,4}$")) else true end)
  and (.rule_id | type == "string" and test(rule_re))
  and (.severity | IN("CRITICAL", "HIGH", "MEDIUM", "LOW"))
  and (.file | safe_path)
  and (.line == null or (.line | type == "number" and . >= 1 and . == floor and . < 1000000))
  and (.summary | type == "string" and length > 0 and length <= 2000)
  and (.suggested_fix | type == "string" and length > 0 and length <= 4000);

def findings_list($with_id):
  type == "array" and length <= 500 and all(.[]; finding($with_id))
  and (if $with_id then ([.[].id] | length == (unique | length)) else true end);

# A finding with no id, its keys sorted, so two findings compare equal exactly when every
# other field does.
def canon: del(.id) | to_entries | sort_by(.key) | from_entries;

# The header line of a record, field by field in a fixed order, each with its own pattern.
def header_re:
  "^modulestf-record v=1 repo=(?<repo>[A-Za-z0-9._-]+/[A-Za-z0-9._-]+) pr=(?<pr>[1-9][0-9]{0,9})"
  + " head=(?<head>[0-9a-f]{40}) base_ref=(?<base_ref>[A-Za-z0-9._/-]{1,255})"
  + " merge_base=(?<merge_base>[0-9a-f]{40}) skills=(?<skills>[0-9a-f]{40})"
  + " facts=(?<facts>[0-9a-f]{64}|none) verify=(?<verify>[A-Za-z0-9._-]{1,64})"
  + " mode=(?<mode>full|incremental) depth=(?<depth>[0-9]) last_full=(?<last_full>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)"
  + " complete=(?<complete>true) sha256=(?<sha256>[0-9a-f]{64})$";

def header: capture(header_re);

# Paths relative to the module root, for the reviewer; null for a path outside it.
def rel($prefix):
  if $prefix == "" then . elif . == $prefix then "." elif startswith($prefix + "/") then .[($prefix | length) + 1:] else null end;

def dirname: if test("/") then sub("/[^/]*$"; "") else "" end;

# The Carry column (host-pass.md, Incremental Review): $carry maps a rule_id to "file" or "never",
# and a rule the table does not name is never. prior carries a file rule's finding on a file
# outside the scope; accept adds a carried set only when every finding in it is a file rule.
def carry_kind($carry): $carry[.rule_id] // "never";
def carry_select($carry; $scope): [.[] | select(carry_kind($carry) == "file") | select(.file | IN($scope[]) | not)];
def carried_ok($carry): all(.[]; carry_kind($carry) == "file");

# accept after an incremental prior: the merged findings, module-relative, with $carried added. An exact
# copy of a carried finding the reviewer returned is dropped, whatever else it holds, so each is there
# once. {outside, findings}: outside is true when one that is left is of a file rule on a file outside
# $scope, a changed copy among them; ids go on after the highest one.
def with_carried($carried; $carry; $scope):
  def six: {file, line, rule_id, severity, suggested_fix, summary};
  [.[] | select(six | IN($carried[]) | not)] as $new
  | ([$new[].id | ltrimstr("F-") | tonumber] | max // 0) as $n
  | {outside: any($new[]; carry_kind($carry) == "file" and (.file | IN($scope[]) | not)),
     findings: ($new + [$carried | to_entries[] | .value + {source: "llm", id: "F-\($n + .key + 1 | tostring | if length < 3 then "00"[length - 1:] + . else . end)"}])};
