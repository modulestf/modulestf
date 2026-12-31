# render-comment.jq: the pure parts of render-comment.sh, as jq functions. Every rule here is
# stated in verdict.md (The Ladder, Clamps), comment-format.md (Section Order, What to Do,
# Grouping Findings, Collapsing Findings, Leak Scan, At-mentions), render-output.md and host-pass.md
# (Host Facts). The shell reads and writes; these functions decide.
# Loaded with: jq -L <references dir> 'include "render-comment"; ...'

def sev_order: ["CRITICAL", "HIGH", "MEDIUM", "LOW"];
def rule_pat: "(compat|coverage|structure|examples|profile|scope|review|claim)\\.[a-z0-9]+(-[a-z0-9]+)*";
def nat: type == "number" and . >= 0 and . == floor;
def clean_text: type == "string" and length > 0 and (test("[\\x00-\\x1f\\x7f]") | not);
def plain_path: type == "string" and length > 0 and length <= 1024
  and test("^(\\.|(?!/)(?!.*\\\\)(?!(.*/)?\\.\\.(/|$)).+)$")
  and (test("[\\x00-\\x1f\\x7f`]") | not);
def pos(f): [to_entries[] | select(.value | f) | .key][0];

# --- Input grammar: modulestf/facts schema/merged-findings.schema.json, plus what a render needs
# on top: unique ids, no control character in a rendered field, no backtick in a path, and a
# review.tool-disputed note at LOW, as the spec gives it.

# The rule registry (verdict.md): the rule_id of each row of the reviewer's rule-facts.md, read
# from its raw text. Only the table under the header `| \`rule_id\` | Provider facts` counts, up to
# its first line that is not a table row; no header, no rule. A finding whose rule is no row is
# kept and listed: at LOW it counts as any LOW finding, above LOW it is an unknown at rule 4.
def registry_ids:
  [splits("\n")] as $l
  | (first(range($l | length) | select($l[.] | startswith("| `rule_id` | Provider facts |"))) // null) as $h
  | if $h == null then [] else
      [ $l[$h + 2:] | label $out | .[] | if startswith("|") then . else break $out end
        | capture("^\\| `(?<id>" + rule_pat + ")` \\|") | .id ] | unique end;
def registered($reg): .rule_id | IN($reg[]);
# A finding the ladder reads at its severity: a registry rule, or any rule at LOW (verdict.md).
def ladder_read($reg): registered($reg) or .severity == "LOW";

def plain_subject: type == "string" and length > 0 and (test("^" + rule_pat + "@") | not);

# A difference id of claims-eval, "<trigger id>|<level>|<case id>|<attribute>", and its digest.
def diff_id: type == "string" and test("^T-[0-9]{3}\\|L[1-4]\\|[A-Za-z0-9_.:-]{1,64}\\|[a-z_]{1,32}$");
def digest: type == "string" and test("^[0-9a-f]{64}$");
def explaining_rule: . == "compat.expression-behaviour-changed" or startswith("claim.");

# A finding that explains differences and is rated below LOW is refused: the flat floor of a
# reported trigger. The schema has no lower severity, so this names the refusal before it does.
def below_floor: type == "array" and any(.[]; type == "object" and has("explains") and ((.severity | IN(sev_order[])) | not));

def valid_finding:
  type == "object"
  and (keys - ["candidate_id", "confirmed_by", "evidence_digest", "explains", "file", "id", "line",
               "predates_change", "rule_id", "severity", "source", "subject", "suggested_fix", "summary"]) == []
  and (((has("explains") or has("evidence_digest")) | not) or (.rule_id | explaining_rule))
  and ((has("explains") | not) or (.explains | type == "array" and length > 0 and length <= 256 and all(.[]; diff_id)))
  and (has("explains") == has("evidence_digest"))
  and ((has("evidence_digest") | not) or (.evidence_digest | digest))
  and ((has("predates_change") | not) or (.predates_change == true and .source == "tool"))
  and (["file", "id", "line", "rule_id", "severity", "source", "suggested_fix", "summary"] - keys) == []
  and (.id | type == "string" and test("^F-[0-9]{3,}$"))
  and (.rule_id | type == "string" and test("^" + rule_pat + "$"))
  and (.severity | IN(sev_order[]))
  and ((.rule_id | startswith("review.")) as $r | ($r and .severity == "CRITICAL") | not)
  and (.rule_id != "review.tool-disputed" or .severity == "LOW")
  and (.file | plain_path)
  and (.line == null or (.line | nat and . > 0))
  and (.summary | clean_text and length <= 500) and (.suggested_fix | clean_text and length <= 600)
  and (.source | IN("tool", "llm", "host"))
  and (has("candidate_id") == has("confirmed_by"))
  and ((has("candidate_id") | not) or (.candidate_id | type == "string" and test("^C-[0-9]{3,}$")))
  and ((has("subject") | not) or (.subject | type == "string" and length > 0))
  and (if .source == "tool" then
         has("subject") and (.subject | plain_subject) and (.rule_id | startswith("review.") | not)
         and ((has("confirmed_by") | not) or (.confirmed_by | IN("small", "mid")))
       elif .source == "llm" then
         ((has("subject") | not) or (.subject | plain_subject))
         and ((has("confirmed_by") | not) or .confirmed_by == "lead")
         and ((has("candidate_id") | not) or has("subject"))
       elif .rule_id == "review.check-not-run" then
         has("subject") and (.subject | test("^" + rule_pat + "@.")) and (has("candidate_id") | not)
       else
         has("subject") and (.subject | plain_subject) and has("candidate_id")
         and (.confirmed_by | IN("small", "mid"))
       end);

def valid_findings: type == "array" and length <= 1000 and all(.[]; valid_finding)
  and (map(.id) | length == (unique | length));

def gap_reasons: ["terraform was not installed", "init failed", "not run: environment",
  "not run: symbolic link", "verification input refused", "host results rejected: not JSON",
  "host results rejected: shape", "host results rejected: head_sha", "host results rejected: base_sha",
  "host results rejected: example directories", "host verification did not run",
  "merge base not available", "merge base not run: environment", "not run: command limit", "not run: budget",
  "merge base not run: command limit", "merge base not run: budget"];

# plan-pass.sh ENV_REASONS, each as its class, and refused-host, which only the runner writes
def env_classes: ["credentials", "access-denied", "throttling", "registry", "plugin", "sandbox", "network",
  "timeout", "output-cap", "refused-host"] | map("environment (\(.))");

# The tokens of review-run.sh plan --not-run and ladder --not-run: the environment reason a step
# could not run for (review-run-details.md, Steps Not Run).
def not_run_tokens: ["disk", "memory", "network", "sandbox", "terraform", "time"];
def plan_not_run_reasons: not_run_tokens | map("plan pass not run: " + .);

# The fixed reasons verify-pass.sh coverage gives an example that was not planned.
# "plan pass did not run: refused" and "...: failed" are the host's, for a profile named and a plan
# pass that gave no record (it refused its input, or failed); "no AWS profile named" means none was.
def unplanned_reasons: ["no example directory", "no AWS profile named", "plan pass did not run: refused",
  "plan pass did not run: failed"] + plan_not_run_reasons + ["plan pass skipped at light depth", "not reached by the plan pass",
  "code-error, merge base not planned"] + env_classes + ["needs input", "output unrecognised", "budget",
  "plan pass ended: credentials", "plan gate G0", "plan gate G1", "plan gate G2", "plan gate G3",
  "exception: example assumes a role in another account", "exception: needs a Docker daemon"];

# The behaviour object behaviour-pass.sh eval writes (behaviour-pass.md, The run object).
def behaviour_reasons: ["mtf-facts not installed", "mtf-facts failed", "mtf-facts timed out", "output refused",
  "claims refused", "ladder refused"] + (not_run_tokens | map("ladder not run: " + .));
def behaviour_categories: ["wrapper-change", "default-change", "count-for_each-conditional-change",
  "type-validation-change", "dynamic-block-change", "locals-outputs-change", "moved-or-renamed-address",
  "provider-version-floor-change", "unknown-propagation-candidate", "literal-argument-change",
  "resource-added-or-removed", "lifecycle-change", "unclassified-change", "non-hcl-dependency"];
def behaviour_limits: ["file-size", "parser-limit", "no-input-states", "module-call-argument"];
def valid_behaviour:
  type == "object" and keys == ["capped", "claims", "reason", "status", "triggers"]
  and (.capped | nat)
  # The classifier's caps: at most 40 triggers that may need evidence and, apart from them, 40 that no
  # ladder level can verify. behaviour-pass.sh checks the split by levels and follows; this object has
  # neither, so a version floor or moved address not merged with another category is read as off-ladder.
  and (.triggers | type == "array" and length <= 80
        and ([.[] | select(type == "object" and (((.category | IN("provider-version-floor-change", "moved-or-renamed-address"))
               and (has("also_categories") | not)) | not))] | length) <= 40
        and all(.[]; type == "object"
        and (keys - ["also_categories", "complete", "constraint", "evidence_digest", "example_floor", "floor_move", "identical", "limit", "outstanding", "unexercised"]) == ["category", "file", "id", "line", "state"]
        # Contract 8: the review tool limit that alone keeps an unverifiable trigger unverified.
        and ((has("limit") | not) or ((.limit | IN(behaviour_limits[])) and .state == "unverifiable"))
        and (.id | type == "string" and test("^T-[0-9]{3}$"))
        and (.file | plain_path) and (.line == null or (.line | nat and . > 0))
        and (.category | IN(behaviour_categories[]))
        # The categories of triggers merged into this one (contract 2), each a category once.
        and ((has("also_categories") | not) or (.also_categories | type == "array" and length > 0
              and all(.[]; IN(behaviour_categories[])) and length == (unique | length)))
        # What a version floor trigger constrains: Terraform, one provider, or a provider not named.
        and ((has("constraint") | not) or (.category == "provider-version-floor-change" and (.constraint | type == "string"
              and (IN("terraform", "provider") or test("^[a-z0-9][a-z0-9-]{0,63}/[a-z0-9][a-z0-9-]{0,63}\\z")))))
        # How that provider's floor moves: raised inside its major version and nothing else, or other.
        and ((has("floor_move") | not) or ((.floor_move | IN("raised", "other")) and has("constraint") and .constraint != "terraform"))
        # Outstanding differences and a digest belong to an unverifiable trigger only.
        and ((.state | IN("verified", "covered", "inert")) as $pass | ($pass and ((.outstanding // []) != [] or has("evidence_digest"))) | not)
        and (.state | IN("inert", "verified", "covered", "refuted", "unverifiable"))
        # Contract 5: claims-eval's complete flag, the sorted unexplained difference ids of this
        # trigger, and their digest, present only with a difference.
        and ((has("complete") | not) or (.complete | type == "boolean"))
        and (.id as $id | (has("outstanding") | not) or (.outstanding | type == "array" and length <= 256
              and all(.[]; diff_id and startswith($id + "|")) and . == unique))
        and ((has("evidence_digest") | not) or ((.evidence_digest | digest) and (.outstanding // []) != []))
        # Contract 6: behaviour-pass.sh's mark of a trigger no plan of a whole selection reaches.
        and ((has("unexercised") | not) or (.unexercised == true and .state == "unverifiable"
              and (has("complete") or has("outstanding") or has("evidence_digest") | not)))
        # Contract 7: the examples a plan diff found the same in, never beside unexercised.
        and ((has("identical") | not) or ((.identical | type == "array" and length > 0 and length <= 20
              and all(.[]; plain_path) and . == unique) and .state == "unverifiable"
              and (has("complete") or has("outstanding") or has("evidence_digest") or has("unexercised") | not)))
        # Contract 10: a Terraform floor in an example, with the example that planned under it, which is
        # the trigger's own directory. Its constraint says the category too.
        and ((has("example_floor") | not) or (.example_floor == (.file | split("/") | .[:-1] | join("/")) and .state == "unverifiable"
              and .constraint == "terraform" and (.file | test("^examples/[A-Za-z0-9._-]+/[^/]+\\.tf$"))
              and (has("also_categories") or has("complete") or has("outstanding") or has("evidence_digest")
                   or has("limit") or has("unexercised") or has("identical") | not))))
        and (map(.id) | length == (unique | length)))
  and (.claims | type == "array" and length <= 48 and all(.[]; type == "object"
        and keys == ["claim_id", "state"] and (.claim_id | type == "string" and test("^C-[0-9]+$"))
        and (.state | IN("verified", "refuted", "unverifiable")))
        and (map(.claim_id) | length == (unique | length)))
  and (if .status == "ran" then .reason == null
       else .status == "not-run" and (.reason | IN(behaviour_reasons[])) and .triggers == [] and .claims == [] and .capped == 0 end);

# The behaviour object the render reads: the run file's, or, outside a triage run, a step the
# host did not run, so a host that leaves the key out never approves on reading alone.
def behaviour_of($run):
  if $run | has("behaviour") then $run.behaviour
  elif $run.triage then null
  else {status: "not-run", reason: "not run by the host", triggers: [], claims: [], capped: 0} end;

# The behaviour gaps: each unverified trigger and claim, each trigger over the cap, and a
# behaviour step that did not run. A refuted state is no gap: it blocks at rule 2.
# A file outside HCL that HCL reads, such as a Lambda's source, has no level that can verify it;
# the repository's own tests are its evidence, read through the Checks signal, so it is no gap.
# Only when the head has a check run or a commit status: no checks at all is no evidence.
def ci_gated: .ci == true;
def example_floor_ok: .example_floor_judged == true;
# A provider floor trigger Check A judged (mark_floors), or a Terraform floor in an example that the
# example's own plan judged (mark_example_floors): no gap, as a ci_gated trigger.
def floor_ok: .floor == true or example_floor_ok;
# A trigger the host reads as undemonstrated (mark_undemonstrated): no gap either.
def demo_ok: .demo == true;
# A trigger the host reads as identical (mark_undemonstrated): no gap either.
def same_ok: .same == true;
# A trigger of a change outside Terraform and of nothing else. One merged with a Terraform category,
# or with differences of its own, says more than a test run of that file can judge.
def nonhcl_only: .category == "non-hcl-dependency" and (((.also_categories // []) - ["non-hcl-dependency"]) == []);
def nonhcl_alone: nonhcl_only and (has("complete") or has("outstanding") or has("evidence_digest") | not);
# A workflow that never started a job ran no test, so with one the trigger stays a gap.
def mark_ci($checks): if . == null or .status != "ran" or (($checks.runs // 0) == 0) or (($checks.jobless // []) != []) then .
  else .triggers |= map(if nonhcl_alone and .state == "unverifiable" then . + {ci: true} else . end) end;
def behaviour_gaps: if . == null then 0 elif .status == "not-run" then 1
  # The changes over the classifier cap are one cause, so one gap however many they are.
  else ([(.triggers[] | select((ci_gated or floor_ok or demo_ok or same_ok) | not)), .claims[] | select(.state == "unverifiable")] | length)
    + (if .capped > 0 then 1 else 0 end) end;
def behaviour_refuted: if . == null then 0 else [.triggers[], .claims[] | select(.state == "refuted")] | length end;

# A change whose behaviour triggers all ended inert is an inert change for plan coverage (verdict.md,
# rule 4), whatever the classifier's own call. The caller also skips it beside any other rule 4
# unknown (has_unknown), which already covers a cap and an unverified claim; the clauses here stay
# as a second lock, held by their own mutations. Fail closed: the step ran, no trigger is over the cap,
# there is at least one trigger, every trigger is inert and every claim is verified.
def triggers_inert: . != null and .status == "ran" and .capped == 0 and (.triggers | length) > 0
  and all(.triggers[]; .state == "inert") and all(.claims[]; .state == "verified");

# A claim.* finding words a refuted state; one with no refuted state in the behaviour object is
# refused.
def claims_consistent($findings; $run):
  (any($findings[]; .rule_id | startswith("claim.")) | not) or (behaviour_of($run) | behaviour_refuted > 0);

# The test pass (test-pass.md): a second source of evidence for the non-hcl-dependency triggers,
# beside the Checks signal of mark_ci. A Python trigger in the tested directory, not verified, becomes
# tested on "passed <n>", no gap, when it is of that file and nothing else (nonhcl_alone), and
# refuted on "failed <n>", a block at rule 2; error and not run leave it as it was.
def tests_result_re: "^((passed|failed) [0-9]{1,6}|error [a-z-]{1,32}|not run: [a-z ]{1,32})$";
def valid_tests: type == "object" and keys == ["dir", "result"]
  and (.dir == null or (.dir | plain_path)) and (.result | type == "string" and test(tests_result_re));
def in_tested_dir($t): .category == "non-hcl-dependency" and (.file | endswith(".py"))
  and (.file | split("/") | .[:-1] | join("/") | if . == "" then "." else . end) == $t.dir;
def tested_by($t): .state == "unverifiable" and in_tested_dir($t);
def mark_tests($t):
  if . == null or .status != "ran" or $t == null or ($t.result | test("^(passed|failed) [1-9]") | not) then .
  else ($t.result | startswith("passed ")) as $ok
    | .triggers |= map(if tested_by($t) and (($ok | not) or nonhcl_alone) then .state = (if $ok then "tested" else "refuted" end) else . end) end;

# --- Provider floor changes (verdict.md, Behaviour evidence). No level verifies a
# provider-version-floor-change trigger; Check A judges it. The trigger leaves the gaps when a
# compat.provider-floor-raised finding names its file, at any severity, and it is the one provider
# trigger of that file, or when Check A ran and the run file's floors, bound to the head and
# host.json's merge base, say the schema pass read both floors of every provider whose floor moved in
# the trigger's directory, the trigger's own provider among them. Both speak of a provider, so neither
# clears a trigger on required_version or one that does not say what it constrains. And both speak of a
# floor raised inside its major version: an entry that changes in any other way stays a gap, and so does
# one whose published versions, in the floors, do not go up inside one major version. A trigger that also
# carries another category stays a gap.
def floor_ver: type == "string" and test("^[0-9]{1,5}\\.[0-9]{1,5}\\.[0-9]{1,5}$");
def valid_floors: type == "object" and keys == ["base_sha", "dirs", "head_sha"]
  and (.head_sha | type == "string" and test("^[0-9a-f]{40}$")) and (.base_sha | type == "string" and test("^[0-9a-f]{40}$"))
  and (.dirs | type == "array" and length <= 256 and all(.[]; type == "object"
        and ((keys - ["old_floor_none"]) == ["dir", "floor", "old_floor", "provider", "read"])
        # the base had no floor for a minimum the head sets: no entry, or no lower bound
        and ((has("old_floor_none") | not) or ((.old_floor_none | IN("no_entry", "no_lower_bound")) and .old_floor == null))
        and (.dir == "." or (.dir | type == "string" and length <= 1024 and test("^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$")
             and all(split("/")[]; . != "." and . != "..")))
        and (.provider == null or (.provider | type == "string" and test("^[a-z0-9][a-z0-9-]{0,63}/[a-z0-9][a-z0-9-]{0,63}$")))
        and (.floor == null or (.floor | floor_ver)) and (.old_floor == null or (.old_floor | floor_ver))
        and (.read | type == "boolean")
        # a provider or a floor not resolved is never read
        and ((.read | not) or (.provider != null and .floor != null and (.old_floor != null or has("old_floor_none")))))
        and (map([.dir, .provider]) | length == (unique | length)));
# compat.claim-contradicts-analysis sits one band below the highest compat.* code finding that
# refutes its claim, compat.break-unexplained aside, and never fires without one (quoted-claims.md).
def sev_rank: {"CRITICAL": 3, "HIGH": 2, "MEDIUM": 1, "LOW": 0}[.];
def band_ok:
  ([.[] | select((.rule_id | startswith("compat.")) and (.rule_id | IN("compat.claim-contradicts-analysis", "compat.break-unexplained") | not))
    | .severity | sev_rank] | max) as $c
  | all(.[] | select(.rule_id == "compat.claim-contradicts-analysis"); $c != null and (.severity | sev_rank) <= ([$c - 1, 0] | max));

# could_not_run entries counted as gaps: the prose-truncated entries, one per cut item class,
# count once together, as they render one line.
def cnr_count: ([.[] | select(.kind != "prose-truncated")] | length) + (if any(.[]; .kind == "prose-truncated") then 1 else 0 end);

# --- Reported (verdict.md, Behaviour evidence). A trigger claims-eval calls complete, whose only
# gap is its outstanding differences, is reported when findings explain every one of them. A
# finding is eligible when its rule may explain, it sits at the trigger's file and line, every id
# it explains is of this one trigger, and its digest is the trigger's. Out-of-set ids and
# ineligible findings are ignored; partial or stale coverage leaves the trigger unverifiable.
def eligible($t): (.rule_id | explaining_rule) and .file == $t.file and .line == $t.line
  and (.explains // []) != [] and ([.explains[] | split("|")[0]] | unique) == [$t.id]
  and .evidence_digest == $t.evidence_digest;

def with_reported($findings):
  if . == null or .status != "ran" then . else
    .triggers |= map(. as $t
      | if .state == "unverifiable" and .complete == true and (.outstanding // []) != [] and has("evidence_digest") then
          [$findings[] | select(eligible($t)) | select(any(.explains[]; IN($t.outstanding[])))] as $e
          | if ($t.outstanding - [$e[].explains[]]) == [] then . + {state: "reported", judged_by: [$e[].id]} else . end
        else . end)
  end;

# The covered skips of skip-coverage.sh (skip-coverage.md): per skipped example its gate hit and
# one witness per changed attribute. Names are checked as paths here and allowlisted when shown.
def sha40: type == "string" and test("^[0-9a-f]{40}$");
# One spelling per path, so a witness cannot pass for another directory: no leading or trailing
# slash, no empty or "." segment.
def canon_path: plain_path and (test("^/|/$|//") | not) and all(split("/")[]; . != ".");
# The skip a covered entry stands for: a laptop gate G1 to G3, or a runner-mode recorded
# exception, role or docker (skip-coverage.md, Recorded exceptions), each with its unplanned reason.
def skip_reason: {"G1": "plan gate G1", "G2": "plan gate G2", "G3": "plan gate G3",
  "role": "exception: example assumes a role in another account", "docker": "exception: needs a Docker daemon"}[.];
def skip_gates: ["G1", "G2", "G3", "role", "docker"];
def skip_mode: if IN("role", "docker") then "runner" else "laptop" end;
# A design skip (skip-coverage.md, Design skips): an example that cannot plan by design, gate
# "design" with the reason token of its environment class, in either mode; refused-host only
# after a runner pass, whose plan proxy refused the host. The closed list.
def design_reasons: ["access-denied", "refused-host"];
# The suffix of a covered entry's strings: a gate skip, a recorded exception or a design skip by reason.
def covered_kind: if .gate == "design" then (if .reason == "refused-host" then "-refused" else "-design" end)
  elif (.gate | skip_mode) == "runner" then "-exception" else "" end;
# The unplanned reason a covered entry stands for.
def entry_reason: if .gate == "design" then "environment (\(.reason))" else .gate | skip_reason end;
def valid_covered:
  type == "array" and (map(.dir?) | length == (unique | length))
  and all(.[]; type == "object"
    and (if .gate == "design" then keys == ["dir", "gate", "reason", "witnesses"] and (.reason | IN(design_reasons[]))
         else (keys - ["downloaded"]) == ["dir", "gate", "path", "witnesses"]
           and ((has("downloaded") | not) or .downloaded == true) and (.path | canon_path) and (.gate | IN(skip_gates[])) end)
    and (.dir | canon_path)
    and (.witnesses | type == "array" and length > 0 and all(.[]; type == "object"
          and keys == ["address", "attribute", "example"]
          and (.attribute | type == "string" and test("^[a-z0-9_]{1,128}$")) and (.example | canon_path)
          and (.address | type == "string" and length > 0 and length <= 300 and (test("[\\x00-\\x1f\\x7f`]") | not)))));

# --- Changes outside Terraform (verdict.md). The evidence review-run.sh writes as nonhcl
# (nonhcl-reach.sh): per changed file outside HCL, the example directories the module profile proves
# run no such file, each line's guard checked at the head and the merge base. Bound to the head and
# host.json's merge base.
def valid_nonhcl: type == "object" and keys == ["base_sha", "files", "head_sha"] and all(.head_sha, .base_sha; sha40)
  and (.files | type == "array" and length <= 40 and all(.[]; type == "object" and keys == ["file", "unreached"]
        and (.file | canon_path)
        and (.unreached | type == "array" and length <= 1000 and all(.[]; canon_path) and . == unique))
        and (map(.file) | length == (unique | length)));

# --- Depth (depth.md). The object depth.sh writes, which the run file may carry as "depth". The
# reason tokens: mtf-facts depth's list, then the host's own raises. depth.md holds the same list
# and tests/depth-test.sh checks the two are equal.
def depth_reasons: ["light-docs-only", "focused-within-limits", "focused-no-example",
  "deep-terraform-block", "deep-lock-file", "deep-cli-config", "deep-ci-config", "deep-provider-config",
  "deep-depends-on", "deep-new-type", "deep-block-removed-or-renamed", "deep-variable-contract",
  "deep-output-sensitive", "deep-lifecycle-moved-removed-import", "deep-count-for-each", "deep-provisioner",
  "deep-policy", "deep-module-source-version", "deep-dynamic-structure", "deep-wrappers", "deep-limits",
  "deep-classifier-category", "deep-classifier-unavailable", "deep-classifier-invalid", "deep-classifier-mismatch",
  "deep-affected-fallback", "deep-affected-invalid", "deep-parse-failure",
  "deep-unwalked", "deep-unresolved-consumer", "deep-unresolved-file-dependency", "deep-path-unsafe",
  "deep-too-many-examples", "deep-too-many-files", "deep-test-or-mock", "deep-files-list-mismatch",
  "deep-non-terraform-change"];
def depth_host_reasons: ["deep-owner-raise", "deep-validate-failed"];
def depth_reason: type == "string" and (IN(depth_reasons[], depth_host_reasons[]) or test("^deep-schema-[a-z0-9-]{1,64}$"));
# The checks a depth may leave out (DECISIONS D-1): light A, B, D and Check G past the claims;
# focused only B, as Check D stays in scope there; deep none.
def depth_scope: {"light": ["A", "B", "D", "G-ladder"], "focused": ["B"], "deep": []};
# The schema-pass tokens of schema-pass.md, Inputs: providers, types and head lock files.
def sp_seg: test("^[A-Za-z0-9._-]{1,64}$") and . != "." and . != "..";
def sp_dir: . == "." or (split("/") | length <= 8 and all(.[]; sp_seg));
def sp_src: split("/") | length == 2 and all(.[]; test("^[a-z0-9][a-z0-9-]{0,63}$"));
def sp_local: test("^[A-Za-z][A-Za-z0-9_-]{0,63}$");
def sp_provider: split(":") as $p
  | ($p[0] | IN("head", "base")) and ($p[1] | sp_dir)
  and (if ($p | length) == 3 then $p[2] == "!constraint_unparsable"
         or ($p[2] | split("=") | length == 2 and (.[0] | sp_local) and .[1] == "!registry_host")
       elif ($p | length) == 4 then ($p[2] | split("=") | length == 2 and (.[0] | sp_local) and (.[1] | sp_src))
         and ($p[3] | test("^[0-9A-Za-z.,<>=~! -]{0,64}$"))
       else false end);
def sp_type: split(":") as $p | ($p | length) == 4 and ($p[0] | sp_dir) and ($p[1] | IN("resource", "data"))
  and ($p[2] | test("^[a-z][a-z0-9_]{0,127}$")) and ($p[3] | sp_src);
def sp_lock: split(":") as $p | ($p | length) == 2 and ($p[0] | sp_dir)
  and ($p[1] | split("=") | length == 2 and (.[0] | sp_src) and (.[1] | test("^[0-9]{1,5}\\.[0-9]{1,5}\\.[0-9]{1,5}$")));
def str_list(f): type == "array" and length <= 4096 and all(.[]; type == "string" and f) and length == (unique | length);
# $bound: the object depth.sh writes, with its binding; else the mtf-facts depth output alone.
def valid_depth_shape($bound):
  type == "object"
  # schema_version: the mtf-facts releases that have it write it next to format, 1 when present.
  # Only that raw report may hold it: depth.sh drops it, so a bound object never has it.
  and (if $bound then keys else keys - ["schema_version"] end) == (["format", "depth", "reasons", "checks_out_of_scope", "examples_selected", "examples_out_of_scope",
                "touched_types", "walk", "limits", "schema_providers", "schema_types", "schema_locks"]
               + (if $bound then ["binding"] else [] end) | sort)
  and ($bound or (has("schema_version") | not) or .schema_version == 1)
  and .format == 1 and (.depth | IN("light", "focused", "deep"))
  and (.reasons | type == "array" and length > 0 and length <= 64 and all(.[]; depth_reason)
       and length == (unique | length))
  and (.depth as $d | all(.reasons[]; startswith($d + "-")))
  and (.checks_out_of_scope | str_list(IN(depth_scope["light"][])))
  and (.depth as $d | .checks_out_of_scope - depth_scope[$d] == [])
  and (.examples_selected | str_list(canon_path)) and (.examples_out_of_scope | str_list(canon_path))
  and ((.examples_selected - (.examples_selected - .examples_out_of_scope)) == [])
  # Only focused puts an example out of scope: light and deep select every one.
  and (.depth == "focused" or .examples_out_of_scope == [])
  and (.touched_types | str_list(test("^[a-z][a-z0-9_]{0,127}$")))
  and (.walk | type == "object" and keys == ["complete", "unwalked"] and (.complete | type == "boolean") and (.unwalked | nat))
  and (.limits | type == "object" and keys == ["changed_blocks", "changed_lines", "selected_examples", "tf_files"]
       and all(.[]; nat))
  # A reduced depth only on a whole walk within the D-4 limits; light reads no Terraform file.
  and (.depth == "deep" or (.walk.complete and .walk.unwalked == 0 and .limits.tf_files <= 6
       and .limits.changed_lines <= 200 and .limits.changed_blocks <= 4 and .limits.selected_examples <= 12))
  and (.depth != "light" or .limits.tf_files == 0)
  and (.schema_providers | str_list(sp_provider)) and (.schema_types | str_list(sp_type))
  and (.schema_locks | str_list(sp_lock))
  and (($bound | not) or (.binding | type == "object" and keys == ["base_sha", "diff_sha256", "head_sha", "merge_base"]
       and all(.head_sha, .base_sha, .merge_base; sha40) and (.diff_sha256 | digest)));
def valid_depth: valid_depth_shape(true);

# Raise to deep with reasons: nothing stays out of scope, and the reasons of a reduced depth go.
def depth_raise($r):
  .reasons = ((if .depth == "deep" then .reasons else [] end) + $r | reduce .[] as $x ([]; if IN(.[]; $x) then . else . + [$x] end))
  | .depth = "deep" | .checks_out_of_scope = []
  | .examples_selected = (.examples_selected + .examples_out_of_scope | unique) | .examples_out_of_scope = [];

# The binding the render checks: the head it renders and host.json's merge base, never null.
def depth_bound($h): .binding.head_sha == $h.head_sha and $h.merge_base != null and .binding.merge_base == $h.merge_base;

# --- Our earlier review (verdict.md, Our Earlier Block): the run file's earlier, from the record
# of the posting login's own CHANGES_REQUESTED that prepare read back and the reviewer's judgment
# of each of its blocking findings at the head. Only a resolved finding carries where.
def earlier_records: ["ok", "missing", "edited", "mismatch", "unreadable", "empty", "broken"];
def judgments: ["resolved", "partly", "not-resolved", "not-judged"];
def valid_earlier:
  type == "object" and keys == ["commit_id", "items", "record", "review_id"]
  and (.review_id | nat and . > 0) and (.commit_id | sha40) and (.record | IN(earlier_records[]))
  and (.items | type == "array" and length <= 1000 and all(.[]; type == "object"
        and keys == ["at", "file", "id", "judgment", "line", "rule_id", "severity"]
        and (.id | type == "string" and test("^F-[0-9]{3,4}(@[0-9]{1,16})?$"))
        and (.rule_id | type == "string" and test("^[a-z][a-z0-9_.-]{0,127}$"))
        and (.severity | IN("CRITICAL", "HIGH", "MEDIUM"))
        and (.file | plain_path) and (.line == null or (.line | nat and . > 0))
        and (.judgment | IN(judgments[]))
        and (if .judgment == "resolved"
             then .at | type == "object" and keys == ["file", "line"] and (.file | plain_path) and (.line | nat and . > 0)
             else .at == null end))
       and (map(.id) | length == (unique | length)))
  # A record that is not ok has no finding to judge, and an ok one has at least one.
  and ((.record == "ok") == (.items != []));
def own_block($h): ($h.own_review // {}).state == "CHANGES_REQUESTED";
# The earlier object the render reads: none without an own block; a record of another review or
# commit is a mismatch, and no record at all is missing.
def earlier_of($in): $in.host as $h | ($in.run.earlier // null) as $e
  | if own_block($h) | not then null
    elif $e == null then {record: "missing", items: []}
    elif $e.review_id == $h.own_review.id and $e.commit_id == $h.own_review.commit_id then $e
    else {record: "mismatch", items: []} end;
def earlier_cleared($e): $e != null and $e.record == "ok" and $e.items != [] and all($e.items[]; .judgment == "resolved");

# --- Owner decisions (verdict.md, Owner Decisions): the run file's owner_decisions, what the owner
# decided in the fix this head carries, taken by review-run.sh prepare from a file named to it.
# The rules a decision may match, each with the line its finding takes: a closed list of the scope
# rules a maintainer's decision or the base's docs/SCOPE.md settles. The rule registry marks no
# security rule, so the list says what may match; every rule outside it never matches, claim.*,
# compat.*, review.* and every security rule included, and a CRITICAL finding of any rule never does.
# tests/render-comment-test.sh holds the list to the registry: each a scope.* row that is never CRITICAL.
def decidable: {"scope.boundary": "decided-record", "scope.new-submodule": "decided-record",
  "scope.composition": "decided-merge", "scope.new-module": "decided-merge"};
# The block address of a finding, as the fix skill takes it (stage-contract.md): the first code span
# of its summary, then of its fix, that is a block address; "" when none is.
def block_addr:
  [(.summary // ""), (.suggested_fix // "") | [scan("`([^`]+)`")[0]] | .[]
   | select(test("^(resource|data) \"[^\"]+\" \"[^\"]+\"$|^(variable|output|module) \"[^\"]+\"$|^(locals|terraform)$"))]
  | .[0] // "";
# choice is the owner's own wording, null unless the run opted in to showing it.
def valid_owner_decisions:
  type == "array" and length > 0 and length <= 20 and all(.[]; type == "object"
    and keys == ["address", "choice", "file", "rule_id"]
    and (.rule_id | type == "string" and test("^" + rule_pat + "$"))
    and (.file | plain_path and length <= 300)
    and (.address | type == "string" and length <= 300 and (test("[\\x00-\\x1f\\x7f`]") | not))
    and (.choice == null or (.choice | type == "string" and length <= 200 and test("^[\\x20-\\x7e]+$") and (test("`") | not))));
# The findings a decision matches, [{id, choice}]. A finding that names a block matches the one
# decision of its rule, file and block address when no other finding shares the three. Else, when
# the finding or the decision names no block, it matches only as the one finding of its rule and
# file against the one decision of that rule and file: two empty addresses are no exact match, so a
# second decision or a second finding of the rule and file leaves nothing matched. Two addresses
# that differ, two candidates on either side, a rule outside the list or a CRITICAL finding: no
# match, and the finding renders as without the file.
def decided($findings; $ds):
  ($findings | map(. + {addr: block_addr})) as $all
  | [ $all[] | . as $f
      | select(.severity != "CRITICAL" and (decidable | has($f.rule_id)))
      | [$ds[] | select(.rule_id == $f.rule_id and .file == $f.file)] as $d2
      | [$all[] | select(.rule_id == $f.rule_id and .file == $f.file)] as $f2
      | [$d2[] | select(.address == $f.addr)] as $d3
      | [$f2[] | select(.addr == $f.addr)] as $f3
      | (if $f.addr != "" and ($d3 | length) == 1 and ($f3 | length) == 1 then $d3[0]
         elif ($d2 | length) == 1 and ($f2 | length) == 1 and ($d2[0].address == "" or $f.addr == "") then $d2[0]
         else null end) as $d
      | select($d != null) | {id: $f.id, choice: $d.choice} ];

def valid_run:
  type == "object"
  and ((keys - ["behaviour", "depth", "earlier", "examples", "floors", "nonhcl", "owner_decisions", "plan_mode", "profile", "skipped_files", "tests"]) == ["counts", "coverage", "format", "plan_ran", "triage", "verify_gaps"])
  and ((has("earlier") | not) or (.earlier | valid_earlier))
  and ((has("owner_decisions") | not) or (.owner_decisions | valid_owner_decisions))
  # The reviewer's profile line, as the run checked it against its handover.
  and ((has("profile") | not) or (.profile | type == "object" and keys == ["label", "tree"]
        and (.label | type == "string" and test("^(shipped:[a-z0-9-]{1,64}|custom)$"))
        and (.tree | type == "string" and test("^([0-9a-f]{64}|none)$"))))
  and ((has("tests") | not) or (.tests | valid_tests))
  and ((has("behaviour") | not) or (.behaviour | valid_behaviour))
  and ((has("floors") | not) or (.floors | valid_floors))
  and ((has("nonhcl") | not) or (.nonhcl | valid_nonhcl))
  # The changed files over the review budget, repository-relative, which the reviewer was not handed.
  and ((has("skipped_files") | not) or (.skipped_files | type == "array" and length > 0 and length <= 3000
        and all(.[]; type == "string" and length > 0 and length <= 1024 and (test("[\\x00-\\x1f\\x7f`]") | not))
        and length == (unique | length)))
  and ((has("depth") | not) or (.depth | valid_depth))
  # The host writes "plan pass skipped at light depth" at light only, where the plan pass is out of scope.
  and ((any(.coverage.unplanned[]?; .reason == "plan pass skipped at light depth") | not) or .depth.depth? == "light")
  # The plan pass mode of the plan record, and the example counts the COMPACT verdict line states.
  and ((has("plan_mode") | not) or (.plan_mode | IN("laptop", "runner")))
  # count is every selected example, skipped those not run for a version bump only, validated those
  # that passed validate: neither a skipped one nor a verification gap can have passed.
  and ((has("examples") | not) or (.examples | type == "object" and keys == ["count", "skipped", "validated"]
        and (.count | nat) and (.skipped | nat) and (.validated | nat))
        and .examples.validated + .examples.skipped <= .examples.count - (.verify_gaps | length)
        and ([.coverage.unplanned[] | select(.reason != "no example directory")] | length) <= .examples.count)
  and .format == 1
  and (.triage | type == "boolean") and (.plan_ran | type == "boolean")
  and (.verify_gaps | type == "array" and all(.[]; type == "object"
        and keys == ["dir", "reason"] and (.dir | plain_path) and (.reason | IN(gap_reasons[]))))
  and (.coverage | type == "object" and (keys - ["covered_skips", "planned", "skip_base_sha", "skip_head_sha"]) == ["class", "inert", "unplanned"]
        # The examples whose own plan at the head succeeded: a covered one may have failed as at the base.
        and ((has("planned") | not) or (.unplanned as $u | .planned | type == "array" and all(.[]; plain_path)
              and length == (unique | length) and all(.[]; . as $d | all($u[]?; .dir != $d))))
        # covered_skips comes with both SHAs or not at all.
        and ([has("covered_skips", "skip_base_sha", "skip_head_sha")] | unique | length == 1)
        and ((has("covered_skips") | not) or ((.covered_skips | valid_covered) and all(.skip_head_sha, .skip_base_sha; sha40)))
        and (.class | IN("complete", "partial", "none")) and (.inert | type == "boolean")
        and (.unplanned | type == "array" and all(.[]; type == "object"
              and keys == ["dir", "reason"] and (.dir | plain_path) and (.reason | IN(unplanned_reasons[]))))
        and ((.class == "complete") == (.unplanned == [])))
  and (.counts == null or (.counts | type == "object"
        and keys == ["conversation-claims-unread", "instruction-like-text-from-others",
                     "review.quoted-claim-unverifiable"]
        and all(.[]; nat)));

# --- Model text: the assessment, and the summary and suggested_fix of a finding.

# As the body prints it: code spans and escaped text, so no word of it can imitate or hide another
# part of the body. A code span is one pair of single backticks on one line; every other backtick is
# escaped, so GitHub pairs the same ones. In the text between them each character that can start
# markdown or HTML gets a backslash, a block's first character at the start of a line too. Two forms
# a backslash alone does not stop: a bare URL becomes a link that swallows the characters after it,
# backslashes and backticks included, so its "://" or "www." is broken with one, and GitHub looks for
# math after it has dropped the backslashes, so a "$" stands in an element of its own. An at-mention
# becomes a code span here, as wrap_mentions makes it in the rest of the body, and one with the code
# span it touches, since two in a row would show the backticks between them.
def mention_re: "@[A-Za-z0-9_-]+(/[A-Za-z0-9_.-]+)?";
def prose: . as $s
  | reduce match("(?<code>(?<!`)`[^`\n]+`(?!`))|(?<mention>" + mention_re + ")|(?<math>\\$)"
      + "|[\\\\`*_{}\\[\\]<>~|&]|:(?=//)|(?<=[wW]{3})\\.|(?:\\A|(?<=\n))(?:[#=:+-]|[0-9]+[.)])"; "g") as $m ({at: 0, out: ""};
      ([$m.captures[] | select(.name != null and .length > 0) | .name][0]) as $k
      | (.span == $m.offset) as $touch
      | .out += $s[.at:$m.offset]
      | .at = $m.offset + $m.length
      | if $k == "code" or $k == "mention" then
          (if $touch then .out |= .[:-1] else .out += "`" end)
          | .out += ($m.string | if $k == "code" then .[1:-1] else . end) + "`" | .span = .at
        else .out += ($m.string | if $k == "math" then "<span>$</span>" else .[:-1] + "\\" + .[-1:] end) end)
  | .out + $s[.at:];

# The assessment without white space at the start or end of a line, one blank line between paragraphs.
def assessment_text:
  sub("\\A[ \n]+"; "") | sub("[ \n]+\\z"; "")
  | [splits(" *\n *\n[ \n]*") | [splits(" *\n *")] | join("\n")] | join("\n\n");
# What is wrong with an assessment, a fixed text, null when nothing is. Escaping cannot express these:
# a length, a number of paragraphs, and a character outside printable ASCII, which can look like
# another one or turn the direction of the text.
def assessment_wrong:
  if test("[^\\x20-\\x7e\\n]") or (test("[\\x21-\\x7e]") | not) then "it is not printable ASCII text"
  else (assessment_text | split("\n\n")) as $ps
    | if ($ps | length) > 2 then "it has more than two paragraphs"
      elif ($ps | map(length) | add) > 700 then "it is over 700 characters"
      else null end end;

# --- Paths: Step 8 puts the module root prefix back in front of a module-root-relative path.

# A name the pull request controls renders in a code span only when every character is in this set.
def allowed: test("^[A-Za-z0-9._/-]+$");
def repo_path($p): if $p == "" then . elif . == "." then $p else $p + "/" + . end;

# Provider floor changes, continued: Check A ran, and the marking (behaviour evidence above).
def check_ran($findings; $run; $check; $prefix): ($run.triage | not)
  and (any(($run.depth.checks_out_of_scope // [])[]; . == $check) | not)
  # a reviewer-written check-not-run has no subject and names its check only in prose, so any one counts
  and (any($findings[]; .rule_id == "review.check-not-run" and ((.subject // null) == null or (.subject | startswith($prefix)))) | not);
def check_a_ran($findings; $run): check_ran($findings; $run; "A"; "compat.");
def file_dir: split("/") | .[:-1] | join("/") | if . == "" then "." else . end;
# The published versions the floors resolve to go up inside one major version. The constraints alone do
# not say it: ">= 5.90" to ">= 5.96" is 5.90.0 to 6.0.0 when no 5.96 was published.
def floor_in_major: .old_floor != null and .floor != null
  and ([.old_floor, .floor] | map(split(".") | map(tonumber)) | .[0][0] == .[1][0] and .[0] < .[1]);
def floors_bound($fl; $h):
  $fl != null and $fl.head_sha == $h.head_sha
       and $h.merge_base != null and $fl.base_sha == $h.merge_base;
def mark_floors($findings; $run; $h):
  if . == null or .status != "ran" then . else
    ($run.floors // null) as $fl | $h.prefix as $p
    | floors_bound($fl; $h) as $bound
    # The files of the triggers not known to be on required_version, one entry per trigger.
    | [.triggers[] | select(.category == "provider-version-floor-change" and .constraint != "terraform") | .file] as $pf
    | .triggers |= map(. as $t
        | if .state == "unverifiable" and .category == "provider-version-floor-change" and .floor_move == "raised"
             and (((.also_categories // []) - ["provider-version-floor-change"]) == [])
             and $bound and ([$fl.dirs[] | select(.dir == ($t.file | file_dir | repo_path($p)))] as $e
               | any($e[]; .provider == $t.constraint and floor_in_major)
                 and ((any($findings[]; .rule_id == "compat.provider-floor-raised" and .file == $t.file)
                       and ([$pf[] | select(. == $t.file)] | length) == 1)
                      or (check_a_ran($findings; $run) and all($e[]; .read))))
          then . + {floor: true} else . end)
  end;

# Index compatibility findings once for all three plan guards. Triggers and findings
# are module-relative. Only bound floors can add repository-relative versions.tf files.
# A directory or an unknown path can block a mark but cannot name a floor trigger. A path that starts
# with the module root prefix, is that prefix or is a directory above it can be repository-relative or a
# nested path of that name: unknown.
def compat_by_dir($findings; $run; $h):
  (if $h.prefix == "" then "" else $h.prefix + "/" end) as $root
  | [.triggers[]?.file] as $files
  | ([$files[] | select(canon_path)] +
     [ $run.floors | select(floors_bound(.; $h)) | .dirs[].dir
       | if . == "." then "versions.tf" else . + "/versions.tf" end
       | select(startswith($root)) | ltrimstr($root) ]) as $known
  | [$findings[] | select(.rule_id | startswith("compat."))
     | .file as $path
     | if $root != "" and (($path | startswith($root)) or ($root | startswith($path + "/"))) then {}
       elif ($path | IN($known[])) then {file, rule_id, severity, dir: ($path | file_dir)}
       elif any($known[]; startswith($path + "/")) then {tree: $path}
       else {} end] as $scopes
  | reduce ($files | map(file_dir) | unique[]) as $d ({};
      .[$d] = [$scopes[] | .tree as $tree
               | select(if .file != null then .dir == $d
                        elif $tree != null then $d == $tree or ($d | startswith($tree + "/"))
                        else true end)]);

# A Terraform floor in an example (verdict.md, Terraform floors in examples): behaviour-pass.sh marked
# the trigger from the engine's output and the plan coverage. The run file is held to the same again:
# the plan pass ran, its coverage names that very example as planned, which no example that failed as it
# did at the base or was never selected is, the example is not out of scope, there is no module root
# prefix, and no compat.* finding, at any severity, sits in its directory. mark_floors never clears
# such a trigger: it is on required_version.
def mark_example_floors($by_dir; $run; $h):
  if . == null or .status != "ran" or $run.triage or ($run.plan_ran | not) or $h.prefix != "" then . else
    ($run.coverage.planned // []) as $planned | ($run.depth.examples_out_of_scope // []) as $out
    | .triggers |= map((.example_floor // null) as $d
        | if $d != null and ($planned | index($d) != null) and ($out | index($d) == null)
             and $by_dir[$d] == []
          then . + {example_floor_judged: true} else . end)
  end;
def example_floor_count: if . == null then 0 else [.triggers[] | select(example_floor_ok)] | length end;

# The one exception to the directory guard (verdict.md, Undemonstrated features).
# mark_floors already checked the binding, the provider, floor_move and the published
# versions for each judged trigger. Require the converse too: every entry was read and
# has a judged trigger, even when a finding would have sufficed for mark_floors alone.
def beside_raise($compat; $findings; $run; $h; $dir; $triggers):
  ($compat | length) == 1 and $compat[0].rule_id == "compat.provider-floor-raised" and $compat[0].severity == "LOW"
  and check_a_ran($findings; $run) and check_ran($findings; $run; "B"; "coverage.")
  and ([$triggers[] | select((.file | file_dir) == $dir
          and any(.category, (.also_categories // [])[]; . == "provider-version-floor-change"))] as $moves
       | any($moves[]; .file == $compat[0].file)
         and all($moves[]; .floor == true)
         and all($run.floors.dirs[] | select(.dir == ($dir | repo_path($h.prefix)));
                 .read and (.provider | IN($moves[].constraint))));

# Both marks require the whole selection and the same compatibility check. Only
# identical can also cover an added resource, and only on its own.
def demo_categories: ["dynamic-block-change", "unclassified-change"];
def same_categories: ["dynamic-block-change", "unclassified-change"];
def mark_undemonstrated($by_dir; $findings; $run; $h):
  if . == null or .status != "ran" then . else
    (($run.triage | not) and $run.plan_ran and $run.coverage.class == "complete"
     and (($run.depth.examples_out_of_scope // []) == [])) as $whole
    | .triggers as $triggers
    | .triggers |= map(. as $t
        | $by_dir[$t.file | file_dir] as $compat
        | if $whole and .state == "unverifiable" and .unexercised == true
             and ([.category, (.also_categories // [])[]] - demo_categories == [])
          then {demo: true}
          elif $whole and .state == "unverifiable" and (.identical | type == "array")
             and (([.category, (.also_categories // [])[]] - same_categories == [])
                  # A managed resource the change adds, gated on new variables alone, never merged.
                  or (.category == "resource-added-or-removed" and ((.also_categories // []) == [])))
          then {same: true} else {} end
        | if . == {} or $compat == []
             or beside_raise($compat; $findings; $run; $h; ($t.file | file_dir); $triggers)
          then $t + . else $t end)
  end;
# Every reading that clears or refutes a trigger, in the render's order, on the module-relative findings.
def judge($findings; $run; $h; $checks):
  behaviour_of($run) | with_reported($findings) | mark_tests($run.tests) | mark_ci($checks)
  | compat_by_dir($findings; $run; $h) as $by_dir
  | mark_floors($findings; $run; $h) | mark_example_floors($by_dir; $run; $h)
  | mark_undemonstrated($by_dir; $findings; $run; $h);
def demo_count: if . == null then 0 else [.triggers[] | select(demo_ok)] | length end;
def same_count: if . == null then 0 else [.triggers[] | select(same_ok)] | length end;
# A covered trigger that adds or removes a resource (verdict.md, Added resources): the plan shows the
# resource plans, not that existing callers get what they had, so it keeps the verdict off rule 8.
def added_ok: .state == "covered" and any(.category, (.also_categories // [])[]; . == "resource-added-or-removed");
def added_count: if . == null then 0 else [.triggers[] | select(added_ok)] | length end;

# --- The ladder (verdict.md). Input: {findings, signals: {checks, threads, review_decision,
# mergeability}, unresolved, triage, gaps, refuted, unplanned, covered}. The disputed note is the
# one finding it does not read. covered counts the skipped examples whose skip is covered
# (verdict.md, Covered safety-gate skips): they leave rule 4, and keep the verdict off rule 8, as
# a Checks signal of jobless does (verdict.md, Host Signals).

# The findings that are themselves verification gaps: rule 4 reads them as unknowns.
def gap_rules: ["review.check-not-run", "review.no-change-identified", "review.verification-incomplete"];
# Changed files over the review budget were not reviewed: one gap of rule 4, however many.
def skipped_gap: if (.skipped_files // []) == [] then 0 else 1 end;
# A plan step the host recorded as not run (review-run.sh plan --not-run): one gap of rule 4,
# however many examples it left unplanned, and one even for an inert change.
def plan_not_run_gap: if any(.coverage.unplanned[]; .reason | IN(plan_not_run_reasons[])) then 1 else 0 end;
# A known MEDIUM blocker: a MEDIUM finding outside review.*, which says how far the review reached
# and is no defect of the change. It outranks every unknown, so rules 4 and 5 apply only without
# one and rule 6 blocks on it (verdict.md, The Ladder). The ladder reads registry rules only, so an
# unregistered MEDIUM is a gap of rule 4, never a known blocker.
def known_medium: any(.[]; .severity == "MEDIUM" and (.rule_id | startswith("review.") | not));

# Rule 4's unknowns other than plan coverage.
def has_unknown:
  (.findings | map(select(.rule_id != "review.tool-disputed"))) as $f | .signals as $g
  | .triage or any($g[]; . == "unknown") or any($f[]; .rule_id | IN(gap_rules[])) or .gaps > 0;

def ladder:
  (.findings | map(select(.rule_id != "review.tool-disputed"))) as $f
  | .signals as $g
  | def has_sev($s): any($f[]; .severity == $s);
  ($f | known_medium) as $m
  | if has_sev("CRITICAL") and .refuted == 0
     and all($f[] | select(.severity == "CRITICAL" or .severity == "HIGH"); .rule_id | startswith("compat."))
    then {rule: 0, verdict: "hold for the next major"}
  elif has_sev("CRITICAL") then {rule: 1, verdict: "block"}
  elif has_sev("HIGH") or .refuted > 0 then {rule: 2, verdict: "block"}
  elif any($g.checks, $g.review_decision, $g.mergeability; . == "fail") then {rule: 3, verdict: "block"}
  # Rule 4 is binary (verdict.md, Binary Resolution): every unknown in a yes class lands at approve
  # with nits; any other unknown is not approved, a point a maintainer must check.
  # A yes outcome never improves a verdict: it is taken only where the same ledger without the
  # witnessed examples gives approve or approve with nits; otherwise the rung below decides.
  elif ($m | not) and (has_unknown or .unplanned_open > 0)
       and ((.binary_yes == true and ((.unplanned_open = 0 | .binary_yes = false | ladder.verdict)
             | IN("approve", "approve with nits") | not)) | not)
    then {rule: 4, verdict: (if .binary_yes == true then "approve with nits" else "not approved" end)}
  elif ($m | not) and .unresolved > 0 then {rule: 5, verdict: "changes suggested"}
  elif has_sev("MEDIUM") then {rule: 6, verdict: "block"}
  elif has_sev("LOW") or .covered > 0 or .example_floors > 0 or .undemonstrated > 0 or .identical > 0 or .added > 0 or $g.checks == "jobless" or .nonhcl_cap then {rule: 7, verdict: "approve with nits"}
  else {rule: 8, verdict: "approve"} end;

def verdict_line: {
  "hold for the next major": "Breaking. Hold for the next major release.",
  "block": "Changes requested before merge.", "not approved": "Not approved. A maintainer must check the points below before merge.",
  "changes suggested": "Changes suggested.", "approve with nits": "Good to merge, with nits.",
  "approve": "Good to merge."}[.];

# render-output.md: block proposes REQUEST_CHANGES, approve APPROVE, the rest COMMENT; of the
# clamps only draft and closed or merged apply, each turning the event into COMMENT. Over the
# posting login's own block (verdict.md, Our Earlier Block), $replace says whether APPROVE may
# replace it; every other non-block verdict proposes COMMENT.
def proposed_event($state; $own; $replace):
  if $state.draft or $state.state == "closed" or $state.merged then "COMMENT"
  elif . == "block" then "REQUEST_CHANGES"
  elif $own then (if $replace then "APPROVE" else "COMMENT" end)
  elif . == "approve" then "APPROVE" else "COMMENT" end;

# A merge conflict alone (verdict.md, Clamps): rule 3 blocks on mergeability, and the same ladder
# read with mergeability as pass would not block. The verdict stays block; the event is COMMENT.
# Input: the ledger the ladder reads.
def conflict_only: .signals.mergeability == "fail" and ladder.rule == 3
  and ((.signals.mergeability = "pass" | ladder).verdict != "block");

# Decided findings alone block (verdict.md, Owner Decisions): the ladder blocks, and the same ladder
# read without the findings the owner decided lands at rule 7 or 8 with a Checks signal that is not
# jobless. The verdict stays block; the event is COMMENT. Any other blocker, any unknown, a witnessed
# one at rule 4 included, an open thread or a workflow that started no job leaves the event as it
# was. Input: the ledger the ladder reads, with decided_ids.
def decided_only: .decided_ids as $ids | $ids != [] and ladder.verdict == "block" and .signals.checks != "jobless"
  and ((.findings |= map(select(.id | IN($ids[]) | not)) | ladder.rule) | IN(7, 8));

def count_word: if . == 1 then "A"
  else (["Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"][. - 2] // tostring) end;
def and_join: if length <= 1 then .[0] else (.[:-1] | join(", ")) + " and " + .[-1] end;

# --- The fixed strings. comment-format.md, Host Render Strings, is the source: its table holds
# these keys and texts exactly, and tests/render-comment-test.sh checks the two are equal.
# {name} is a placeholder, filled in one pass by tx.

def texts: {
  "rationale-0": "The only CRITICAL and HIGH findings carry a `compat.*` rule_id. When only breaking-change findings block, the change waits for the next major release (ladder rule 0).",
  "rationale-open-one": "A {severity} finding is open. Any {severity} finding blocks merge (ladder rule {rule}).",
  "rationale-open-many": "{count} {severity} findings are open. Any {severity} finding blocks merge (ladder rule {rule}).",
  "rationale-2-refuted": "The behaviour evidence refutes a change or a claim of the description. Refuted behaviour blocks merge (ladder rule 2).",
  "rationale-3-one": "Failing host signal: {signals}. A failing host signal blocks merge (ladder rule 3).",
  "rationale-3-many": "Failing host signals: {signals}. A failing host signal blocks merge (ladder rule 3).",
  "rationale-3-conflict": "The branch has a merge conflict, and no finding or other host signal blocks merge, so this review is a comment and requests no changes (ladder rule 3).",
  "rationale-3-conflict-unknown": "Some checks could not run, so a maintainer must also check them.",
  "rationale-4-yes": "Some examples were not planned, and a planned example witnessed each, as listed below. Such gaps alone mean approve with nits, with their risk named (ladder rule 4).",
  "verdict-conflict": "Rebase needed before merge.",
  "verdict-decided": "Blocked only by findings the owner has decided. No change is requested.",
  "rationale-decided": "The owner decided every finding that blocks, as listed below, so this review is a comment and requests no changes.",
  "todo-lead-decided": "No change is requested. The items below are optional.",
  "decided-intro": "The owner decided the findings below after an earlier review. Each rule still applies, and this review does not ask for them again.",
  "decided-finding": "- `{rule_id}` - {location} - {severity} - {summary}",
  "decided-record": "  - Decided by the owner: {choice}. The rule still applies; record the exception in `docs/SCOPE.md` on the base branch, or change the code.",
  "decided-merge": "  - Decided by the owner: {choice}. The rule still applies and no record clears it; merging the change accepts the exception.",
  "decided-choice-default": "kept as is",
  "rationale-4-triage": "A triage run leaves its deferred checks unknown. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-checks": "The check results could not be read, so a failing check may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-checks-jobless": "A workflow ended without starting a job, so the repository's CI did not run. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-threads": "Review thread resolution could not be read, so an open objection may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-review-decision": "The reviews could not be read, so a request for changes may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-mergeability": "Mergeability could not be read, so a merge conflict may exist. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-no-change": "The workspace did not hold the change. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-check-not-run": "A check did not run, so a defect it covers may be open. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-verification-incomplete": "The behaviour evidence handed to the review was incomplete, so a behaviour change may be unchecked. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-unregistered": "A finding names a rule that is not in the rule registry, so its severity cannot decide the verdict. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-skipped": "The change is over the review budget, so some changed files were not reviewed, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-4-listed":"A check this review needs could not run, as listed below. An unknown other than an example a planned example witnessed is a point a maintainer must check (ladder rule 4).",
  "rationale-5": "Review threads are still unresolved. Unresolved threads mean changes are suggested (ladder rule 5).",
  "rationale-7": "Only LOW findings remain. LOW findings alone mean approve with nits (ladder rule 7).",
  "rationale-7-undemonstrated": "No finding is open, and a change sets a resource no planned example creates, so no plan shows it. With such a change, approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-added": "No finding is open, and a change adds or removes a resource that the examples plan. A plan shows the resource plans, not that existing callers keep what they had, so approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-identical": "No finding is open, and an added input planned the same as before in the existing examples, which shows only its default. With such a change, approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-identical-nonhcl": "No finding is open, an added input planned the same as before in the existing examples, which shows only its default, and a behaviour change is outside Terraform, where a plan does not show what the changed file does. With such changes, approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-covered": "No finding is open, and some examples were not planned. With examples not planned, approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-nonhcl": "No finding is open, and a behaviour change is outside Terraform, where a plan does not show what the changed file does. With such a change, approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-example-floor": "No finding is open, and an example raises or adds its Terraform version floor. The example planned on one Terraform release, which need not be the floor itself, so approve with nits is the best verdict (ladder rule 7).",
  "rationale-7-jobless": "No finding is open, and a workflow ended without starting a job, so the repository's CI did not run. While it has not run, approve with nits is the best verdict (ladder rule 7).",
  "rationale-8": "No finding is open. With nothing open, the change is approved (ladder rule 8).",
  "signal-name-checks": "checks",
  "signal-name-review-decision": "review decision",
  "signal-name-mergeability": "mergeability",
  "checks-pass": "Checks pass.",
  "checks-fail": "Checks fail.",
  "checks-unknown": "Checks: unknown.",
  "checks-unknown-jobless": "Checks: unknown, as a workflow ended without starting a job.",
  "checks-jobless": "Checks: not run, as a workflow ended without starting a job.",
  "mergeability-pass": "Mergeable.",
  "mergeability-fail": "Not mergeable.",
  "mergeability-unknown": "Mergeability: unknown.",
  "mergeability-not-applicable": "Mergeability: not applicable.",
  "review-decision-pass": "Approved.",
  "review-decision-fail": "Changes requested.",
  "review-decision-none": "No review yet.",
  "review-decision-unknown": "Review decision: unknown.",
  "threads-pass": "Threads resolved.",
  "threads-unresolved": "Unresolved threads: {count}.",
  "threads-unknown": "Thread resolution: unknown.",
  "patch-unavailable": "- The patch of {path} was unavailable, so its changes could not be read.",
  "thread-resolution-unknown": "- Review thread resolution: the thread query was unavailable, so review comments were grouped by reply instead. Whether the open threads are resolved is unknown.",
  "prose-truncated": "- Quoted prose was truncated, so part of the discussion was not read.",
  "threads-over-count": "- {count} review thread comments over the count did not reach the review.",
  "verification": "- Verification of {dir}: {reason}.",
  "verification-more": "- {count} more example directories with a check that could not run are not listed.",
  "unplanned-group-one": "- 1 example was not planned: {reason}.",
  "unplanned-group-many": "- {count} examples were not planned: {reason}.",
  "unplanned-name": "  - {dir}",
  "unplanned-more": "- {count} more examples that were not planned are not listed.",
  "skipped-files-one": "- 1 changed file was over the review budget and was not reviewed:",
  "skipped-files-many": "- {count} changed files were over the review budget and were not reviewed:",
  "skipped-group-one": "  - {dir}: 1 file",
  "skipped-group-many": "  - {dir}: {count} files",
  "skipped-root": "the module root",
  "skipped-outside": "outside the module root",
  "skipped-name": "    - {path}",
  "skipped-more": "    - and {count} more.",
  "skipped-groups-more": "  - {count} more files in other top-level directories.",
  "unplanned-no-examples": "- The module has no example directory, so no example could be planned.",
  "unplanned-inert": "- The change reaches no Terraform configuration, so the examples below that were not planned leave nothing unknown.",
  "unplanned-triggers-inert": "- Every behaviour change is inert, so the examples below that were not planned leave nothing unknown.",
  "unplanned-covered": "- Not planned: {dir} ({gate} hit in {path}, same at base {base}).",
  "unplanned-covered-downloaded": "- Not planned: {dir} ({gate} hit in a downloaded module; the pull request cannot change it).",
  "unplanned-covered-by": "- Covered by: {attribute} planned in {example} as {address} at {head}.",
  "unplanned-covered-exception": "- Not planned: {dir} (recorded exception, it needs {exception}, in {path}, same at base {base}).",
  "unplanned-covered-design": "- Not planned: {dir} (the review role was denied a data source read, `environment ({reason})`, at head {head} and at base {base}).",
  "unplanned-covered-refused": "- Not planned: {dir} (the plan proxy refused a host its data sources read, by design, `environment ({reason})`, at head {head} and at base {base}).",
  "nonhcl-unreached-one": "- By the module profile, 1 example above runs no changed file outside Terraform, so it leaves nothing unknown.",
  "nonhcl-unreached-many": "- By the module profile, {count} examples above run no changed file outside Terraform, so they leave nothing unknown.",
  "behaviour-not-run": "- Behaviour check: {reason}, so no change was classified or verified.",
  "behaviour-trigger": "- Behaviour change at {location} ({category}): not verified.",
  "behaviour-trigger-groups": "- {count} behaviour changes not verified: {categories}.",
  "behaviour-trigger-limit": "- Behaviour change at {location} ({category}): not verified, a review tool limit: {limit}.",
  "limit-file-size": "a file over the size limit the review reads",
  "limit-parser-limit": "a file over the limits of the HCL parser",
  "limit-no-input-states": "a reference the offline sweep has no states for",
  "limit-module-call-argument": "a module call argument, which no plan shows",
  "behaviour-trigger-invalid": "- Behaviour change at {location} ({category}): not verified (the head does not validate in any example).",
  "behaviour-trigger-groups-invalid": "- {count} behaviour changes not verified (the head does not validate in any example): {categories}.",
  "behaviour-capped-one": "- 1 more behaviour change over the classifier cap: not verified.",
  "behaviour-capped": "- {count} more behaviour changes over the classifier cap: not verified.",
  "behaviour-evidence-capped-one": "1 change is over the classifier cap and was not classified, one unknown listed below.",
  "behaviour-evidence-capped": "{count} changes are over the classifier cap and were not classified, one unknown listed below.",
  "behaviour-claim": "- Claim {claim_id} from the description: not verified.",
  "rule-unregistered": "- `{rule_id}` at {location}: rule not in the registry, so this {severity} finding does not decide the verdict.",
  "rule-unregistered-low": "- `{rule_id}` at {location}: rule not in the registry; this LOW finding counts as any LOW finding.",
  "behaviour-untested": "No test is known to cover what changed outside Terraform in {files}. A passing check or test run does not show that any test runs it.",
  "behaviour-floor-judged": "Provider floor changes judged by Check A, which no behaviour level verifies: {count}.",
  "behaviour-example-judged-one": "1 judged by its example's plan",
  "behaviour-example-judged-many": "{count} judged by their examples' plans",
  "example-floor-trigger": "- Planned: {location}: {example} planned at the head with its new Terraform version floor, on one release that need not be the floor itself.",
  "behaviour-undemonstrated": "Changes to a resource no planned example creates, which no plan can show: {count}.",
  "undemonstrated-trigger": "- Not demonstrated: {location} ({category}): no planned example creates this resource, so no plan shows the change.",
  "added-trigger": "- Added or removed: {location} ({category}): an example plans it; existing callers that reach it get the change on their next apply.",
  "behaviour-identical": "Added inputs the existing examples plan the same as before, on their default only: {count}.",
  "behaviour-equal-floor": "The plans were equal with the same provider version on both sides, so they would miss a default changed by the newer provider.",
  "behaviour-unexercised-floor": "Even equal plans with the same provider version on both sides would miss a default changed by the newer provider.",
  "identical-trigger": "- Same plan: {location} ({category}): {examples}, as at the merge base, planned the same with the base and the head module, from empty state; the new path is not shown.",
  "behaviour-evidence": "Behaviour evidence: {changes} classified: {verified} verified, {covered} covered by a plan, {inert} inert{judged}, {refuted} refuted, {unverifiable} not verified; {claim_count}: {claims_verified} verified, {claims_refuted} refuted, {claims_unverifiable} not verified.",
  "thread-match": "- {location}: this review has a finding at the same path and line.",
  "thread-no-match": "- {location}: this review has no finding at the same path and line.",
  "todo-lead-block": "To make this mergeable, resolve each checklist item below and push.",
  "todo-lead-closed": "This pull request is closed. If it is reopened, resolve each checklist item below and push to make it mergeable.",
  "todo-lead-4": "This review is incomplete, so a later run may add items. The items below are known.",
  "todo-lead-7": "Nothing blocks merge. The items below are optional.",
  "todo-lead-7-jobless": "Nothing in the change blocks merge. The workflow item below needs a maintainer; any other item is optional.",
  "todo-lead-0": "This change is breaking. Merge it in the next major release. To merge it sooner, restore compatibility with the fixes named below. Any checklist items below also block merge.",
  "todo-checks": "Fix the failing checks, or re-run them if your change did not cause the failure.",
  "todo-mergeability": "Resolve the merge conflict.",
  "todo-rebase": "Rebase the branch on its base branch to resolve the merge conflict.",
  "todo-review-decision": "Address the requested changes.",
  "todo-threads-one": "Resolve the open review thread.",
  "todo-threads-many": "Resolve the {count} open review threads.",
  "todo-fix-one": "`{rule_id}`: apply the Fix at {locations}.",
  "todo-fix-many": "`{rule_id}` ({count}): apply the Fix at {locations}.",
  "todo-fix-root-one": "Resolve `{rule_id}`: see its Fix under Findings.",
  "todo-fix-root-many": "Resolve `{rule_id}` ({count}): see its Fixes under Findings.",
  "todo-compat-one": "`{rule_id}`: the Fix at {locations} is one way to restore compatibility; see Findings.",
  "todo-compat-many": "`{rule_id}` ({count}): the Fixes at {locations} are one way to restore compatibility; see Findings.",
  "todo-optional-one": "Optional: `{rule_id}` at {locations}.",
  "todo-optional-many": "Optional: `{rule_id}` ({count}) at {locations}.",
  "todo-more": ", and {count} more",
  "todo-refuted": "Behaviour change at {location} ({category}): the evidence refutes it. Fix the change or correct the description.",
  "todo-generated": "Documentation tables are generated. After the edits above, run `pre-commit run -a` and commit the result. Do not edit them by hand.",
  "todo-triage": "This was a triage run. The full review has not run.",
  "todo-checks-unknown": "Check results could not be read or are still running.",
  "todo-checks-jobless-one": "Maintainer: approve or re-run the workflow that never started a job: {workflows}.",
  "todo-checks-jobless-many": "Maintainer: approve or re-run the workflows that never started a job: {workflows}.",
  "todo-threads-unknown": "Review thread resolution could not be read.",
  "todo-review-decision-unknown": "The reviews could not be read.",
  "todo-mergeability-unknown": "Mergeability could not be read.",
  "todo-gaps-one": "1 check could not run; see Checks that could not run.",
  "todo-gaps-many": "{count} checks could not run; see Checks that could not run.",
  "refuse-band": "a `compat.claim-contradicts-analysis` finding is rated above the band of the `compat.*` code finding that refutes it, or has none; send it back to the reviewer",
  "fix-fold": "Fix for each location ({count})",
  "fix-shared": "Fix for each location above: {fix}",
  "behaviour-evidence-tested": "Behaviour evidence: {changes} classified: {verified} verified, {covered} covered by a plan, {inert} inert{judged}, {tested} beside passed unit tests, {reported} reported in a finding, {refuted} refuted, {unverifiable} not verified; {claim_count}: {claims_verified} verified, {claims_refuted} refuted, {claims_unverifiable} not verified.",
  "behaviour-evidence-reported": "Behaviour evidence: {changes} classified: {verified} verified, {covered} covered by a plan, {inert} inert{judged}, {reported} reported in a finding, {refuted} refuted, {unverifiable} not verified; {claim_count}: {claims_verified} verified, {claims_refuted} refuted, {claims_unverifiable} not verified.",
  "compact-validate-all": "`validate` passed in all {count} examples; {planned} were planned.",
  "compact-validate-some": "`validate` passed in {validated} of {count} examples; {planned} were planned.",
  "compact-validate-skipped": "`validate` passed in {validated} of {count} examples and {skipped} were skipped as a version bump only; {planned} were planned.",
  "compact-not-checked": "Not checked: {causes}.",
  "compact-action": "To get a conclusive review: {actions}.",
  "cause-description": "the description past 8000 bytes ({cut} cut)",
  "cause-safety-gate": "{count} of {total} examples not planned (example code is not run with credentials outside an isolated runner; a limit of the review, not a finding)",
  "cause-file-gate": "{count} of {total} examples not planned (they hold files the safety checks refuse, such as state, override or variable files)",
  "cause-no-plan": "no plan was run (no AWS profile named)",
  "action-description": "shorten the description under 8000 bytes",
  "action-safety-gate-one": "plan the 1 skipped example in runner mode, an isolated container",
  "action-safety-gate-many": "plan the {count} skipped examples in runner mode, an isolated container",
  "action-file-gate-one": "remove the refused files from the 1 example",
  "action-file-gate-many": "remove the refused files from the {count} examples",
  "action-no-plan": "name an AWS profile",
  "compact-finding": "- {severity} `{rule_id}` {location} - {summary}",
  "compact-fix": "  - Fix: {fix}",
  "evidence-summary": "Evidence and notes",
  "evidence-not-planned": "- Not planned: {names}.",
  "evidence-not-planned-triggers-inert": "- Not planned: {names} ({reasons}). Every behaviour change is inert, so no plan was needed.",
  "compact-covered-one": "1 of {total} examples was not planned because of the review safety checks; the changed code was planned {where} (see notes).",
  "compact-covered-many": "{count} of {total} examples were not planned because of the review safety checks; the changed code was planned {where} (see notes).",
  "rationale-covered-one": "1 of {total} examples was not planned because of the review safety checks; the changed code was planned {where}, as listed below.",
  "rationale-covered-many": "{count} of {total} examples were not planned because of the review safety checks; the changed code was planned {where}, as listed below.",
  "compact-covered-exception-one": "1 of {total} examples was not planned because of a recorded exception of the plan pass; the changed code was planned {where} (see notes).",
  "compact-covered-exception-many": "{count} of {total} examples were not planned because of a recorded exception of the plan pass; the changed code was planned {where} (see notes).",
  "rationale-covered-exception-one": "1 of {total} examples was not planned because of a recorded exception of the plan pass; the changed code was planned {where}, as listed below.",
  "rationale-covered-exception-many": "{count} of {total} examples were not planned because of a recorded exception of the plan pass; the changed code was planned {where}, as listed below.",
  "compact-covered-design-one": "1 of {total} examples was not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where} (see notes).",
  "compact-covered-design-many": "{count} of {total} examples were not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where} (see notes).",
  "rationale-covered-design-one": "1 of {total} examples was not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where}, as listed below.",
  "rationale-covered-design-many": "{count} of {total} examples were not planned because the review role was denied a data source read there, at head and at base; the changed code was planned {where}, as listed below.",
  "compact-covered-refused-one": "1 of {total} examples was not planned because the plan proxy refuses, by design, a host its data sources read, at head and at base; the changed code was planned {where} (see notes).",
  "compact-covered-refused-many": "{count} of {total} examples were not planned because the plan proxy refuses, by design, a host their data sources read, at head and at base; the changed code was planned {where} (see notes).",
  "rationale-covered-refused-one": "1 of {total} examples was not planned because the plan proxy refuses, by design, a host its data sources read, at head and at base; the changed code was planned {where}, as listed below.",
  "rationale-covered-refused-many": "{count} of {total} examples were not planned because the plan proxy refuses, by design, a host their data sources read, at head and at base; the changed code was planned {where}, as listed below.",
  "compact-covered-mixed-many": "{count} of {total} examples were not planned, for the reasons in the notes; the changed code was planned {where} (see notes).",
  "rationale-covered-mixed-many": "{count} of {total} examples were not planned, for the reasons listed below; the changed code was planned {where}.",
  "evidence-covered": "- Not planned: {dir} ({gate} hit in {path}, same at base {base}).",
  "evidence-covered-downloaded": "- Not planned: {dir} ({gate} hit in a downloaded module; the pull request cannot change it).",
  "evidence-covered-by": "- Covered by: {attribute} planned in {example} as {address} at {head}.",
  "evidence-covered-exception": "- Not planned: {dir} (recorded exception, it needs {exception}, in {path}, same at base {base}).",
  "evidence-covered-design": "- Not planned: {dir} (the review role was denied a data source read, `environment ({reason})`, at head {head} and at base {base}).",
  "evidence-covered-refused": "- Not planned: {dir} (the plan proxy refused a host its data sources read, by design, `environment ({reason})`, at head {head} and at base {base}).",
  "evidence-reported": "Behaviour change at {location} reported: judged in {findings} ({count} differences).",
  "evidence-claims-one": "1 claim verified.",
  "evidence-claims-many": "{count} claims verified.",
  "evidence-predates": "- Predates this change: `{rule_id}` at {location} - {summary}",
  "evidence-more": "+{count}",
  "name-withheld": "name withheld",
  "clamp-closed": "Comment only: this verdict describes a pull request that is no longer open.",
  "reopen-hint": "Maintainer: closed as stale with no review from anyone with write access; reopen to merge.",
  "reopen-hint-date": "Maintainer: closed as stale with no review from anyone with write access; reopen to merge. The author last commented on {date}.",
  "depth-line": "Review depth: {depth}. Reasons: {reasons}.",
  "profile-line": "Profile: `{label}`, profile_tree_sha256 `{tree}`.",
  "depth-out-of-scope": "Out of scope at this depth, so not unknowns: {items}.",
  "depth-more": ", and {count} more",
  "depth-check-A": "Check A",
  "depth-check-B": "Check B",
  "depth-check-D": "Check D",
  "depth-check-G-ladder": "Check G beyond its claim reading",
  "depth-plan-pass": "the plan pass",
  "depth-ladder": "the ladder",
  "depth-provider-facts": "the provider facts",
  "behaviour-changes-one": "1 change",
  "behaviour-changes-many": "{count} changes",
  "behaviour-claims-one": "1 claim",
  "behaviour-claims-many": "{count} claims",
  "tests-passed": "Unit tests of {dir} in the isolated runner: passed {count}; Python changes outside Terraform in that directory marked tested: {changes}.",
  "tests-failed": "Unit tests of {dir} in the isolated runner: failed {count}; changes outside Terraform they refute: {changes}.",
  "own-review-replaced": "Earlier review from this account: {state} on {sha}; this review replaces it.",
  "own-review-stays": "Earlier review from this account: {state} on {sha}; it stays in effect until this account replaces it or it is dismissed.",
  "own-review-kept": "Earlier review from this account: {state} on {sha}; it could not be checked, so this review keeps its block.",
  "earlier-intro": "This account requested changes on `{sha}`. Its blocking findings, judged at this head:",
  "earlier-unchecked": "This account requested changes on `{sha}`, and that review cannot be checked against this head: {reason}.",
  "earlier-reason-missing": "no record of it was kept where it was posted",
  "earlier-reason-edited": "its body was edited after it was posted",
  "earlier-reason-mismatch": "the record kept of it does not match it",
  "earlier-reason-unreadable": "the record kept of it could not be read",
  "earlier-reason-empty": "the record kept of it lists no blocking finding",
  "earlier-reason-broken": "it replaced an earlier block of this account that could not be checked, whose requests were never judged",
  "earlier-resolved": "resolved at {location}",
  "earlier-partly": "partly resolved",
  "earlier-not-resolved": "not resolved",
  "earlier-not-judged": "not judged",
  "earlier-all-resolved": "Every blocking finding of that review is resolved at this head.",
  "earlier-stands": "That request for changes stands until this account replaces it or it is dismissed.",
  "earlier-kept": "That request for changes stands: this review keeps the block, and a later run reads its requests as never judged."
};

def tx($k; $v): texts[$k] | gsub("\\{(?<n>[a-z_]+)\\}"; $v[.n] | tostring);
def tx($k): texts[$k];

# A name from the pull request never ends a review with no comment: one the leak scan would
# match, as it prints, is withheld as a name outside the charset is. The scan stays, and reads
# what prints. $lits and $res are the scan's sets, absent outside a render.
def leak_prone: . as $t
  | any(($ARGS.named.lits // [])[]; .v as $v | $t | index($v) != null)
    or any(($ARGS.named.res // [])[]; .v as $v | $t | test($v));
def printed: if leak_prone then tx("name-withheld") else . end;
# The code span of a name, or the plain words of a withheld one.
def span: "`\(.)`" | printed;

# A location is a code span; under --links (link_base set) a link to the file at the head when
# the path is in the allowed set, and is not the module root `.`, so the URL holds no character the pull request could choose.
def link_base: $ARGS.named.link_base // "";
def loc_span($f): "`" + $f + (if .line == null then "" else ":\(.line)" end) + "`";
def loc_at($f): loc_span($f) as $s
  | (if link_base != "" and $f != "." and ($f | test("^[A-Za-z0-9._/-]+$"))
     then "[" + $s + "](" + link_base + "/" + $f + (if .line == null then "" else "#L\(.line)" end) + ")"
     else $s end) as $l
  # a link can hold what the name alone does not: then the span stands without it
  | if $l | leak_prone then $s | printed else $l end;
# A finding's location that is withheld carries the finding's id, so it can be found.
def named($ids): if . == tx("name-withheld") then "\(.) (\($ids))" else . end;
def loc($p): .id as $id | loc_at(.file | repo_path($p)) | named($id);
def trigger_at($p): {category, location: loc_at(.file | repo_path($p))};

# The rationale states the fact and the rule that fired, in words and by number. Rule 4 names its first unknown in
# this order: triage, the host signals, the unknown findings, then the listed checks.
def rationale($in):
  .rule as $r
  | ($in.findings | map(select(.rule_id != "review.tool-disputed"))) as $f
  | def open($s): ($f | map(select(.severity == $s)) | length) as $n
      | if $n == 1 then tx("rationale-open-one"; {severity: $s, rule: $r})
        else tx("rationale-open-many"; {count: ($n | count_word), severity: $s, rule: $r}) end;
  $in.signals as $g
  # The decided wording says the review is a comment, so it needs the event to be one.
  | (if ($in | decided_only) and $in.event == "COMMENT" then " " + tx("rationale-decided") else "" end) as $dec
  | if $r == 0 then tx("rationale-0")
    elif $r == 1 then open("CRITICAL")
    elif $r == 2 then (if any($f[]; .severity == "HIGH") then open("HIGH") + $dec else tx("rationale-2-refuted") end) elif $r == 6 then open("MEDIUM") + $dec
    elif $r == 3 then
      # The conflict wording says the review is a comment, so it needs the event to be one.
      if ($in | conflict_only) and $in.event == "COMMENT" then tx("rationale-3-conflict")
        + (if ($in | .signals.mergeability = "pass" | ladder).verdict == "not approved" then " " + tx("rationale-3-conflict-unknown") else "" end)
      else
      [("checks", "review-decision", "mergeability") as $s
       | select($g[$s | gsub("-"; "_")] == "fail") | tx("signal-name-" + $s)] as $n
        | tx(if ($n | length) > 1 then "rationale-3-many" else "rationale-3-one" end; {signals: ($n | and_join)})
      end
    elif $r == 4 and $in.binary_yes == true then tx("rationale-4-yes")
    elif $r == 4 then
      tx(if $in.triage then "rationale-4-triage"
         elif $g.checks == "unknown" and $in.jobless != [] then "rationale-4-checks-jobless"
         elif $g.checks == "unknown" then "rationale-4-checks"
         elif $g.threads == "unknown" then "rationale-4-threads"
         elif $g.review_decision == "unknown" then "rationale-4-review-decision"
         elif $g.mergeability == "unknown" then "rationale-4-mergeability"
         elif any($f[]; .rule_id == "review.no-change-identified") then "rationale-4-no-change"
         elif any($f[]; .rule_id == "review.check-not-run") then "rationale-4-check-not-run"
         elif any($f[]; .rule_id == "review.verification-incomplete") then "rationale-4-verification-incomplete"
         elif $in.unregistered != [] then "rationale-4-unregistered"
         elif $in.skipped > 0 then "rationale-4-skipped"
         else "rationale-4-listed" end)
    # Rule 7 with no LOW finding: covered skips alone keep the verdict off rule 8.
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.covered > 0 then tx("rationale-7-covered")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.undemonstrated > 0 then tx("rationale-7-undemonstrated")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.added > 0 then tx("rationale-7-added")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.identical > 0 and $in.nonhcl_cap then tx("rationale-7-identical-nonhcl")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.identical > 0 then tx("rationale-7-identical")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.nonhcl_cap then tx("rationale-7-nonhcl")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) and $in.example_floors > 0 then tx("rationale-7-example-floor")
    elif $r == 7 and (any($f[]; .severity == "LOW") | not) then tx("rationale-7-jobless")
    else tx("rationale-\($r)") end;

# --- Grouping Findings. One severity's findings, in the reviewer's order -> groups by rule_id,
# each with entries of findings whose summary and suggested_fix are identical.

def groups:
  reduce .[] as $f ([];
    (pos(.rule == $f.rule_id)) as $i
    | if $i == null then . + [{rule: $f.rule_id, items: [$f]}] else .[$i].items += [$f] end)
  | map(.entries = (reduce .items[] as $f ([];
      (pos(.[0].summary == $f.summary and .[0].suggested_fix == $f.suggested_fix)) as $i
      | if $i == null then . + [[$f]] else .[$i] += [$f] end)));

def locs($p): map(loc($p)) | join(", ");

# A group of 3 or more entries moves its Fix lines into one block under it, unless a field
# could open or close an HTML block or break a line.
def folds($p): (.entries | length) >= 3
  and all(.items[]; all(.summary, .suggested_fix, loc($p); test("</?details|\n"; "i") | not));

# Grouping rule 8: several entries whose suggested_fix is one text, byte for byte, print it once.
def shared_fix: (.entries | length) >= 2 and ([.entries[][0].suggested_fix] | unique | length) == 1;
def shared_fix_line: tx("fix-shared"; {fix: (.entries[0][0].suggested_fix | prose)});

def full_group($p):
  (.items | length) as $n
  | if $n == 1 or (.entries | length) == 1 then
      .entries[0] as $e
      | "- `\(.rule)`\(if $n == 1 then "" else " (\($n))" end) - \($e | locs($p)) - \($e[0].summary | prose)\n"
        + "  - Fix: \($e[0].suggested_fix | prose)"
    elif shared_fix then
      "- `\(.rule)` (\($n)):"
      + ([.entries[] | "\n  - \(locs($p)) - \(.[0].summary | prose)"] | join(""))
      + "\n  - \(shared_fix_line)"
    elif folds($p) then
      "- `\(.rule)` (\($n)):"
      + ([.entries[] | "\n  - \(locs($p)) - \(.[0].summary | prose)"] | join(""))
      + "\n\n<details><summary>\(tx("fix-fold"; {count: $n}))</summary>\n\n"
      + ([.entries[] | "- \(locs($p)) - Fix: \(.[0].suggested_fix | prose)"] | join("\n"))
      + "\n\n</details>"
    else
      "- `\(.rule)` (\($n)):"
      + ([.entries[] | "\n  - \(locs($p)) - \(.[0].summary | prose)\n    - Fix: \(.[0].suggested_fix | prose)"] | join(""))
    end;

def collapsed_group($p):
  "<details><summary><code>\(.rule)</code> (\(.items | length))</summary>\n\n"
  + (if shared_fix then [.entries[] | "- \(locs($p)) - \(.[0].summary | prose)"] + ["- " + shared_fix_line]
     else [.entries[] | "- \(locs($p)) - \(.[0].summary | prose)\n  - Fix: \(.[0].suggested_fix | prose)"] end | join("\n"))
  + "\n\n</details>";

# Consecutive groups in full form one list; a collapsed block, and a group whose Fix block
# ends it, stand apart from what follows by a blank line.
def join_blocks:
  reduce .[] as $b ({s: null, k: null};
    if .s == null then {s: $b.t, k: $b.k}
    else {s: (.s + (if .k == "full" and ($b.k | IN("full", "fold")) then "\n" else "\n\n" end) + $b.t), k: $b.k} end)
  | .s;

def full_block($p): {k: (if folds($p) and (shared_fix | not) then "fold" else "full" end), t: full_group($p)};

# --- Collapsing Findings. $rule is the ladder rule, $limit the threshold (10).

def findings_md($rule; $limit; $p):
  map(select(.rule_id != "review.tool-disputed")) as $f
  | map(select(.rule_id == "review.tool-disputed")) as $d
  | (($f | length) > $limit) as $fold
  | ([sev_order[] as $s | select(any($f[]; .severity == $s)) | $s][0]) as $top
  | [ sev_order[] as $s
      | ($f | map(select(.severity == $s))) as $in
      | select($in != [])
      | "**\($s)**\n\n" + ($in | groups | map(
          (if ($fold | not) or $s == "CRITICAL" or $s == "HIGH" then "full"
           elif .rule == "review.check-not-run" then (if $rule == 4 then "full" else "collapsed" end)
           elif $s == $top then "full" else "collapsed" end) as $k
          | if $k == "full" then full_block($p) else {k: $k, t: collapsed_group($p)} end)
        | join_blocks) ]
  + (if $d == [] then [] else ["**Disputed tool findings**\n\n" + ($d | groups | map(full_block($p)) | join_blocks)] end)
  | join("\n\n");

# --- What to do (comment-format.md, What to Do). Built from the verdict, the host signals, the
# thread count and each finding's severity, rule_id, count and location; never from a summary or
# a fix, except that a fix is searched for the fixed phrase of item e.

def stale_live: # a "Generated content made stale:" whose rest does not start " none." / " none," / " none"
  "Generated content made stale:" as $m | split($m) as $s
  | any(range(1; $s | length); $s[.:] | join($m) | test("^ none(\\.|,|\\z)") | not);

def loc_list($p): # the first eight locations, then the count of the rest
  # two findings at one place name it once: places are told apart before they are printed,
  # since two withheld ones print alike
  (reduce .[] as $f ([];
     (pos(.[0].file == $f.file and .[0].line == $f.line)) as $i
     | if $i == null then . + [[$f]] else .[$i] += [$f] end)
   | map((map(.id) | join(", ")) as $ids | .[0] | loc_at(.file | repo_path($p)) | named($ids))) as $l
  | ($l[:8] | join(", ")) + (if ($l | length) > 8 then tx("todo-more"; {count: (($l | length) - 8)}) else "" end);

# $gaps: the section 5 entries less the thread resolution one, which has its own item.
# The optional items and the gaps line are quiet: a rule 4 list of quiet items alone does not render.
# A job-less run's workflow file, in a code span, or (unnamed) when the host had none in its grammar.
def workflow_name: if .workflow == null then "(unnamed)" else "`\(.workflow)`" | printed end;

def todo_items($l; $rule; $p; $gaps):
  # A finding the owner decided is no item: nobody is asked for it again (verdict.md, Owner Decisions).
  ($l.findings | map(select(.rule_id != "review.tool-disputed" and (.id | IN($l.decided_ids[]) | not)))) as $f
  | $l.signals as $g
  | def compat_item: (.rule | startswith("compat.")) and .rule != "compat.claim-contradicts-analysis" and (all(.items[]; .file == ".") | not);
  def grp($k): (.items | length) as $n
      | tx($k + (if $n == 1 then "-one" else "-many" end); {rule_id: .rule, count: $n, locations: ([.entries[][]] | loc_list($p))});
  # review.* groups are no item: the author cannot act on them. Rule 4 counts them as gaps.
  [sev_order[] as $s | $f | map(select(.severity == $s)) | groups[] | select(.rule | startswith("review.") | not)
   | . + {sev: $s}] as $gs
  | ($gaps + ($f | map(select(.rule_id | startswith("review."))) | length)) as $gaps
  | ([ ("checks", "mergeability", "review-decision") as $s
       | select($g[$s | gsub("-"; "_")] == "fail") | {box: true, t: tx(if $s == "mergeability" and ($l | conflict_only) then "todo-rebase" else "todo-" + $s end)} ]
     + ($l.jobless | if . == [] then [] else
          [{box: true, jobless: true, t: tx(if length == 1 then "todo-checks-jobless-one" else "todo-checks-jobless-many" end;
             {workflows: (map(workflow_name) | join(", "))})}] end)
     + (if $l.unresolved == 1 then [{box: true, t: tx("todo-threads-one")}]
        elif $l.unresolved > 1 then [{box: true, t: tx("todo-threads-many"; {count: $l.unresolved})}] else [] end)
     + [ $gs[] | select(.sev != "LOW")
         | if $rule == 0 and compat_item then {box: false, t: grp("todo-compat")}
           elif all(.items[]; .file == ".") then {box: true, t: grp("todo-fix-root")} # no place to apply it at
           else {box: true, t: grp("todo-fix")} end ]
     + [ $l.refuted_todo[] | {box: true, t: tx("todo-refuted"; trigger_at($p))} ]) as $abc
  | ($abc
     + [ $gs[] | select(.sev == "LOW") | {box: false, quiet: true, t: grp("todo-optional")} ]
     # The Fix of a decided finding is not shown and nobody is asked for it, so it brings no generated-content item.
     + (if any($l.findings[] | select(.id | IN($l.decided_ids[]) | not); .suggested_fix | stale_live) then [{box: any($abc[]; .box), t: tx("todo-generated")}] else [] end)
     + (if $rule != 4 then [] else
          [ (select($l.triage) | "todo-triage"),
            (select($g.checks == "unknown" and $l.jobless == []) | "todo-checks-unknown"),
            (select($g.threads == "unknown") | "todo-threads-unknown"),
            (select($g.review_decision == "unknown") | "todo-review-decision-unknown"),
            (select($g.mergeability == "unknown") | "todo-mergeability-unknown")
          | {box: false, t: tx(.)} ]
          + (if $gaps == 1 then [{box: false, quiet: true, t: tx("todo-gaps-one")}]
             elif $gaps > 1 then [{box: false, quiet: true, t: tx("todo-gaps-many"; {count: $gaps})}] else [] end)
        end));

# $closed: the pull request is closed and not merged, so the block lead says what applies on a reopen.
# $decided: decided findings alone block and the review is a comment, so nothing is asked for.
def todo_md($rule; $items; $closed; $decided):
  tx(if $decided then "todo-lead-decided" elif $rule == 0 then "todo-lead-0" elif $rule == 4 then "todo-lead-4"
       elif $rule == 7 and any($items[]; .jobless) then "todo-lead-7-jobless" elif $rule == 7 then "todo-lead-7"
       elif $closed then "todo-lead-closed" else "todo-lead-block" end)
    + (if $items == [] then "" else "\n\n" + ($items | map((if .box then "- [ ] " else "- " end) + .t) | join("\n")) end);

# findings.json: the order the body shows them, the seven fields, the path repository-relative.
def ordered:
  (map(select(.rule_id != "review.tool-disputed")) as $f
   | [sev_order[] as $s | $f | map(select(.severity == $s)) | groups[] | .entries[][]])
  + [map(select(.rule_id == "review.tool-disputed")) | groups[] | .entries[][]];
def seven($p): map({id, rule_id, severity, file: (.file | repo_path($p)), line, summary, suggested_fix});
def body_order($p): ordered | seven($p);

# --- Sections 5 to 8, from host.json (host-pass.md, Host Facts), the checks file and the run file.

# The distinct witnesses of the covered skips, {attribute, example, address}, in first-seen order.
def witnesses($cs): reduce ($cs[].witnesses[] | {attribute, example, address}) as $w ([]; if any(.[]; . == $w) then . else . + [$w] end);

# The covered skips under the key prefix of the tier: one line per skipped example, its gate hit
# measured at the base or in a downloaded module, then one line per distinct witness. Every name
# the pull request controls is in a code span when allowlisted, else withheld.
def nm(ok): if ok then "`\(.)`" | printed else tx("name-withheld") end;
# The depth lines (depth.md, Comment lines): the depth and its reasons, then the checks and the
# examples out of scope, the first 20 and a count of the rest; example names as covered names.
def depth_lines($run):
  if $run | has("depth") | not then [] else $run.depth as $d
  | [tx("depth-line"; {depth: $d.depth, reasons: ($d.reasons | map("`\(.)`") | join(", "))})]
    + (([$d.checks_out_of_scope[] | tx("depth-check-" + .)] + (if $d.depth == "light" then [tx("depth-plan-pass"), tx("depth-ladder"), tx("depth-provider-facts")] else [] end)
        + [$d.examples_out_of_scope[] | nm(allowed)]) as $i
       | if $i == [] then [] else
           [tx("depth-out-of-scope"; {items: (($i[:20] | join(", "))
              + (if ($i | length) > 20 then tx("depth-more"; {count: (($i | length) - 20)}) else "" end))})] end)
  end;

def profile_lines($run): if $run | has("profile") then [tx("profile-line"; $run.profile)] else [] end;

# Rule 4 per depth (verdict.md): an example out of scope by the run's depth is no verification gap
# and no example not planned, and at light the plan pass is out of scope, so no example is
# unplanned; the depth lines list them instead. A plan step recorded as not run stays, whatever
# the scope: it fails closed.
def scoped_run: if has("depth") | not then . else .depth.examples_out_of_scope as $o
  | .verify_gaps |= map(select(.dir | IN($o[]) | not))
  | .coverage.unplanned |= map(select((.dir | IN($o[]) | not) or (.reason | IN(plan_not_run_reasons[]))))
  | if .depth.depth == "light" then .coverage.unplanned |= map(select(.reason | IN(plan_not_run_reasons[]))) else . end
  | if .coverage.unplanned == [] then .coverage.class = "complete" else . end end;

# The files over the review budget: the count, then one line per top-level directory under the
# module root with its count, the module root's own files first and the files outside it last, at
# most 20 directories unless every file can be named, the files of the rest counted. Under each
# directory its named files, in a code span when every character is allowlisted, else withheld, and
# the count of the rest: the 100 names go round the directories, so each shows its first files.
def skipped_lines($run; $p): ($run.skipped_files // []) as $s
  | if $s == [] then [] else
      ($s | map({f: ., g: (if $p != "" and (startswith($p + "/") | not) then [2, null]
                           else (if $p == "" then . else .[($p | length) + 1:] end) as $r
                             | if $r | contains("/") then [1, ($r | split("/")[0])] else [0, null] end end)})
         | group_by(.g)) as $groups
      # The files outside the module root always have their own line, after the directories shown.
      | ([$groups[] | select(.[0].g[0] != 2)]) as $inner
      | (if ($s | length) <= 100 then $inner else $inner[:20] end) as $kept
      | ($kept + [$groups[] | select(.[0].g[0] == 2)]) as $shown
      | ([$shown | to_entries[] | .key as $gi | .value | to_entries[] | {gi: $gi, i: .key, f: .value.f}]
         | sort_by(.i, .gi) | .[:100]) as $named
      | [$shown | to_entries[] | .key as $gi | .value as $m
         | [tx(if ($m | length) == 1 then "skipped-group-one" else "skipped-group-many" end;
              {dir: ({"0": tx("skipped-root"), "2": tx("skipped-outside")}[$m[0].g[0] | tostring] // ($m[0].g[1] + "/" | nm(allowed))),
               count: ($m | length)}),
           ([$named[] | select(.gi == $gi) | .f] as $ns
            | ($ns[] | tx("skipped-name"; {path: nm(allowed)})),
              (($m | length) - ($ns | length) | select(. > 0) | tx("skipped-more"; {count: .})))]] as $lines
      | [tx(if ($s | length) == 1 then "skipped-files-one" else "skipped-files-many" end; {count: ($s | length)})]
      + ($lines[:($kept | length)] | add // [])
      + ($inner[($kept | length):] | map(length) | add // 0 | if . > 0 then [tx("skipped-groups-more"; {count: .})] else [] end)
      + ($lines[($kept | length):] | add // []) end;

def covered_lines($key; $cov; $run):
  [ ($cov[] as $c
     | tx($key + (if $c.downloaded then "-downloaded" else $c | covered_kind end);
         {dir: ($c.dir | nm(allowed)), gate: $c.gate, path: (($c.path // "") | nm(allowed)), base: $run.coverage.skip_base_sha[:7], head: $run.coverage.skip_head_sha[:7], reason: $c.reason,
          exception: ({"role": "a role in another account", "docker": "a Docker daemon"}[$c.gate] // "")})),
    (witnesses($cov)[]
     | tx($key + "-by"; {attribute: (.attribute | span), example: (.example | nm(allowed)),
         address: (.address | nm(test("^[A-Za-z0-9_.-]{1,300}$"))), head: $run.coverage.skip_head_sha[:7]})) ];

# The examples not planned, which both tiers count, and the covered sentence of a tier: $k is
# compact-covered or rationale-covered. {where} names the one witness example when there is
# exactly one and it is allowlisted.
def not_planned($run): [$run.coverage.unplanned[] | select(.reason != "no example directory") | .dir];
def covered_sentence($k; $run; $cov): (not_planned($run) | length) as $n
  | ([witnesses($cov)[].example] | unique) as $e
  # one sentence per kind of skip: gate skips, recorded exceptions or design skips; several kinds, the mixed one
  | ([$cov[] | covered_kind] | unique) as $kinds
  | tx($k + (if ($kinds | length) > 1 then "-mixed" else $kinds[0] end)
       + (if $n == 1 then "-one" else "-many" end); {count: $n, total: $run.examples.count,
      where: (if ($e | length) == 1 and ($e[0] | allowed) and ("`\($e[0])`" | leak_prone | not) then "in `\($e[0])`" else "in other examples" end)});

def gap_lines($h; $run; $b; $p; $cov):
  # Several prose-truncated entries, one per cut item class, render one line; each still counts.
  [ ($h.could_not_run | pos(.kind == "prose-truncated")) as $first
    | $h.could_not_run | to_entries[] | select(.value.kind != "prose-truncated" or .key == $first) | .value
    | tx(.kind; {path: ((.path // "") | repo_path($p) | span), count: (.count // 0)}) ]
  + [ $run.verify_gaps[:100][]
      | tx("verification"; {dir: (.dir | span), reason: (if .reason == "init failed" then "`init` failed" else .reason end)}) ]
  + ($run.verify_gaps | length - 100 | if . > 0 then [tx("verification-more"; {count: .})] else [] end)
  + (if $run.coverage.inert and ($run | plan_not_run_gap) == 0 and any($run.coverage.unplanned[]; .reason != "no example directory") then [tx(if $run.coverage.by_triggers then "unplanned-triggers-inert" else "unplanned-inert" end)] else [] end)
  # Covered skips, information and no gap, take the place of the reason clauses.
  + (if $cov != [] then covered_lines("unplanned-covered"; $cov; $run) else
  # One clause per reason, in the reason list's order, with its full count; under it the names of
  # the first 100 examples overall.
     ($run.coverage.unplanned[:100] as $shown
      | [ unplanned_reasons[] as $r | [$run.coverage.unplanned[] | select(.reason == $r)] as $all | select($all != [])
          | if $r == "no example directory" then (if $run.coverage.by_triggers then empty else tx("unplanned-no-examples") end)
            else ([tx(if ($all | length) == 1 then "unplanned-group-one" else "unplanned-group-many" end; {count: ($all | length), reason: $r})]
                  + [$shown[] | select(.reason == $r) | tx("unplanned-name"; {dir: (.dir | span)})] | join("\n")) end ])
     + ($run.coverage.unplanned | length - 100 | if . > 0 then [tx("unplanned-more"; {count: .})] else [] end) end)
  # Every selected example ran validate at the head and none passed: the trigger lines say so. A
  # verification gap other than a merge base re-run, or a version bump skip, means validate did not
  # run there, so no clause.
  + ((($run.examples // {count: 0} | .count > 0 and .validated == 0 and .skipped == 0)
      and all($run.verify_gaps[]; .reason | startswith("merge base "))) as $invalid
  | (if $invalid then "-invalid" else "" end) as $why
  | $b | if . == null then []
     elif .status == "not-run" then [tx("behaviour-not-run"; {reason})]
     else [ ([.triggers[] | select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not))]
             | if length <= 5 then .[] | if $why == "" and .limit != null
                 then tx("behaviour-trigger-limit"; trigger_at($p) + {limit: tx("limit-" + .limit)})
                 else tx("behaviour-trigger" + $why; trigger_at($p)) end
               # More than five: one line counting them per category; the locations are noise.
               else tx("behaviour-trigger-groups" + $why; {count: length, categories: (group_by(.category)
                      | sort_by(-length, .[0].category) | map("\(length) \(.[0].category)") | join(", "))}) end),
            (.capped | select(. > 0) | tx(if . == 1 then "behaviour-capped-one" else "behaviour-capped" end; {count: .})),
            (.claims[] | select(.state == "unverifiable") | tx("behaviour-claim"; {claim_id})) ] end);

# Names the pull request controls render allowlisted, sorted, at most
# three and the count of the rest; a name outside the charset is withheld and still counts.
def name_list: sort | (.[:3] | map(if allowed then "`\(.)`" | printed else tx("name-withheld") end))
  + (if length > 3 then [tx("evidence-more"; {count: (length - 3)})] else [] end) | join(", ");

# The one evidence line under the rationale, when the behaviour step ran and a trigger or claim
# is refuted or not verified; a run where all passed or were reported has none.
def evidence_lines($b; $p):
  if $b == null or $b.status != "ran"
     or ($b.capped == 0 and all($b.triggers[]; .state | IN("verified", "covered", "inert", "reported"))
         and all($b.claims[]; .state == "verified")) then []
  else
    def n($xs; $s): [$xs[] | select(.state == $s)] | length;
    [tx(if n($b.triggers; "tested") > 0 then "behaviour-evidence-tested"
        elif n($b.triggers; "reported") > 0 then "behaviour-evidence-reported" else "behaviour-evidence" end;
       def one_many($k; $n): tx($k + (if $n == 1 then "-one" else "-many" end); {count: $n});
       {changes: one_many("behaviour-changes"; $b.triggers | length),
       claim_count: one_many("behaviour-claims"; $b.claims | length), reported: n($b.triggers; "reported"),
       tested: n($b.triggers; "tested"),
       judged: ($b | example_floor_count | if . == 0 then "" else ", " + one_many("behaviour-example-judged"; .) end),
       verified: n($b.triggers; "verified"), covered: n($b.triggers; "covered"), inert: n($b.triggers; "inert"),
       refuted: n($b.triggers; "refuted"), unverifiable: (n($b.triggers; "unverifiable") - ($b | example_floor_count)),
       claims_verified: n($b.claims; "verified"),
       claims_refuted: n($b.claims; "refuted"), claims_unverifiable: n($b.claims; "unverifiable")})
     # The changes over the classifier cap, reported once beside the classified ones.
     + (if $b.capped > 0 then " " + tx(if $b.capped == 1 then "behaviour-evidence-capped-one" else "behaviour-evidence-capped" end; {count: $b.capped}) else "" end)]
    # A change outside Terraform that a check run or a test run cleared: neither names a file it ran.
    + ([$b.triggers[] | select(ci_gated or .state == "tested") | .file | repo_path($p)] | unique
       | if . == [] then [] else [tx("behaviour-untested"; {files: name_list})] end)
    + ([$b.triggers[] | select(.floor == true)] | length | if . > 0 then [tx("behaviour-floor-judged"; {count: .})] else [] end)
    + ([$b.triggers[] | select(demo_ok)] | length | if . > 0 then [tx("behaviour-undemonstrated"; {count: .})] else [] end)
    + ([$b.triggers[] | select(same_ok)] | length | if . > 0 then [tx("behaviour-identical"; {count: .})] else [] end)
    + (if any($b.triggers[]; .floor_move == "raised") then
         if any($b.triggers[]; same_ok) then [tx("behaviour-equal-floor")]
         elif any($b.triggers[]; demo_ok) then [tx("behaviour-unexercised-floor")]
         else [] end
       else [] end)
  end;

# The test pass's line under the evidence line, when it marked a trigger tested or refuted.
def tests_lines($t; $b; $p):
  if $t == null or $b == null or $b.status != "ran" then [] else
    ($t.result | split(" ")) as [$word, $count]
    | ([$b.triggers[] | select(in_tested_dir($t) and .state == (if $word == "passed" then "tested" else "refuted" end))] | length) as $k
    | if $k == 0 or ($word | IN("passed", "failed") | not) then []
      else [tx("tests-" + $word; {dir: ($t.dir | repo_path($p) | nm(allowed)), count: $count, changes: $k})] end end;

# A merged or closed pull request has no mergeability: host.json says not-applicable, which is no
# unknown. On an open pull request the word proves nothing, so it reads as unknown.
def is_closed($h): $h.state.state == "closed" or $h.state.merged;
# A closed, unmerged pull request the host saw closed as stale with no review from anyone with
# write access (host-pass.md, Host Facts): one maintainer line, the date only in its grammar.
def reopen_line($h):
  if ($h | has("reopen")) | not then []
  elif $h.reopen.last_author_comment == null then [tx("reopen-hint")]
  else [tx("reopen-hint-date"; {date: $h.reopen.last_author_comment})] end;
# The Checks signal the ladder reads: the checks file's, or jobless when render-comment.sh found
# its only unknown to be workflows that ended action_required or failure without starting a job,
# every read complete (verdict.md, Host Signals). Any other unknown stays unknown.
def checks_signal($c): if $c.jobless_only == true and $c.signal == "unknown" then "jobless" else $c.signal end;
def signals_of($h): $h.signals
  | if .mergeability == "not-applicable" and (is_closed($h) | not) then .mergeability = "unknown" else . end;

# A location in the comment's charset, else withheld.
def safe_loc($p): (.file | repo_path($p)) as $f
  | if $f | allowed then loc_at($f) else tx("name-withheld") end;
# The posting login's earlier review that is still in effect, named by its state and commit, and
# whether the proposed event replaces it: a COMMENT never does.
# A fresh block over our block whose record did not check out keeps that block (verdict.md, Our
# Earlier Block): its requests were never judged, so neither section says this review replaces it.
def earlier_kept($e; $event): $event == "REQUEST_CHANGES" and $e != null and $e.record != "ok";
def own_lines($h; $event; $e):
  if ($h.own_review // {}).state | IN("CHANGES_REQUESTED", "APPROVED") then
    [tx(if $event == "COMMENT" then "own-review-stays" elif earlier_kept($e; $event) then "own-review-kept" else "own-review-replaced" end;
        {state: ({"CHANGES_REQUESTED": "changes requested", "APPROVED": "approved"}[$h.own_review.state]),
         sha: $h.own_review.commit_id[:7]})]
  else [] end;

def state_lines($h; $c; $event; $e):
  own_lines($h; $event; $e) +
  ((signals_of($h) + {checks: checks_signal($c)}) as $g
  | (if any($g[]; . == "fail" or . == "unknown" or . == "not-applicable" or . == "jobless") then
      # A job-less run makes the signal unknown; the phrase says so, as the job-less lines below detail it.
      [ [tx("checks-" + $g.checks + (if $g.checks == "unknown" and $c.accepted and ($c.jobless // []) != [] then "-jobless" else "" end)),
         tx("mergeability-" + $g.mergeability),
         tx("review-decision-" + $g.review_decision),
         (if $g.threads == "unknown" then tx("threads-unknown")
          elif $h.unresolved_threads != [] then tx("threads-unresolved"; {count: ($h.unresolved_threads | length)})
          else tx("threads-pass") end)] | join(" ") ]
    else [] end)
  + (if $h.related.status == "ok" then
       [$h.related.open_unlinked[] | "Open issue \(.) is not set to close on merge. Add `Closes \(.)` to the description."]
       | if . != [] and $h.related.sidebar_not_read then . + ["Sidebar links not read."] else . end
     elif $h.related.status == "too-many" then ["Related issues exceed 10, so closing keywords were not checked."]
     elif $h.related.status == "failed" then ["Related issues could not be read, so closing keywords were not checked."]
     else [] end)
  + (if $c.accepted | not then ["Checks: the host's check runs file was rejected."]
     else
       (if $c.own_check_dropped > 0 then ["Checks: the host's own check `\($c.own_check)` excluded."] else [] end)
       + (if $c.own_jobs_dropped > 0 then ["Checks: the jobs of the host's own workflow runs excluded."] else [] end)
       + (if $c.own_jobs_unreadable then ["Checks: the host's own jobs could not be read."] else [] end)
       + [($c.jobless // [])[] | "Checks: workflow \(workflow_name) ended `\(.conclusion)` without starting a job, so its tests never ran and say nothing about this change."]
     end));

# The Earlier review section, only over the posting login's own block: its record's blocking
# findings with the reviewer's judgment at the head, or why the review could not be checked, and
# under a COMMENT, which never replaces it, the line that the block stands. Names render only in the comment's charset.
def earlier_lines($h; $e; $event; $p):
  if $e == null then [] else
    ($h.own_review.commit_id[:7]) as $sha
    | (if $e.record == "ok" then
         [tx("earlier-intro"; {sha: $sha}),
          ("| Earlier finding | Severity | Location | At this head |\n|---|---|---|---|\n"
           # A carried id holds an @, which the at-mention step would wrap: it renders as one code span.
           + ([$e.items[] | "| \(if .id | test("@") then "`\(.id)`" else .id end) `\(.rule_id)` | \(.severity) | \(safe_loc($p)) | "
               + (if .judgment == "resolved" then tx("earlier-resolved"; {location: (.at | safe_loc($p))})
                  else tx("earlier-" + .judgment) end) + " |"] | join("\n")))]
         + (if earlier_cleared($e) then [tx("earlier-all-resolved")] else [] end)
       else [tx("earlier-unchecked"; {sha: $sha, reason: tx("earlier-reason-" + $e.record)})] end)
    + (if $event == "COMMENT" then [tx("earlier-stands")] elif earlier_kept($e; $event) then [tx("earlier-kept")] else [] end)
  end;

# A thread's path comes from the host already repository-relative (GitHub's own path), so only
# the finding's path takes the prefix.
def thread_lines($h; $f; $p):
  [ $h.unresolved_threads[] as $t
    | tx(if any($f[]; (.file | repo_path($p)) == $t.path and .line == $t.line)
         then "thread-match" else "thread-no-match" end;
         {location: ($t | loc_at($t.path))}) ];

def omission_keys: ["over-size", "over-budget", "over-quota", "minimized-excluded", "bot-over-size",
  "bot-over-budget", "bot-over-quota", "bot-minimized-excluded"];

def conversation_lines($cv; $n):
  def counted($keys): [$keys[] as $k | select($cv.counts[$k] != null) | "\($k):\($cv.counts[$k])"];
  counted(omission_keys | map(select(startswith("bot-") | not))) as $own
  | counted(omission_keys | map(select(startswith("bot-")))) as $bot
  | ($cv.notes + [("instruction-like-text-from-others", "conversation-claims-unread") as $k
                  | select($n[$k] >= 1) | "\($k):\($n[$k])"]) as $notes
  | (if $cv.omitted != null then ["Conversation and bot comments not considered: \($cv.omitted)."]
     else
       (if $cv.considered > 0 or $own != [] or $notes != [] then
          ["Conversation comments considered: \($cv.considered)."
           + (if $own == [] then "" else " Not considered: \($own | join(", "))." end)
           + (if $notes == [] then "" else " Notes: \($notes | join(", "))." end)]
        else [] end)
       + (if $cv.bot_considered > 0 or $bot != [] then
            ["Bot comments considered: \($cv.bot_considered)."
             + (if $bot == [] then "" else " Not considered: \($bot | join(", "))." end)]
          else [] end)
     end)
  + (if $n["review.quoted-claim-unverifiable"] >= 1 then
       ["Claims quoted from the discussion and not confirmed from the code: \($n["review.quoted-claim-unverifiable"])."]
     else [] end)
  + (if $n == null then ["Counts: not reported by the review run."] else [] end);

def section($title; $lines; $sep): if $lines == [] then [] else ["### \($title)\n\n" + ($lines | join($sep))] end;

# --- At-mentions. Within a line, code spans pair backtick strings of equal length (CommonMark);
# an opener with no closer is literal. A span that crosses a line is not seen, which only wraps
# more. A backtick after an odd number of backslashes opens no span: the text escapes it (prose).
# Every at-mention outside a span is wrapped in a code span.

def spans:
  . as $s
  | [match("`+"; "g") | {o: .offset, l: .length}] as $r
  | def walk($i):
      if $i >= ($r | length) then []
      else ($s[:$r[$i].o] | (match("\\\\+\\z") | .length) // 0 | . % 2) as $esc
        | ([range($i + 1; $r | length) | select($r[.].l == $r[$i].l - $esc)][0]) as $j
        | if $j == null then walk($i + 1) else [[$r[$i].o + $esc, $r[$j].o + $r[$j].l]] + walk($j + 1) end
      end;
    walk(0);

def outside_parts: # line -> [{out, code}] alternating text outside spans and the span after it
  . as $s
  | ([0] + (spans | map(.[0], .[1])) + [$s | length]) as $b
  | [range(0; $b | length; 2) as $k
     | {out: $s[$b[$k]:$b[$k + 1]],
        code: (if $k + 2 < ($b | length) then $s[$b[$k + 1]:$b[$k + 2]] else "" end)}];

def wrap_mentions:
  split("\n") | map(outside_parts | map((.out | gsub("(?<m>" + mention_re + ")"; "`\(.m)`")) + .code) | join(""))
  | join("\n");

def bare_mention: split("\n") | any(.[]; outside_parts | any(.[]; .out | test(mention_re)));

# --- Leak Scan. Parts are scanned in order, so a match names where the text came from.

def leak_hit($parts; $lits; $res):
  first(($parts[] as $p
         | (($lits[] | select(.v as $v | $p.text | index($v) != null)),
            ($res[] | select(.v as $v | $p.text | test($v))))
         | {pattern: .name, src: $p.src}), null);

# --- Tiers (comment-format.md, Tiers). COMPACT only when every condition holds; else STANDARD.

# The reason classes a COMPACT body admits for an example not planned. Runner mode relaxes the
# code-execution gates G1 to G3 (plan-pass.md), never G0.
def plan_class: {"plan gate G0": "file-gate", "plan gate G1": "safety-gate", "plan gate G2": "safety-gate",
  "plan gate G3": "safety-gate", "no AWS profile named": "no-plan"}[.];

# A tool-source LOW finding whose rule fired on the base with the same subject: COMPACT moves it
# to the details block, uncounted.
def routed: .source == "tool" and .severity == "LOW" and .predates_change == true;

# The rule 4 causes, in the cause table's order: {admitted: [{key, ...}], other: true when any
# cause outside the table is present}.
def causes($l; $h; $run; $b):
  (if $run.coverage.inert or $l.covered > 0 then [] else $run.coverage.unplanned end) as $u
  | ([$h.could_not_run[] | select(.kind == "prose-truncated" and .item == "body")][0]) as $cut
  | {admitted: ((if $cut != null then [{key: "description", cut: $cut.omitted}] else [] end)
       + [("safety-gate", "file-gate", "no-plan") as $k | [$u[] | select(.reason | plan_class == $k)] as $m
          | select($m != []) | {key: $k, count: ($m | length), total: ($run.examples.count // 0)}]),
     other: ($l.triage or any($l.signals[]; . == "unknown") or $l.unresolved > 0
       or any($l.findings[]; .rule_id | startswith("review.") and . != "review.tool-disputed")
       or any($h.could_not_run[]; .kind != "prose-truncated" or .item != "body")
       or $run.verify_gaps != [] or any($u[]; (.reason | plan_class) == null)
       # A gate hit is advice only after a laptop-mode plan pass: runner mode refuses what is left.
       or ($run.plan_mode != "laptop" and any($u[]; .reason | plan_class | IN("safety-gate", "file-gate")))
       or ($b | behaviour_gaps) > 0 or $l.unregistered_all != [] or $l.skipped > 0 or ($run | plan_not_run_gap) > 0)};

def compact_ok($l; $v; $c; $run; $b):
  ($l.findings | map(select(routed | not))) as $counted
  | ($v.rule | IN(4, 7, 8)) and $l.signals.checks != "jobless" and ($l.own_block | not) and $l.decided_ids == []
  and $l.added == 0
  and (any($l.findings[]; .severity | IN("CRITICAL", "HIGH", "MEDIUM")) | not)
  and ($counted | length) <= 3
  and (any($l.findings[]; .rule_id == "review.tool-disputed") | not)
  and $b != null and $b.status == "ran"
  and all($b.triggers[]; (.state | IN("verified", "covered", "inert", "reported")) and (any(.category, (.also_categories // [])[]; . == "provider-version-floor-change") | not))
  and all($counted | groups[]; (.items | length) < 3)
  and ($c.other | not) and ($v.rule != 4 or $c.admitted != [])
  and ($run | has("examples"));

# Over a COMPACT cap the body falls back to STANDARD and the script prints why; nothing is cut.
# Every offender, in input order, with its length and its limit, in one message.
# A needs decision: fix keeps its length target, 600, which is also its STANDARD cap.
def compact_refusal($in):
  [ ($in.assessment | length | select(. > 350) | "the assessment is \(.) characters, limit 350"),
    ($in.assessment | select(test("\n\n")) | "the assessment is more than one paragraph, limit one"),
    ($in.findings[] | .id as $id
      | (.summary | length | select(. > 200) | "finding \($id) summary is \(.) characters, limit 200"),
        (.suggested_fix | (if startswith("needs decision:") then 600 else 250 end) as $cap
          | length | select(. > $cap) | "finding \($id) suggested_fix is \(.) characters, limit \($cap)")) ] as $o
  | if $o == [] then null else "over the COMPACT limits: " + ($o | join("; ")) end;

# Over a STANDARD cap of a finding, the hard caps of the findings schema: every offender with its
# id, field, length and limit, so the caller can send the finding back to the reviewer.
def standard_over: [ if type == "array" then .[] else empty end | objects | .id as $id
  | (.summary | strings | length | select(. > 500) | "finding \($id) summary is \(.) characters, limit 500"),
    (.suggested_fix | strings | length | select(. > 600) | "finding \($id) suggested_fix is \(.) characters, limit 600") ];

# The rule 4 action line: one clause per cause, in table order; none when a cause is outside the table.
def action_line($c):
  if $c.other or $c.admitted == [] then [] else
    [tx("compact-action"; {actions: ([$c.admitted[] | tx("action-" + .key + (if .key | IN("safety-gate", "file-gate") then (if .count == 1 then "-one" else "-many" end) else "" end); .)]
       | if length == 1 then .[0] else (.[:-1] | join(", ")) + ", and " + .[-1] end)})] end;

def compact_body($in; $l; $v; $c; $b; $p; $cov):
  $in.run as $run | $in.host as $h | $run.examples as $x
  | not_planned($run) as $names
  | ($in.findings | ordered) as $o
  | ("**\($v.verdict | verdict_line)**"
     + (if $run.plan_ran then " " + tx(if $x.skipped > 0 then "compact-validate-skipped" elif $x.validated == $x.count then "compact-validate-all" else "compact-validate-some" end;
          {validated: $x.validated, count: $x.count, skipped: $x.skipped, planned: ($x.count - ($names | length))}) else "" end)
     + (if $cov != [] then " " + covered_sentence("compact-covered"; $run; $cov) else "" end)
     + (if $v.rule == 4 then " " + tx("compact-not-checked"; {causes: ([$c.admitted[] | tx("cause-" + .key; .)] | join(", "))}) else "" end)) as $verdict
  | (if $v.rule == 4 then action_line($c) else [] end) as $action
  | [$o[] | select(routed | not) | tx("compact-finding"; {severity, rule_id, location: loc($p), summary: (.summary | prose)})
       + "\n" + tx("compact-fix"; {fix: (.suggested_fix | prose)})] as $bullets
  | ((if $cov != [] then covered_lines("evidence-covered"; $cov; $run)
      elif $names == [] then []
      elif $run.coverage.by_triggers then
        [tx("evidence-not-planned-triggers-inert"; {names: ($names | name_list),
           reasons: ([$run.coverage.unplanned[] | select(.reason != "no example directory") | .reason] | unique | join(", "))})]
      else [tx("evidence-not-planned"; {names: ($names | name_list)})] end)
     + ([($b.triggers[] | select(.state == "reported")
          | tx("evidence-reported"; {location: safe_loc($p), findings: (.judged_by | and_join), count: (.outstanding | length)})),
         ($b.claims | length | select(. > 0) | if . == 1 then tx("evidence-claims-one") else tx("evidence-claims-many"; {count: .}) end)]
        | if . == [] then [] else ["- " + join(" ")] end)
     + [$o[] | select(routed) | tx("evidence-predates"; {rule_id, location: (.id as $id | safe_loc($p) | named($id)), summary: (.summary | prose)})]
     + [(depth_lines($run)[], profile_lines($run)[], state_lines($h; $in.checks; $in.event; earlier_of($in))[], conversation_lines($h.conversation; $run.counts)[]) | "- " + .]) as $notes
  | {body: ([($in.assessment | prose), $verdict] + (if is_closed($h) then [tx("clamp-closed")] else [] end) + reopen_line($h) + $action + (if $bullets == [] then [] else [$bullets | join("\n")] end)
            + (if $notes == [] then [] else ["<details><summary>\(tx("evidence-summary"))</summary>\n\n" + ($notes | join("\n")) + "\n</details>"] end)
            | join("\n\n") + "\n"),
     findings: ([$o[] | select(routed | not)] + [$o[] | select(routed)] | seven($p))};

# --- Covered safety-gate skips (verdict.md, Covered safety-gate skips). The run file's
# covered_skips counts only when every condition holds for every skipped example, all or nothing;
# else it is ignored and the run renders as without it. host.json's head_sha is --head, checked.
# The shape of the witness list that both covered skips and the witnessed class of Binary
# Resolution read: bound, one mode, bounded, all or nothing, witnesses planned, validate passed.
# The part that does not name the head and the merge base.
def skips_run_shape:
  . as $run | $run.coverage as $cv | ($cv.covered_skips // []) as $cs | $cv.unplanned as $u
  | $cs != [] and $run.plan_ran and ($cv.inert | not)
       # one mode for the whole run: laptop gate skips, or runner-mode recorded exceptions; a design
       # skip stands beside either, and needs a mode too
       and ($run.plan_mode | IN("laptop", "runner"))
       and all($cs[]; .gate == "design" or (.gate | skip_mode == $run.plan_mode))
       # only the runner has a plan proxy to refuse a host
       and all($cs[]; .gate != "design" or .reason != "refused-host" or $run.plan_mode == "runner")
       # the witness lines stay bounded, and at least one example was planned
       and (witnesses($cs) | length) <= 100 and ($u | length) < ($run.examples.count // 0)
       and ($u | map(.dir) | length == (unique | length))
       # all or nothing: every skip covered, and every covered entry a skip of its own gate
       and all($u[]; . as $x | any($cs[]; .dir == $x.dir and entry_reason == $x.reason))
       and all($cs[]; . as $x | any($u[]; .dir == $x.dir and .reason == ($x | entry_reason)))
       # a witness is a planned example, never one of the skipped ones
       and all($cs[].witnesses[]; .example as $e | all($u[]; .dir != $e))
       and ($run | has("examples")) and $run.examples.validated + $run.examples.skipped == $run.examples.count;
def skips_shape($run; $h):
  $run.coverage as $cv
  | $cv.skip_head_sha == $h.head_sha and $h.merge_base != null and $cv.skip_base_sha == $h.merge_base
    and ($run | skips_run_shape);
def covered_of($in; $l; $b):
  $in.run as $run | ($run.coverage.covered_skips // []) as $cs
  | if skips_shape($run; $in.host)
       and $b != null and $b.status == "ran" and $b.capped == 0 and ($b.triggers + $b.claims) != []
       and all($b.triggers[]; (.state | IN("verified", "covered", "inert", "reported")) or floor_ok)
       and all($b.claims[]; .state == "verified")
       and ($run | has("examples")) and $run.examples.validated + $run.examples.skipped == $run.examples.count
       and $run.verify_gaps == [] and $l.gaps == 0 and ($l.triage | not)
       and (any($l.signals[]; . == "unknown") | not)
       and (any($l.findings[]; .rule_id | startswith("review.") and . != "review.tool-disputed") | not)
    then $cs else [] end;

# --- Changes outside Terraform (verdict.md). A change with any non-hcl-dependency trigger that is not
# inert is capped at approve with nits: no plan shows what the changed file does. When every such
# trigger is outside Terraform alone and no other rule 4 unknown is open, each example not planned
# that the module profile proves runs none of the changed files leaves rule 4, whatever its reason;
# every other example not planned stays an unknown. Covered skips take precedence.
def nonhcl_triggers($b): [($b // {triggers: []}).triggers[] | select(.state != "inert")];
def nonhcl_cap($b): $b != null and $b.status == "ran"
  and any(nonhcl_triggers($b)[]; .category == "non-hcl-dependency" or any((.also_categories // [])[]; . == "non-hcl-dependency"));
def nonhcl_of($in; $l; $b; $cov):
  $in.run as $run | ($run.nonhcl // null) as $n | $run.coverage.unplanned as $u | nonhcl_triggers($b) as $t
  | if $n != null and $cov == [] and $n.head_sha == $in.host.head_sha and $in.host.merge_base != null and $n.base_sha == $in.host.merge_base
       and ($run.triage | not) and $run.plan_ran and ($run.coverage.inert | not)
       and $b != null and $b.status == "ran" and $t != [] and all($t[]; nonhcl_only) and $b.capped == 0
       and ($l | has_unknown | not)
    then
      ([$t[].file] | unique) as $fs
      | [$fs[] as $f | $n.files[] | select(.file == $f)] as $e
      | if ($e | length) != ($fs | length) then []
        else [$u[] | select(.reason != "no example directory") | .dir as $d
              | select(all($e[]; any(.unreached[]; . == $d))) | . + {by: "profile"}] end
    else [] end;
def nonhcl_lines($nh):
  ($nh | length) as $p
  | if $p == 0 then [] elif $p == 1 then [tx("nonhcl-unreached-one")] else [tx("nonhcl-unreached-many"; {count: $p})] end;

# --- Binary resolution of rule 4 (verdict.md, Binary Resolution). After every evidence step, each
# unknown left at rule 4 is yes or no, and the verdict is yes only when every one is yes; anything
# not on the yes list is no, so the function fails closed. The one yes class is an example not
# planned that the skip coverage step lists with a planned witness, bound to the head and the merge
# base. Every other unknown touches the interface, state or security, or is missing evidence. Code
# under examples/ is no class of its own: the module can load it, and a literal of example code the
# classifier seals as caller code is already inert outside a module root prefix.

def binary_yes($in; $l; $b; $cov; $nh):
  $in.run as $run | $in.host as $h | $run.coverage as $c
  | ([$cov[].dir] + [$nh[].dir]) as $gone
  | (if $c.inert then [] else [$c.unplanned[] | select(.dir as $d | $gone | index($d) | not)] end) as $open
  | ($c.covered_skips // []) as $cs
  | skips_shape($run; $h) as $bound
  | ($run.triage | not) and $run.plan_ran
  and (any($l.signals[]; . == "unknown") | not)
  and (any($l.findings[]; .rule_id | IN(gap_rules[])) | not)
  and $l.unregistered == [] and $l.skipped == 0 and ($run | plan_not_run_gap) == 0
  and ($h.could_not_run | length) == 0 and $run.verify_gaps == []
  and $b != null and $b.status == "ran" and $b.capped == 0
  and all($b.claims[]; .state != "unverifiable")
  # no behaviour gap at all: every trigger passed or was read by the host
  and all($b.triggers[] | select(.state == "unverifiable" and ((ci_gated or floor_ok or demo_ok or same_ok) | not)); false)
  and all($open[]; . as $x | $bound
      and any($cs[]; .dir == $x.dir and entry_reason == $x.reason))
  # the ledger holds no other gap, and at least one witnessed example is what rule 4 resolves
  and $l.gaps == 0 and $open != []
  # a run whose behaviour step classified nothing has no change a witness could stand for
  and ($b.triggers + $b.claims) != [];

# --- The whole render. $in: {findings, host, checks, run, assessment, standard, registry}.

def render($in):
  ($in | .run |= scoped_run) as $in
  | $in.host as $h | $in.host.prefix as $p
  # Only a registry rule is read by the ladder; the rest are unknowns (verdict.md). Every rung reads
  # $known, never $in.findings, so an unregistered MEDIUM is never a MEDIUM that blocks. An
  # unregistered LOW is read as any LOW; every unregistered finding is listed in section 5.
  | ($in.findings | map(select(ladder_read($in.registry)))) as $known
  | ($in.findings | map(select(ladder_read($in.registry) | not))) as $unreg
  | ($in.findings | map(select(registered($in.registry) | not))) as $unreg_all
  # The findings the owner decided: out of What to do and the Findings list, into their own section.
  # The ladder still reads every one of them, so a decision never changes the verdict.
  | decided($in.findings; $in.run.owner_decisions // []) as $dec
  | ($dec | map(.id)) as $dids
  | judge($known; $in.run; $h; $in.checks) as $b
  | def ledger($in): {findings: $known, unregistered: $unreg, unregistered_all: $unreg_all, signals: (signals_of($h) + {checks: checks_signal($in.checks)}),
     unresolved: ($h.unresolved_threads | length), triage: $in.run.triage, refuted: ($b | behaviour_refuted),
     jobless: (if $in.checks.accepted then $in.checks.jobless // [] else [] end),
     # A refuted trigger no blocking claim.* finding words is its own checklist item.
     refuted_todo: (if any($known[]; (.rule_id | startswith("claim.")) and (.severity | IN("CRITICAL", "HIGH"))) then []
                    else [($b // {triggers: []}).triggers[] | select(.state == "refuted")] end),
     skipped: ($in.run | skipped_gap),
     gaps: (($in.run | skipped_gap) + ($in.run | plan_not_run_gap) + ($h.could_not_run | cnr_count) + ($unreg | length) + ($in.run.verify_gaps | length) + ($b | behaviour_gaps)),
     unplanned: (if $in.run.coverage.inert then 0 else $in.run.coverage.unplanned | length end),
     example_floors: ($b | example_floor_count), undemonstrated: ($b | demo_count), identical: ($b | same_count), added: ($b | added_count), own_block: own_block($h),
     decided_ids: $dids};
  # Triggers that are all inert make the change inert for plan coverage (triggers_inert), unless
  # another rule 4 unknown is present: then the coverage stays required.
  ledger($in) as $l0
  | (if $in.run.coverage.inert or ($b | triggers_inert | not) or ($l0 | has_unknown) then $in
     else $in | .run.coverage |= . + {inert: true, by_triggers: true} end) as $in
  | ledger($in) as $l
  | covered_of($in; $l; $b) as $cov
  | nonhcl_of($in; $l; $b; $cov) as $nh
  | ($l + {covered: ($cov | length), nonhcl: ($nh | length), nonhcl_cap: nonhcl_cap($b)} | .unplanned_open = .unplanned - .covered - .nonhcl) as $l
  | ($l + {binary_yes: binary_yes($in; $l; $b; $cov; $nh)}) as $l
  | ($l | ladder) as $v
  | earlier_of($in) as $e
  # APPROVE replaces the block only where the ladder itself would approve: every earlier blocking
  # finding resolved, and approve, or approve with nits whose only cause is LOW findings, so that
  # the same ladder reading no finding lands at rule 8, a trigger a LOW finding explains staying
  # explained. A covered skip, a jobless Checks signal or any other rule 7 cause proposes COMMENT.
  | (earlier_cleared($e) and ($v.verdict == "approve"
       or ($v.verdict == "approve with nits" and (($l | .findings = [] | ladder).rule == 8)))) as $replace
  | ($l | conflict_only) as $conflict
  | (if $conflict then "COMMENT" else $v.verdict | proposed_event($h.state; own_block($h); $replace) end) as $proposed
  # Decided findings alone block (verdict.md, Owner Decisions): the verdict stays, the event is COMMENT.
  | ($l | decided_only) as $donly
  | (if $donly then "COMMENT" else $proposed end) as $proposed
  # The body follows the event the user confirmed when they confirmed another: section 6 and the
  # Earlier review section say whether it replaces our earlier review (comment-format.md, section 6).
  | ($in.confirmed // $proposed) as $event
  | ($in + {event: $event}) as $in
  | ($v | rationale($l + {event: $event})
     + (if $cov != [] then " " + covered_sentence("rationale-covered"; $in.run; $cov) else "" end)) as $why
  | causes($l; $h; $in.run; $b) as $c
  | (if $v.rule == 8 then [] else todo_items($l; $v.rule; $p;
       ([$h.could_not_run[] | select(.kind != "thread-resolution-unknown")] | cnr_count) + ($in.run.verify_gaps | length)
       + $l.unplanned_open + ($b | behaviour_gaps) + ($unreg | length) + $l.skipped + (if $l.unplanned_open == 0 then $in.run | plan_not_run_gap else 0 end)) end) as $items
  # At rule 4 a list of quiet items alone, which section 5 already holds, gives way to the action line.
  | ($v.rule == 4 and all($items[]; .quiet)) as $quiet
  # Decided findings alone block and the review is a comment: the body asks for no change.
  | ($donly and $event == "COMMENT") as $dc
  | ($in.findings | map(select(.id | IN($dids[]) | not))) as $listed
  | ([($in.assessment | prose), "**" + (if $conflict then tx("verdict-conflict") elif $dc then tx("verdict-decided") else $v.verdict | verdict_line end) + "**"]
     + (if is_closed($h) then [tx("clamp-closed")] else [] end)
     + reopen_line($h)
     + (if $in.run.triage then ["Triage only: the full review of this change has not run yet."] else [] end)
     + (if $quiet then action_line($c) else [] end)
     + [$why]
     + evidence_lines($b; $p)
     + tests_lines($in.run.tests; $b; $p)
     # Rule 7 reached by covered skips alone has no optional item to list.
     + (if $v.rule == 8 or $quiet or (($cov != [] or $l.undemonstrated > 0 or $l.identical > 0 or $l.added > 0 or $l.nonhcl_cap) and $items == []) or ($l.example_floors > 0 and $items == []) or ($dids != [] and $items == []) then [] else ["### What to do\n\n" + todo_md($v.rule; $items; $h.state.state == "closed" and ($h.state.merged | not); $dc)] end)
     + (if $listed == [] then [] else ["### Findings\n\n" + ($listed | findings_md($v.rule; 10; $p))] end)
     # A decided finding keeps its rule, place, severity and summary; the owner's decision stands where its Fix would.
     + section("Decided by the owner"; if $dec == [] then [] else [tx("decided-intro"),
         ([$in.findings[] | . as $f | ($dec[] | select(.id == $f.id)) as $d
           | tx("decided-finding"; {rule_id, location: loc($p), severity, summary: (.summary | prose)}) + "\n"
             + tx(decidable[$f.rule_id]; {choice: (if $d.choice == null then tx("decided-choice-default") else "`" + $d.choice + "`" end)})]
          | join("\n"))] end; "\n\n")
     # Covered skips leave no gap, so section 5 then holds only their witness lines, which no
     # check that could not run describes.
     + section(if $cov != [] or ($nh != [] and $l.unplanned_open == 0) then "Examples not planned" else "Checks that could not run" end; gap_lines($h; $in.run; $b; $p; $cov)
       + nonhcl_lines($nh)
       + [$unreg_all[] | tx(if .severity == "LOW" then "rule-unregistered-low" else "rule-unregistered" end;
                            {rule_id, severity, location: loc($p)})]
       + skipped_lines($in.run; $p); "\n")
     # Undemonstrated changes are information, no gap: their own section, one line per trigger.
     + section("Changes no example creates"; [($b // {triggers: []}).triggers[] | select(demo_ok) | tx("undemonstrated-trigger"; trigger_at($p))]; "\n")
     # Added or removed resources are information too: one line per trigger.
     + section("Resources added or removed"; [($b // {triggers: []}).triggers[] | select(added_ok) | tx("added-trigger"; trigger_at($p))]; "\n")
     # Identical plans are information too: one line per trigger, naming its examples.
     + section("Changes the examples plan the same"; [($b // {triggers: []}).triggers[] | select(same_ok)
         | tx("identical-trigger"; trigger_at($p) + {examples: (.identical | map("`" + . + "`" | printed) | join(", "))})]; "\n")
     # A Terraform floor in an example is information too: one line per trigger, naming the example.
     + section("Terraform floors in examples"; [($b // {triggers: []}).triggers[] | select(example_floor_ok)
         | tx("example-floor-trigger"; trigger_at($p) + {example: (.file | file_dir | span)})]; "\n")
     + section("Review depth"; depth_lines($in.run); "\n\n")
     + section("Profile"; profile_lines($in.run); "\n\n")
     + section("Earlier review"; earlier_lines($h; $e; $event; $p); "\n\n")
     + section("Pull request state"; state_lines($h; $in.checks; $event; $e); "\n\n")
     + section("Existing threads"; thread_lines($h; $in.findings; $p); "\n")
     + section("Conversation comments"; conversation_lines($h.conversation; $in.run.counts); "\n\n")
     | join("\n\n") + "\n") as $standard
  # A COMPACT body whose text is over a COMPACT cap renders STANDARD; $over says why.
  | (($in.standard | not) and compact_ok($l; $v; $c; $in.run; $b)) as $fit
  | (if $fit then compact_refusal($in) else null end) as $over
  | (if $fit and $over == null then "COMPACT" else "STANDARD" end) as $tier
  | (if $tier == "COMPACT" then compact_body($in; $l; $v; $c; $b; $p; $cov)
     else {body: $standard, findings: ($in.findings | body_order($p))} end) as $out
  | {rule: $v.rule, verdict: $v.verdict, event: $proposed, tier: $tier,
     fallback: $over, decided: (if $in.run | has("owner_decisions") then $dec | length else null end),
     body: $out.body, findings: $out.findings,
     parts: ([{src: "the assessment", text: $in.assessment}]
             + [$in.findings[] | {src: "finding \(.id)", text: "\(.file | printed) \(.summary) \(.suggested_fix)"}]
             + [$dec[] | select(.choice != null) | {src: "the owner's decision on finding \(.id)", text: .choice}]
             + [{src: "the host records", text: $out.body}])};
