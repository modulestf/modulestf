#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for the ladder pass script of terraform-module-pr-review, with terraform,
# mtf-facts, curl and the sandbox tool (sandbox-exec on macOS, bwrap on Linux) stubbed.
# The canary never runs: the sandbox stub prints the canary lines a test sets. No network.
# Run: tests/ladder-pass-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
REF="$SRC/.agents/skills/terraform-module-pr-review/references"
LP="$REF/ladder-pass.sh"
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ladder-pass-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'chmod -R u+w "$TMP" 2> /dev/null; rm -rf "$TMP"' EXIT
fails=0
check() { # name, command status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
q() { jq -e "$2" "$1" > /dev/null 2>&1; echo $?; } # file, jq test
case "$(uname -s)" in Darwin) OS=darwin; SBXNAME=sandbox-exec ;; *) OS=linux; SBXNAME=bwrap ;; esac
ST="$TMP/state"; B="$TMP/bin"
mkdir -p "$ST" "$B"

# The sandbox stub: prints the canary lines for the canary, otherwise runs the command
# (after "-f <profile>" for sandbox-exec, after "--" for bwrap, in --chdir).
cat > "$B/$SBXNAME" <<EOF
#!/bin/bash
printf '%s\n' "\$*" | cut -c1-2000 >> "$ST/sbx.log"
for a in "\$@"; do case "\$a" in *LADDER-CANARY*)
  case "\$*" in *.ladder-sentinel*) [ -f "$ST/canary.prov" ] && { cat "$ST/canary.prov"; exit 0; } ;; esac
  [ -f "$ST/canary.err" ] && { cat "$ST/canary.err" >&2; exit 1; }
  cat "$ST/canary.txt"; exit 0 ;; esac; done
if [ "\$1" = -f ]; then cp "\$2" "$ST/last.sb"; shift 2; exec "\$@"; fi
dir=
while [ \$# -gt 0 ]; do case "\$1" in --chdir) dir=\$2; shift 2 ;; --) shift; break ;; *) shift ;; esac; done
cd "\$dir" && exec "\$@"
EOF
# terraform: plan writes its directory and var file into the plan file; show renders a plan
# JSON from them: compact() makes the subject wholly unknown, otherwise a known-length list.
cat > "$B/terraform" <<EOF
#!/bin/bash
S="$ST"
echo "terraform \$1 \${PWD##*/}" >> "\$S/log"
[ "\$1" = plan ] && echo "\$*" >> "\$S/plan-args.log"
env | grep -E '^(AWS_|GITHUB_TOKEN|GH_TOKEN|TF_CLI_ARGS)' >> "\$S/leak.log"
case "\$1" in
version) echo '{"terraform_version":"1.9.8"}' ;;
validate) [ -f "\$S/validate.fail" ] && { printf 'Error: Reference to undeclared input variable\n' >&2; exit 1; } ;;
init)
  case "\$(uname -m)" in arm64|aarch64) m=arm64 ;; *) m=amd64 ;; esac; os=linux; [ "\$(uname -s)" = Darwin ] && os=darwin
  sed -n 's/.*source = "\([^"]*\)", version = "= \([^"]*\)".*/\1 \2/p' main.tf | while read -r src ver; do
    d=".terraform/providers/\$src/\$ver/\${os}_\$m"; mkdir -p "\$d"; echo bin > "\$d/terraform-provider-\${src##*/}_v\${ver}_x5"; chmod 755 "\$d"/*
  done ;;
providers) cat "\$S/schema.json" ;;
test)
  # L2: the instances of terraform_data.subject from the case's first input, upper-cased
  # when the subject says upper(); a wholly unknown input is the unknown keys error.
  echo "\$*" >> "\$S/test-args.log"
  for a in "\$@"; do case "\$a" in -var-file=*) vf=\${a#-var-file=} ;; esac; done
  ls "\$PWD" > "\$S/test-dir.txt"
  jl() { jq -cn "\$@"; }
  jl '{type:"version", terraform:"1.9.8"}'
  [ -f "\$S/test.badjson" ] && { echo 'not json'; exit 1; }
  if [ "\$(jq -r .ladder_mode_0 "\$vf")" = unknown ] || [ -f "\$S/test.othererror" ] || jq -e '.ladder_val_0 | type == "array" and any(. == null)' "\$vf" > /dev/null; then
    f=subject.tf; s="Invalid for_each argument"; grep -q 'count = ' subject.tf && s="Invalid count argument"
    [ -f "\$S/test.othererror" ] && { f=main.tf; s="Unsupported argument"; }
    jq -e '.ladder_val_0 | type == "array" and any(. == null)' "\$vf" > /dev/null && s="Invalid for_each set argument"
    jl --arg f "\$f" --arg s "\$s" '{type:"diagnostic", diagnostic:{severity:"error", summary:\$s, range:{filename:\$f}}}'
    jl '{type:"test_run", test_run:{run:"ladder", progress:"complete", status:"error"}}'
    exit 1
  fi
  [ -f "\$S/test.noplan" ] || {
  cu=true; [ -f "\$S/canary.known" ] && cu=false
  up=false; grep -q 'upper(' subject.tf && up=true
  uv=false; [ -f "\$S/test.unknownvalue" ] && uv=true
  jq -c --argjson up "\$up" --argjson uv "\$uv" --argjson cu "\$cu" --arg names "\$(grep -Eo 'output "canary_ladder_ue?_[0-9]+"' main.tf | cut -d'"' -f2)" \
    --argjson cnt "\$(grep -q 'count = ' subject.tf && echo true || echo false)" '
    ([.ladder_val_0[] | if \$up then ascii_upcase else . end]) as \$k
    | {type:"test_plan", test_plan:{output_changes:({canary_known:{after:"known", after_unknown:false}}
        + ([\$names | split("\n")[] | select(. != "") | {(.): {after_unknown: \$cu}}] | add // {})),
       resource_changes:(if \$cnt then [range(\$k | length) as \$i | {address:"terraform_data.subject[\(\$i)]", mode:"managed", index:\$i,
           change:{actions:["create"], after:{input:null}, after_unknown:{id:true, output:true}, after_sensitive:{}}}]
         else [\$k[] | {address:"terraform_data.subject[\"\(.)\"]", mode:"managed", index:., change:{actions:["create"], after:{input:(if \$uv then null else . end)},
           after_unknown:{id:true, output:true, input:\$uv}, after_sensitive:{}}}] end)}}' "\$vf"; }
  jl '{type:"test_run", test_run:{run:"ladder", progress:"complete", status:"pass"}}'
  exit 0 ;;
plan)
  [ -f "\$S/plan.fail" ] && { printf 'Error: Invalid function argument\n\n  on main.tf line 9\n' >&2; exit 1; }
  [ -f "\$S/plan.subject" ] && { printf 'Error: Invalid function argument\n\n  on subject.tf line 2, in output "subject":\n' >&2; exit 1; }
  for a in "\$@"; do case "\$a" in -out=*) out=\${a#-out=} ;; -var-file=*) vf=\${a#-var-file=} ;; esac; done
  printf '%s\n%s\n' "\$PWD" "\$vf" > "\$out" ;;
show)
  dir=\$(sed -n 1p "\$3"); vf=\$(sed -n 2p "\$3"); c=\${vf##*/}; c=\${c%.tfvars.json}; cat "\$dir"/*.tf > "\$S/m.tf"; m="\$S/m.tf"
  cu=true; [ -f "\$S/canary.known" ] && cu=false
  typ=\$(grep -Eo '^resource "aws_(rds_cluster|db_instance)" "this"' "\$dir/subject.tf" | cut -d'"' -f2)
  if [ -n "\$typ" ]; then
    # L3: the control case "known" updates to a known value; compact() keeps the prior value;
    # anything else plans the target unknown.
    b="\$(cat "$REF/ladder-fixtures/\$typ/aws-6.70.0/baseline.json")"
    if [ "\$c" = known ]; then a='{"vpc_security_group_ids":["a"]}'; u='{}'; act='["update"]'
    elif grep -q 'compact(' "\$dir/subject.tf"; then a='{"vpc_security_group_ids":["sg-0old0000000000000"]}'; u='{}'; act='["no-op"]'
    else a='{"vpc_security_group_ids":null}'; u='{"vpc_security_group_ids":true}'; act='["update"]'; fi
    bad=false; [ -f "\$S/control.bad" ] && bad=true
    jq -n --argjson b "\$b" --argjson a "\$a" --argjson u "\$u" --argjson act "\$act" --argjson cu "\$cu" --argjson bad "\$bad" --arg typ "\$typ" \
      --arg names "\$(grep -Eo 'output "canary_ladder_ue?_[0-9]+"' "\$m" | cut -d'"' -f2)" '
      {errored:false, output_changes:({canary_known:{after:"known", after_unknown:false}}
        + ([\$names | split("\n")[] | select(. != "") | {(.): {after_unknown: \$cu}}] | add // {})),
       resource_changes:[{address:"\(\$typ).this", mode:"managed", change:{actions:\$act,
         before:(\$b.after + {vpc_security_group_ids:["sg-0old0000000000000"]}),
         after:(\$b.after + \$a + (if \$bad then {engine:"mysql"} else {} end)), after_unknown:\$u, after_sensitive:{}}}]}'
    exit 0
  fi
  sens=false; [ -f "\$S/sensitive" ] && sens=true
  if grep -q 'compact(' "\$m"; then subj='{"after_unknown":true}'
  elif grep -q 'count.index' "\$m"; then subj='{"after":0,"after_unknown":false}'
  elif [ "\$c" = empty ]; then subj='{"after":[null],"after_unknown":[true]}'
  else subj='{"after":[null,"a"],"after_unknown":[true,false]}'; fi
  jq -n --argjson s "\$subj" --argjson cu "\$cu" --argjson sens "\$sens" --arg names "\$(grep -Eo 'output "canary_ladder_ue?_[0-9]+"' "\$m" | cut -d'"' -f2)" \
    --argjson res "\$(grep -q 'resource "terraform_data" "subject"' "\$m" && echo true || echo false)" '
    ({canary_known: {after: "known", after_unknown: false}}
     + ([\$names | split("\n")[] | select(. != "") | {(.): {after_unknown: \$cu}}] | add // {})) as \$o
    | if \$res then {errored:false, output_changes:\$o, resource_changes:[{address:"terraform_data.subject[0]",
        change:{after:{input:\$s.after}, after_unknown:{input:\$s.after_unknown}, after_sensitive:{input:\$sens}}}]}
      else {errored:false, output_changes:(\$o + {subject:(\$s + {after_sensitive:\$sens})})} end' ;;
esac
exit 0
EOF
cat > "$B/mtf-facts" <<EOF
#!/bin/bash
echo "facts \$*" >> "$ST/log"
# fixture-build: listed in version --json with fb.on or a real builder in LADDER_TEST_FIXTURE_BUILD,
# which then builds every fixture. The flags below stand in for a builder that fails (fb.error), exits 1
# or 2 with the wrong report (fb.exit1ok, fb.exit1none, fb.exit2ok), refuses (fb.refuse, fb.refuse2 for
# two documents) or answers the object in fb.valid edited by the jq filter in fb.shape (an exit 0 answer,
# with expect trees whose canaries are in fb.canlist, and fb.canhead for the head tree) or a refusal
# edited by the filter in fb.shape1; fb.nofeat reports a version without the feature and fb.featstr one
# whose features is a string.
if [ "\$1" = version ]; then
  [ -f "$ST/fb.nofeat" ] && { echo '{"schema_version":1,"version":"v9.9.9","features":["cmd:other"]}'; exit 0; }
  [ -f "$ST/fb.featstr" ] && { echo '{"schema_version":1,"version":"v9.9.9","features":"cmd:fixture-build"}'; exit 0; }
  [ -f "$ST/fb.on" ] || [ -n "${LADDER_TEST_FIXTURE_BUILD:-}" ] || exit 2
  echo '{"schema_version":1,"version":"v9.9.9","features":["cmd:fixture-build"]}'; exit 0
fi
if [ "\$1" = fixture-build ]; then
  [ -f "$ST/fb.error" ] && exit 2
  [ -f "$ST/fb.exit1ok" ] && { echo '{"ok":true,"wrap":"none","sides":["base","head"],"canaries":[],"cases":[]}'; exit 1; }
  [ -f "$ST/fb.exit1none" ] && exit 1
  [ -f "$ST/fb.exit2ok" ] && { echo '{"ok":true,"wrap":"none","sides":["base","head"],"canaries":[],"cases":[]}'; exit 2; }
  if [ -f "$ST/fb.shape" ]; then
    out=; while [ \$# -gt 0 ]; do [ "\$1" = --out ] && out=\$2; shift; done
    can=\$(cat "$ST/fb.canlist" 2> /dev/null || echo '["canary_ladder_u_0","canary_ladder_ue_0"]')
    canh=\$(cat "$ST/fb.canhead" 2> /dev/null || echo "\$can")
    mkdir -p "\$out/expect"
    for sd in base head; do c=\$can; [ \$sd = head ] && c=\$canh
      jq -n --argjson c "\$c" '{schema_version: 1, files: {"main.tf": {blocks: ([\$c[] | {type: "output", labels: [.]}] + [{type: "output", labels: ["canary_known"]}])}}}' > "\$out/expect/\$sd.json"; done
    [ -f "$ST/fb.stderr" ] && echo 'engine note on stderr' >&2
    jq -c "\$(cat "$ST/fb.shape")" "$ST/fb.valid"; exit 0
  fi
  [ -f "$ST/fb.shape1" ] && { echo '{"ok":false,"reason":"stub refusal","schema_version":1}' | jq -c "\$(cat "$ST/fb.shape1")"; exit 1; }
  [ -f "$ST/fb.refuse2" ] && { for i in 1 2; do echo '{"ok":false,"reason":"stub refusal","schema_version":1}'; done; exit 1; }
  [ -f "$ST/fb.refuse" ] && { echo '{"ok":false,"reason":"stub refusal","schema_version":1}'; exit 1; }
  [ -f "$ST/fb.refusel1m" ] && { echo '{"ok":false,"reason":"a resource reference shape L1 cannot model","schema_version":1}'; exit 1; }
  [ -f "$ST/fb.refusel1" ] && { echo '{"ok":false,"reason":"local, module, self and other references are unverifiable at L1","schema_version":1}'; exit 1; }
  [ -n "${LADDER_TEST_FIXTURE_BUILD:-}" ] && exec "${LADDER_TEST_FIXTURE_BUILD:-}" "\$@"
  exit 2
fi
[ "\$1" = fixture-check ] || exit 2
shift 2; lvl=; res=; pins=; exp=; js=
while [ \$# -gt 0 ]; do case "\$1" in --level) lvl=\$2; shift 2 ;; --resource) res=\$2; shift 2 ;; --pins) pins=\$2; shift 2 ;;
  --expect) exp=\$2; shift 2 ;; --json) js=1; shift ;; *) exit 2 ;; esac; done
[ -n "\$js" ] && [ -f "\$exp" ] || exit 2
case "\$lvl" in L1|L2) [ -z "\$res\$pins" ] || exit 2 ;; L3) case "\$res" in aws_rds_cluster|aws_db_instance) ;; *) exit 2 ;; esac; jq -e '.providers | length > 0' "\$pins" > /dev/null || exit 2 ;; *) exit 2 ;; esac
jq -e '.schema_version == 1 and (.files["main.tf"].blocks | length) > 0 and (.files["main.tf"] | has("single_expressions") | not) and (.files["subject.tf"].single_expressions | length) == 1' "\$exp" > /dev/null || exit 2
rm -f "$ST/last-expect.json" "$ST/last-expect-\$lvl.json"; cp "\$exp" "$ST/last-expect.json"; cp "\$exp" "$ST/last-expect-\$lvl.json"
[ -f "$ST/fc.violation" ] && { echo '{"schema_version":1,"ok":false,"tree_sha256":"'\$(printf 'a%.0s' {1..64})'","violations":[{"file":"main.tf","line":3,"rule":"expr.reference-denied"}]}'; exit 1; }
[ -f "$ST/fc.error" ] && exit 2
echo '{"schema_version":1,"ok":true,"tree_sha256":"'\$(printf 'b%.0s' {1..64})'","violations":[]}'
EOF
cat > "$B/curl" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$ST/curl.log"
for a in "\$@"; do [ "\$prev" = --output ] && out=\$a; prev=\$a; done
cat "$ST/zip" > "\$out"
EOF
chmod +x "$B"/*
ORIGPATH="$PATH"
export PATH="$B:$PATH"

good_canary() {
  {
    for c in ipv4 ipv6 link-local loopback dns read write exec; do echo "denied $c x EPERM"; done
    echo "ok scratch-read"
    echo "denied unix link EPERM"; echo "ok unix-pt"
    [ "$OS" = linux ] && printf 'ok netns net:[2]\nok interfaces lo\n'
    echo "end canary"
  } > "$ST/canary.txt"
}
reset() { rm -f "$ST"/{fb.on,fb.refuse,fb.refusel1,fb.refusel1m,fb.error,fb.exit1ok,fb.exit1none,fb.exit2ok,fb.shape,fb.shape1,fb.valid,fb.canlist,fb.canhead,fb.stderr,fb.refuse2,fb.nofeat,fb.featstr,log,leak.log,sbx.log,plan-args.log,test-args.log,plan.fail,plan.subject,validate.fail,canary.known,canary.prov,canary.err,sensitive,fc.violation,fc.error,control.bad,test.badjson,test.othererror,test.noplan,test.unknownvalue}; good_canary; }
BASE=d72cba285514b5e2e83bea7dd1272c1c206a4f64
HEAD=3b19adcd09b08528221d3286b30338b1e0cf6f16
RUND="$TMP/runs/pr-review.abcdef"; mkdir -p "$RUND/clone"
trig() { # base_expr head_expr refs-json [category] [levels] [cases-json]: a behaviour file with one trigger
  # The default cases: "typical" (the variable ["a"]) and "empty" (the variable []), each
  # resource reference one unknown instance (a splat) or wholly unknown.
  jq -n --arg b "$1" --arg h "$2" --argjson r "$3" --arg c "${4:-wrapper-change}" --argjson l "${5:-[\"L1\"]}" --argjson cs "${6:-null}" '
    def k($v): {value:$v, unknown:false, null:false, omitted:false};
    def refs: [$r[] | select(.kind == "resource" or .kind == "data") | {(.text): (if (.text | contains("[*]"))
      then k([null]) + {unknown_elements:[0]} else {value:null, unknown:true, null:false, omitted:false} end)}] | add // {};
    {schema_version:1, inert:false, entries:[], capped:0, triggers:[{id:"T-001", file:"main.tf", line:1,
     category:$c, change_kind:"modified", address:null, attribute:null,
     base_expr:(if $b == "" then null else $b end), head_expr:$h,
     referenced_inputs:[{name:"vpc_security_group_ids", type:"list(string)"}],
     contextual_refs:[$r[] | .text], contextual_ref_details:$r, pure:true, levels:$l, reason:null,
     cases:($cs // [{id:"typical", inputs:({vpc_security_group_ids:k(["a"])} + refs)},
                    {id:"empty", inputs:({vpc_security_group_ids:k([])} + refs)}])}]}' > "$TMP/b.json"
}
SG='[{"text":"aws_security_group.this[*].id","kind":"resource","type":null,"multi":"count"}]'
run() { bash "$LP" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" "$@" > "$TMP/run.out" 2>&1; echo $?; }
r0() { jq -r ".runs[0].$1" "$TMP/l.json"; }

# --- usage and refused input
check "a path that is not a run directory is refused" "$([ "$(bash "$LP" run "$TMP" --behaviour x 2> /dev/null; echo $?)" = 2 ]; echo $?)"
trig 'compact(concat(aws_security_group.this[*].id, var.vpc_security_group_ids))' 'concat(aws_security_group.this[*].id, var.vpc_security_group_ids)' "$SG"
check "a short base SHA is refused" "$([ "$(bash "$LP" run "$RUND" --behaviour "$TMP/b.json" --base abc --head "$HEAD" --out "$TMP/l.json" 2> /dev/null; echo $?)" = 2 ]; echo $?)"
echo '{"schema_version":1,"triggers":[{"id":"x"}]}' > "$TMP/bad.json"
check "a behaviour file of another shape is refused" "$([ "$(bash "$LP" run "$RUND" --behaviour "$TMP/bad.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" 2> /dev/null; echo $?)" = 2 ]; echo $?)"

# --- pull request 556: compact() wholly unknown at the base, concat() known length 1 at the head
reset
check "the 556 run exits 0" "$([ "$(run)" = 0 ]; echo $?)"
check "the record has the contract's top-level shape" "$(q "$TMP/l.json" '.schema_version == 1 and .head_sha == "'"$HEAD"'" and .base_sha == "'"$BASE"'" and .terraform_version == "1.9.8" and .pins == [] and .coverage == {class:"none", examples:[]} and (.runs | length) == 1')"
check "the run ran with a valid control" "$(q "$TMP/l.json" '.runs[0] | .trigger_id == "T-001" and .level == "L1" and .state == "ran" and .reason == null and .control == "valid" and (.fixture_sha256 | test("^[0-9a-f]{64}$"))')"
check "base output is wholly unknown in both cases" "$(q "$TMP/l.json" '[.runs[0].observations.base[] | .wholly_unknown and (.known | not) and .length == null and (has("value") | not)] == [true, true]')"
check "head output in the empty case has known length 1" "$(q "$TMP/l.json" '.runs[0].observations.head[] | select(.case == "empty") | .wholly_unknown == false and .known == false and .length == 1 and .unknown_mask == [true] and .error == false')"
check "observations name the typed unknown and the case inputs" "$(q "$TMP/l.json" '.runs[0].observations.head[] | select(.case == "typical") | .unknown_inputs == ["aws_security_group.this[*].id"] and .inputs.vpc_security_group_ids.value == ["a"] and .action == null and .unchanged_vs_prior == null')"
check "one observation per case id at each revision, in the classifier's order" "$(q "$TMP/l.json" '[.runs[0].observations.base[].case] == ["typical","empty"] and [.runs[0].observations.head[].case] == ["typical","empty"]')"
check "the fixture tree hashes are recorded" "$(q "$TMP/l.json" '.runs[0].observations.fixture | (.base_tree_sha256 | test("^b{64}$")) and (.vars_sha256.empty | test("^[0-9a-f]{64}$"))')"
check "fixture-check runs on both sides before the first plan" "$([ "$(grep -n . "$ST/log" | grep -E 'facts fixture-check|plan' | head -3 | grep -c 'facts fixture-check')" = 2 ]; echo $?)"
check "fixture-check is asked for level L1 with the expected block set" "$(grep -q 'facts fixture-check .*/base --level L1 --expect .*/expect/base.json --json' "$ST/log"; echo $?)"
check "the manifest names exactly the template's blocks and the spliced subject" "$(q "$ST/last-expect.json" '[.files["main.tf"].blocks[] | .type + ":" + (.labels | join("."))] == ["variable:ladder_esample_0","variable:ladder_esample_1","variable:ladder_mode_0","variable:ladder_mode_1","variable:ladder_sample_0","variable:ladder_sample_1","variable:ladder_unk_0","variable:ladder_unk_1","variable:ladder_val_0","variable:ladder_val_1","resource:terraform_data.ladder_u_0","resource:terraform_data.ladder_ue_0","resource:terraform_data.ladder_u_1","resource:terraform_data.ladder_ue_1","locals:","output:canary_ladder_u_0","output:canary_ladder_ue_0","output:canary_ladder_u_1","output:canary_ladder_ue_1","output:canary_known"] and .files["subject.tf"].blocks == [{type:"output",labels:["subject"]}] and .files["subject.tf"].single_expressions == [{block:"output",labels:["subject"],attribute:"value"}]')"
check "the record holds no host path and no canary line" "$(! grep -qF -e "$TMP" -e 'denied ' "$TMP/l.json"; echo $?)"
check "four plans and four shows" "$([ "$(grep -c '^terraform plan' "$ST/log")" = 4 ] && [ "$(grep -c '^terraform show' "$ST/log")" = 4 ]; echo $?)"
check "the expression reads the case locals, and the locals pick each input's state" "$(F="$RUND/ladder/fixtures/T-001/head"; grep -qx '  value = concat(local.ladder_in_1, local.ladder_in_0)' "$F/subject.tf" && grep -q 'ladder_in_1 = var.ladder_mode_1 == "unknown" ? terraform_data.ladder_u_1.output : var.ladder_mode_1 == "known" ? tolist(\[for k, v in var.ladder_val_1 : contains(var.ladder_unk_1, tostring(k)) ? terraform_data.ladder_ue_1.output : v\]) : null' "$F/main.tf" && ! grep -q 'var.vpc_security_group_ids' "$F/subject.tf"; echo $?)"
check "a case var file holds the state of every input" "$(q "$RUND/ladder/fixtures/T-001/vars/typical.tfvars.json" '.ladder_mode_0 == "known" and .ladder_val_0 == ["a"] and .ladder_mode_1 == "known" and .ladder_val_1 == [null] and .ladder_unk_1 == ["0"] and .ladder_sample_1 == ["a"] and .ladder_esample_1 == "a"')"
check "the var files sit outside the side directories" "$([ -f "$RUND/ladder/fixtures/T-001/vars/empty.tfvars.json" ] && [ "$(ls "$RUND/ladder/fixtures/T-001/head" | tr "\n" " ")" = "main.tf subject.tf " ]; echo $?)"
check "the fixture is read-only" "$([ ! -w "$RUND/ladder/fixtures/T-001/head/main.tf" ] && [ ! -w "$RUND/ladder/fixtures/T-001/head" ]; echo $?)"
check "raw plans are kept in a 0700 directory" "$([ "$(ls "$RUND/ladder/plans" | wc -l | tr -d ' ')" = 4 ] && [ "$(perl -e 'printf "%o", (stat shift)[2] & 07777' "$RUND/ladder/plans")" = 700 ]; echo $?)"
check "the scratch directory is removed" "$([ ! -e "$RUND/ladder/scratch" ]; echo $?)"
check "a lease with no owner names 0, no start time and a day ahead" "$(grep -Eq '^0 - [0-9]+ [0-9a-f]{16}$' "$RUND/ladder/lease"; echo $?)"
check "an owner pid that is not running is refused" "$(dead=99999; while ps -p "$dead" > /dev/null 2>&1; do dead=$((dead - 1)); done; [ "$(run --owner-pid "$dead")" = 2 ]; echo $?)"
run --owner-pid "$$" > /dev/null
check "the lease names the owning process and its start time" "$(grep -Eq "^$$ [^ ]+ [0-9]+ [0-9a-f]{16}\$" "$RUND/ladder/lease" && [ "$(cut -d' ' -f2 "$RUND/ladder/lease")" != - ]; echo $?)"
check "no credential reaches terraform" "$([ ! -s "$ST/leak.log" ]; echo $?)"
if [ "$OS" = darwin ]; then
  check "the profile denies network, mach-lookup, reads, writes and exec" "$(for r in '(deny network\*)' '(deny mach-lookup)' '(deny file-read\*)' '(deny file-write\*)' '(deny process-exec\*)' '(deny signal)'; do grep -q "$r" "$ST/last.sb" || exit 1; done; ! grep -q 'unix-socket' "$ST/last.sb"; echo $?)"
else
  check "bwrap unshares everything, dies with its parent, keeps /tmp off and the root read-only" "$(grep -q -- '--unshare-all --die-with-parent --new-session --clearenv' "$ST/sbx.log" && grep -q -- '--tmpfs /ladder-tmp' "$ST/sbx.log" && ! grep -q -- '--tmpfs /tmp' "$ST/sbx.log" && grep -q -- '--remount-ro / ' "$ST/sbx.log"; echo $?)"
fi

# --- fail closed: the sandbox is not proven
reset; sed -i.bak 's/^denied ipv6 .*/open ipv6 tcp:x:443 connected/' "$ST/canary.txt"
run > /dev/null
check "a canary leak makes the run unverifiable" "$([ "$(r0 state)" = unverifiable ] && [ "$(r0 reason)" = "sandbox unproven" ] && q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "canary-leak"' | grep -qx 0; echo $?)"
check "probe prints the leaking line on the host" "$(bash "$LP" probe "$RUND" > "$TMP/p.out" 2>&1; grep -q "^sandbox unproven: leak or fault: open ipv6" "$TMP/p.out"; echo $?)"
check "no terraform plan runs after a leak" "$(! grep -q '^terraform plan' "$ST/log" 2> /dev/null; echo $?)"
t_probe_err() { # script path: canary stderr is kept, sanitized of ANSI/control chars and bounded in probe, never in ladder.json
  local lp="$1" p rc line msg
  reset
  printf '\n\033[31mbwrap:\007 Can'\''t\tmount proc\r on /proc: Operation not permitted %s\033[0m\nsecond line\n' "$(printf 'x%.0s' $(seq 1 250))" > "$ST/canary.err"
  p="$(bash "$lp" probe "$RUND" 2>&1)"; rc=$?
  [ "$rc" = 1 ] && [ -s "$RUND/ladder/out/canary.txt.err" ] || return 1
  line="$(printf '%s\n' "$p" | grep '^sandbox unproven:' | head -n 1)"
  case "$line" in "sandbox unproven: the canary exited 1: bwrap: Can't mount proc on /proc: Operation not permitted "*) ;; *) return 1 ;; esac
  msg="${line#sandbox unproven: the canary exited 1: }"
  [ "${#msg}" -le 200 ] || return 1
  printf '%s' "$line" | perl -ne 'exit 1 if /[\x00-\x1f\x7f]|\[31m|\[0m/' || return 1
  bash "$lp" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > /dev/null 2>&1
  q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "canary-failed"' | grep -qx 0 && ! grep -q 'bwrap:' "$TMP/l.json"
}
t_probe_err "$LP"; check "probe prints bounded control-char-free sandbox error, keeps canary.txt.err, and ladder.json keeps fixed reason" $?
t_probe_code() { # script path: an error that reads like another reason keeps the canary's code
  reset; echo "bwrap: a helper is missing" > "$ST/canary.err"
  bash "$1" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > /dev/null 2>&1
  q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "canary-failed"' | grep -qx 0
}
t_probe_code "$LP"; check "a canary error ending 'is missing' is recorded canary-failed" $?
rm -rf "${TMP:?}/pmut"; mkdir -p "$TMP/pmut"; cp -R "$REF"/. "$TMP/pmut/"
perl -0pi -e 's/( +)(\x27the canary exited\x27\*\) [^\n]*?;;) [^\n]*\n( +\*\x27is missing\x27\) [^\n]*?;;)/$3 $1$2/' "$TMP/pmut/ladder-pass.sh"
t_probe_code "$TMP/pmut/ladder-pass.sh" > /dev/null 2>&1; st=$?
check "probe error self-check: the missing-file arm tested before the canary arm is caught" "$(! cmp -s "$LP" "$TMP/pmut/ladder-pass.sh" && bash -n "$TMP/pmut/ladder-pass.sh" && [ "$st" != 0 ]; echo $?)"
for pm in \
  'dropping sandbox error from SBX_WHY|s/local err; err="\$\(errline "\$co\.err"\)"\n    SBX_WHY="the canary exited \$rc\$\{err:\+: \$err\}"/SBX_WHY="the canary exited \$rc"/' \
  'dropping control character stripping in errline|s/\$l =~ s\/\[\\x00-\\x1f\\x7f\]\/ \/g; //' \
  'dropping 200-char bound in errline|s/print substr\(\$l, 0, 200\)/print \$l/'; do
  rm -rf "${TMP:?}/pmut"; mkdir -p "$TMP/pmut"; cp -R "$REF"/. "$TMP/pmut/"
  perl -0pi -e "${pm#*|}" "$TMP/pmut/ladder-pass.sh"
  t_probe_err "$TMP/pmut/ladder-pass.sh" > /dev/null 2>&1; st=$?
  check "probe error self-check: ${pm%%|*} is caught" "$(! cmp -s "$LP" "$TMP/pmut/ladder-pass.sh" && [ "$st" != 0 ]; echo $?)"
done
rm -rf "${TMP:?}/pmut"
reset; grep -v '^denied dns' "$ST/canary.txt" > "$ST/c2" && mv "$ST/c2" "$ST/canary.txt"
run > /dev/null
check "a missing class makes the run unverifiable" "$(q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "canary-class-missing" and .runs[0].state == "unverifiable"')"
reset; grep -v '^end canary' "$ST/canary.txt" > "$ST/c2" && mv "$ST/c2" "$ST/canary.txt"
run > /dev/null
check "a canary that did not finish makes the run unverifiable" "$(q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "canary-incomplete" and .runs[0].state == "unverifiable"')"
check "the record says the sandbox is unproven" "$(q "$TMP/l.json" '.runs[0].observations.sandbox.proven == false and (has("sandbox") | not) and .terraform_version == null')"
if [ "$OS" = linux ]; then
  reset; grep -v '^ok netns' "$ST/canary.txt" > "$ST/c2" && mv "$ST/c2" "$ST/canary.txt"
  run > /dev/null
  check "on Linux, no network namespace check makes the run unverifiable" "$(q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "no-network-namespace"')"
fi

# --- fail closed: fixture-check, plan, canaries, sensitive values
reset; : > "$ST/fc.violation"; run > /dev/null
check "a fixture-check violation makes the run unverifiable, no plan" "$([ "$(r0 reason)" = 'fixture-check base: expr.reference-denied' ] && ! grep -q '^terraform plan' "$ST/log"; echo $?)"
reset; : > "$ST/fc.error"; run > /dev/null
check "a fixture-check error makes the run unverifiable" "$(r0 reason | grep -q 'fixture-check base exited 2'; echo $?)"
reset; : > "$ST/plan.fail"; run > /dev/null
check "a plan error outside subject.tf makes the run unverifiable, with a fixed reason" "$([ "$(r0 reason)" = 'plan base typical exited 1' ]; echo $?)"
reset; : > "$ST/plan.subject"; run > /dev/null
check "a plan error in subject.tf is an error observation of that case" "$(q "$TMP/l.json" '.runs[0].state == "ran" and ([.runs[0].observations.base[] | .error] | all) and (.runs[0].observations.base[0] | has("value") | not)')"
reset; : > "$ST/validate.fail"; run > /dev/null
check "a validate error makes the run unverifiable before any plan" "$([ "$(r0 reason)" = 'validate base exited 1' ] && ! grep -q '^terraform plan' "$ST/log"; echo $?)"
reset; jq '.triggers[0].cases = []' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "a trigger without cases is unverifiable at L1" "$([ "$(r0 reason)" = 'no cases' ]; echo $?)"
reset
trig 'compact(concat(aws_security_group.this[*].id, var.vpc_security_group_ids))' 'concat(aws_security_group.this[*].id, var.vpc_security_group_ids)' "$SG"
jq '.triggers[0].cases[0].inputs |= del(.vpc_security_group_ids)' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "a case that does not name every input is unverifiable" "$([ "$(r0 reason)" = 'a case does not name exactly the inputs' ]; echo $?)"
trig '[]' '["sg-1"]' '[]' default-change '["L1"]' '[{"id":"typical","inputs":{"vpc_security_group_ids":{"value":["a"],"unknown":false,"null":false,"omitted":false}}},{"id":"omitted","inputs":{"vpc_security_group_ids":{"value":null,"unknown":false,"null":false,"omitted":true}}}]'
jq '.triggers[0].address = "var.vpc_security_group_ids"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "a default change evaluates the default only in the omitted case" "$(grep -qx '  value = var.ladder_omit ? (\["sg-1"\]) : local.ladder_in_0' "$RUND/ladder/fixtures/T-001/head/subject.tf" && q "$RUND/ladder/fixtures/T-001/vars/omitted.tfvars.json" '.ladder_omit == true and .ladder_mode_0 == "omitted"' | grep -qx 0 && [ "$(r0 state)" = ran ]; echo $?)"
jq '.triggers[0].address = null' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "an omitted input that is not the default being changed is unverifiable" "$([ "$(r0 reason)" = 'an omitted input that is not the default being changed' ]; echo $?)"
trig 'compact(concat(aws_security_group.this[*].id, var.vpc_security_group_ids))' 'concat(aws_security_group.this[*].id, var.vpc_security_group_ids)' "$SG"
reset; : > "$ST/canary.known"; run > /dev/null
check "a stand-in that plans known makes the control invalid" "$([ "$(r0 state)" = unverifiable ] && [ "$(r0 control)" = invalid ]; echo $?)"
reset; : > "$ST/sensitive"; run > /dev/null
check "a sensitive subject makes the run unverifiable" "$(r0 reason | grep -q '^sensitive subject'; echo $?)"

# --- what the fixture builder refuses
reset
trig 'local.a' 'local.b' '[{"text":"local.a","kind":"local","type":null,"multi":null}]'; run > /dev/null
check "a local reference is unverifiable at L1, before fixture-check" "$([ "$(r0 reason)" = 'local, module, self and other references are unverifiable at L1' ] && ! grep -q '^facts fixture-check' "$ST/log"; echo $?)"
trig 'path.module' 'path.root' '[{"text":"path.module","kind":"path","type":null,"multi":null}]'; run > /dev/null
check "a path reference is unverifiable at L1" "$([ "$(r0 reason)" = 'path and terraform references are unverifiable at L1' ]; echo $?)"
trig 'aws_x.this.arn' 'aws_x.this.arn' '[{"text":"aws_x.this.arn","kind":"resource","type":null,"multi":null}]'; run > /dev/null
check "a reference with no attribute type is unverifiable" "$([ "$(r0 reason)" = 'a resource reference with no attribute type' ]; echo $?)"
trig 'x' '1 }
output "extra" {
  value = 2' '[]'; run > /dev/null
check "an expression that closes its block reaches fixture-check with the manifest" "$(grep -q '^output "extra"' "$RUND/ladder/fixtures/T-001/head/subject.tf" && q "$ST/last-expect.json" '[.files["main.tf"].blocks[] | select(.type == "output") | .labels[0]] == ["canary_ladder_u_0","canary_ladder_ue_0","canary_known"] and .files["subject.tf"].blocks == [{type:"output",labels:["subject"]}]' | grep -qx 0; echo $?)"
trig 'a' 'b' '[]'
jq '.triggers[0].referenced_inputs[0].type = "list(string)) }\nresource \"x\" \"y\" {"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
run > /dev/null
check "a type outside the type grammar is unverifiable" "$([ "$(r0 reason)" = 'an input type is outside the L1 type grammar' ]; echo $?)"
jq '.triggers[0].category = "x\ny z"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "a category outside the word set is reported as other" "$([ "$(r0 reason)" = 'no L1 template for category other' ]; echo $?)"
trig 'x' 'y' '[]' resource-added-or-removed; run > /dev/null
check "a category without an L1 template is unverifiable" "$(r0 reason | grep -q 'no L1 template for category resource-added-or-removed'; echo $?)"
trig 'x' 'y' '[]' wrapper-change '["L3"]'; run > /dev/null
check "a trigger that asks for L3 alone gets no L1 run, and no L3 run without a schema" "$(q "$TMP/l.json" '[.runs[] | [.level, .reason]] == [["L3", "no provider schema"]]')"
trig '' 'count.index' '[{"text":"count.index","kind":"count","type":null,"multi":null}]' wrapper-change '["L1"]' '[{"id":"i0","inputs":{"vpc_security_group_ids":{"value":["a"],"unknown":false,"null":false,"omitted":false},"count.index":{"value":0,"unknown":false,"null":false,"omitted":false}}}]'; run > /dev/null
check "count.index wraps the subject in a counted terraform_data" "$(grep -q "count = var.ladder_count_index + 1" "$RUND/ladder/fixtures/T-001/head/subject.tf" && q "$TMP/l.json" '.runs[0].state == "ran" and .runs[0].observations.base == [] and .runs[0].observations.head[0].value == 0' | grep -qx 0; echo $?)"
echo '{"class":"partial","examples":[{"dir":"examples/a","head":"plan-ok","base":null,"addresses":[]}]}' > "$TMP/cov.json"
trig 'x' 'y' '[]' wrapper-change '["L3"]'; run --coverage "$TMP/cov.json" > /dev/null
check "a coverage object passes into the record" "$(q "$TMP/l.json" '.coverage.class == "partial" and (.coverage.examples | length) == 1')"
# The coverage reaches jq on a descriptor, exactly one JSON value: a file of two values writes no
# record, as --argjson refused it, and one over the argument size limit (1 MiB on macOS, 128 KiB
# for one argument on Linux) passes whole.
cat "$TMP/cov.json" "$TMP/cov.json" > "$TMP/cov2.json"
jq -c '.examples[0].addresses = [range(6000) | "aws_s3_bucket.b\(.)_" + ("x" * 180)]' "$TMP/cov.json" > "$TMP/covbig.json"
t_cov_ladder() { # the ladder-pass.sh to run
  local s=0
  reset; trig 'x' 'y' '[]' wrapper-change '["L3"]'; rm -f "$TMP/l.json"
  bash "$1" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" --coverage "$TMP/cov2.json" > "$TMP/run.out" 2>&1 && s=1
  grep -q 'cannot write' "$TMP/run.out" && [ ! -e "$TMP/l.json" ] || s=1
  reset; trig 'x' 'y' '[]' wrapper-change '["L3"]'; rm -f "$TMP/l.json"
  bash "$1" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" --coverage "$TMP/covbig.json" > "$TMP/run.out" 2>&1 || s=1
  [ "$(q "$TMP/l.json" '(.coverage.examples[0].addresses | length) == 6000')" = 0 ] || s=1
  return "$s"
}
t_cov_ladder "$LP"; check "a coverage file of two values writes no record, one over the argument size limit passes whole" $?
for m in 's/^ONE=\x27def one: [^\n]*$/ONE=\x27def one: .[0];\x27/' \
  's/--slurpfile cov <\(printf \x27%s\x27 "\$COVJ"\)/--argjson cov "\$COVJ"/; s/\(\$cov \| one\) as \$cov \| //'; do
  rm -rf "$TMP/cmut"; mkdir -p "$TMP/cmut"; cp -R "$REF"/. "$TMP/cmut/"; perl -pi -e "$m" "$TMP/cmut/ladder-pass.sh"
  t_cov_ladder "$TMP/cmut/ladder-pass.sh" > /dev/null 2>&1; st=$?
  check "the coverage mutation $m is caught" "$( ! cmp -s "$LP" "$TMP/cmut/ladder-pass.sh" && [ "$st" != 0 ]; echo $?)"
done
rm -rf "$TMP/cmut"

# --- dynamic blocks: L1 on the for_each expression, never when only the content changed
reset; trig 'var.vpc_security_group_ids' 'var.vpc_security_group_ids' '[]' dynamic-block-change; jq '.triggers[0].for_each_only = true' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "a dynamic block whose for_each is unchanged is unverifiable, no fixture" "$([ "$(r0 reason)" = 'the for_each is unchanged; the change is in the content' ] && ! grep -q '^facts fixture-' "$ST/log"; echo $?)"
reset; trig 'var.vpc_security_group_ids' 'compact(var.vpc_security_group_ids)' '[]' dynamic-block-change; run > /dev/null
check "a dynamic block the classifier does not mark for_each_only is unverifiable, no fixture" "$([ "$(r0 reason)" = 'the dynamic block changed beyond its for_each' ] && ! grep -q '^facts fixture-' "$ST/log"; echo $?)"
reset; trig 'var.vpc_security_group_ids' 'compact(var.vpc_security_group_ids)' '[]' dynamic-block-change; jq '.triggers[0].for_each_only = true' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run > /dev/null
check "a dynamic block's for_each change runs at L1" "$([ "$(r0 level)" = L1 ] && [ "$(r0 state)" = ran ]; echo $?)"

# --- L2: terraform test, plan only, on the instances of a count or for_each meta-argument
CASES2='[{"id":"typical","inputs":{"vpc_security_group_ids":{"value":["a","b"],"unknown":false,"null":false,"omitted":false}}},
  {"id":"empty","inputs":{"vpc_security_group_ids":{"value":[],"unknown":false,"null":false,"omitted":false}}},
  {"id":"unknown","inputs":{"vpc_security_group_ids":{"value":null,"unknown":true,"null":false,"omitted":false}}}]'
trig2() { # [attribute] [head expression] [cases]: a for_each key change, L1 and L2
  trig 'toset(var.vpc_security_group_ids)' "${2:-toset([for s in var.vpc_security_group_ids : upper(s)])}" '[]' \
    count-for_each-conditional-change '["L1","L2"]' "${3:-$CASES2}"
  jq --arg a "${1:-for_each}" '.triggers[0].address = "aws_security_group_rule.this" | .triggers[0].attribute = $a' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
}
r2() { jq -r "[.runs[] | select(.level == \"L2\")][0].$1" "$TMP/l.json"; }
q2() { q "$TMP/l.json" "[.runs[] | select(.level == \"L2\")][0] | $1"; }
F2="$RUND/ladder/fixtures/T-001-L2"
reset; trig2
check "the L2 run exits 0 with an L1 and an L2 run" "$([ "$(run)" = 0 ] && q "$TMP/l.json" '[.runs[].level] == ["L1","L2"]' | grep -qx 0; echo $?)"
check "L2 ran with a valid control and its fixture hash" "$(q2 '.state == "ran" and .reason == null and .control == "valid" and (.fixture_sha256 | test("^[0-9a-f]{64}$")) and (.observations.fixture.head_tree_sha256 | test("^b{64}$"))')"
check "L2 observes the planned instance keys and values at each revision" "$(q2 '(.observations.base[0] | .case == "typical" and .known and .length == 2 and .value == {a:"a", b:"b"} and .error == false) and (.observations.head[0].value == {A:"A", B:"B"})')"
check "L2 observes no instance as an empty map" "$(q2 '[.observations.base[1], .observations.head[1]] | all(.case == "empty" and .known and .length == 0 and .value == {})')"
check "unknown keys are an error observation at both revisions" "$(q2 '[.observations.base[2], .observations.head[2]] | all(.case == "unknown" and .error and (.known | not) and (has("value") | not))')"
check "fixture-check is asked for level L2 with the manifest, no pins" "$(grep -q 'facts fixture-check .*-L2/base --level L2 --expect .*-L2/expect/base.json --json' "$ST/log" && ! grep -q 'level L2 .*--pins' "$ST/log"; echo $?)"
check "the L2 manifest binds the .tf files and the meta-argument as the single expression" "$(q "$ST/last-expect-L2.json" '(.files | keys) == ["main.tf","subject.tf"] and .files["subject.tf"].blocks == [{type:"resource",labels:["terraform_data","subject"]}] and .files["subject.tf"].single_expressions == [{block:"resource",labels:["terraform_data","subject"],attribute:"for_each"}]')"
check "the side holds the module and one test file whose only run plans" "$([ "$(ls "$F2/head" | tr '\n' ' ')" = "ladder.tftest.hcl main.tf subject.tf " ] && [ "$(cat "$F2/head/ladder.tftest.hcl")" = "$(printf 'run "ladder" {\n  command = plan\n}')" ]; echo $?)"
check "the expression is the for_each, last, with each.value as the input" "$([ "$(sed -n 2,3p "$F2/head/subject.tf")" = "$(printf '  input    = each.value\n  for_each = toset([for s in local.ladder_in_0 : upper(s)])')" ]; echo $?)"
check "terraform test runs per case and side with the case var file, verbose JSON, never plan" "$([ "$(grep -c -- '-json -verbose -no-color -var-file=.*-L2/vars/' "$ST/test-args.log")" = 6 ] && ! grep -q -- '-L2/' "$ST/plan-args.log"; echo $?)"
check "the L2 sandbox is the exec profile" "$(q2 '.observations.sandbox | .proven and (has("profile") | not)')"
reset; trig2 count 'length(var.vpc_security_group_ids) + 1'; run > /dev/null
check "a count change observes the number of instances" "$([ "$(q2 '.state == "ran" and .observations.base[0].value == 2 and .observations.base[1].value == 0 and .observations.base[2].error')" = 0 ] && grep -qx '  count = length(local.ladder_in_0) + 1' "$F2/head/subject.tf"; echo $?)"
reset; trig2 for_each '' "$(printf '%s' "$CASES2" | jq -c '.[:1] + [{id:"null-element", inputs:{vpc_security_group_ids:{value:[null], unknown:false, null:false, omitted:false}}}]')"; run > /dev/null
check "a null set element is the for_each set error observation at both revisions" "$(q2 '.state == "ran" and ([.observations.base[1], .observations.head[1]] | all(.case == "null-element" and .error))')"
reset; trig2; : > "$ST/test.unknownvalue"; run > /dev/null
check "an unknown planned value keeps the instance count as the length, and the value with null there" "$(q2 '.state == "ran" and (.observations.base[0] | (.known | not) and (.wholly_unknown | not) and .length == 2 and .unknown_mask == {a:true, b:true} and .value == {a:null, b:null})')"
reset; trig2; : > "$ST/validate.fail"; run > /dev/null
check "a validate error makes L2 unverifiable before any test" "$([ "$(r2 reason)" = 'validate base exited 1' ] && [ ! -s "$ST/test-args.log" ]; echo $?)"
reset; trig2; : > "$ST/test.othererror"; run > /dev/null
check "any other test error makes L2 unverifiable, with a fixed reason" "$([ "$(r2 reason)" = 'test base typical exited 1' ]; echo $?)"
reset; trig2; : > "$ST/test.noplan"; run > /dev/null
check "a passing test without a plan makes L2 unverifiable" "$([ "$(r2 reason)" = 'test base typical: no plan' ]; echo $?)"
reset; trig2; : > "$ST/test.badjson"; run > /dev/null
check "test output that is not JSON makes L2 unverifiable" "$([ "$(r2 state)" = unverifiable ] && r2 reason | grep -q '^test base typical'; echo $?)"
reset; trig2; : > "$ST/canary.known"; run > /dev/null
check "a stand-in that plans known makes the L2 control invalid" "$([ "$(r2 control)" = invalid ] && r2 reason | grep -q '^canary base'; echo $?)"
reset; trig2; : > "$ST/fc.violation"; run > /dev/null
check "a fixture-check violation stops L2 before any test" "$([ "$(r2 reason)" = 'fixture-check base: expr.reference-denied' ] && [ ! -s "$ST/test-args.log" ]; echo $?)"
reset; trig2 name; run > /dev/null
check "an attribute other than count or for_each has no L2 template" "$([ "$(r2 reason)" = 'no L2 template for attribute name' ]; echo $?)"
reset; trig2 for_each '' "$(printf '%s' "$CASES2" | jq -c '[range(17) as $i | {id:"k\($i)", inputs:.[0].inputs}]')"; run > /dev/null
check "L2 has its own cap of 32 cases: 17 cases at L1 and at L2 both run" "$(q2 '.state == "ran" and (.observations.base | length) == 17')"
reset; trig2 for_each '' "$(printf '%s' "$CASES2" | jq -c '[range(33) as $i | {id:"k\($i)", inputs:.[0].inputs}]')"; run > /dev/null
check "over 32 cases leaves L2 unverifiable" "$([ "$(r2 reason)" = 'over 32 cases' ]; echo $?)"
reset; sed -i.bak 's/^denied ipv6 .*/open ipv6 tcp:x:443 connected/' "$ST/canary.txt"; trig2; run > /dev/null
check "an unproven sandbox leaves L2 unverifiable" "$([ "$(r2 reason)" = 'sandbox unproven' ]; echo $?)"
# The plan-only guard, end to end on a copy whose template asks for apply: refused before any test.
mkdir -p "$TMP/apply"; cp -R "$REF"/. "$TMP/apply/"
perl -0pi -e 's/command = plan/command = apply/' "$TMP/apply/ladder-templates/l1.tf.tmpl"
reset; trig2; bash "$TMP/apply/ladder-pass.sh" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > /dev/null 2>&1
check "a test file with a run that does not plan is refused before terraform test" "$([ "$(r2 reason)" = 'test file base: not plan only' ] && [ ! -s "$ST/test-args.log" ]; echo $?)"
# The guard itself, taken from the script, on test directories of every refused shape.
perl -0777 -ne "print \$1 if /PLANONLY_PL='(.*?)\n'\n/s" "$LP" > "$TMP/planonly.pl"
po() { rm -rf "$TMP/po"; mkdir -p "$TMP/po"; printf '%b' "$1" > "$TMP/po/${2:-t.tftest.hcl}"; [ -n "${3:-}" ] && mkdir -p "$TMP/po/$3"; perl "$TMP/planonly.pl" "$TMP/po"; echo $?; }
check "the guard accepts run blocks that each plan" "$([ "$(po 'run "a" {\n  command = plan\n}\n\nrun "b" {\n  command = plan\n}\n')" = 0 ]; echo $?)"
check "the guard refuses apply, a missing command and a second command" "$([ "$(po 'run "a" {\n  command = apply\n}\n')" = 1 ] && [ "$(po 'run "a" {\n}\n')" = 1 ] && [ "$(po 'run "a" {\n  command = plan\n  command = apply\n}\n')" = 1 ]; echo $?)"
check "the guard refuses anything else in a run or at the top" "$([ "$(po 'run "a" {\n  command = plan\n  variables {\n  }\n}\n')" = 1 ] && [ "$(po 'mock_provider "aws" {\n  source = "x"\n}\nrun "a" {\n  command = plan\n}\n')" = 1 ] && [ "$(po 'run "a" { command = plan }\n')" = 1 ]; echo $?)"
check "the guard refuses a JSON test file, a mock file, a tests directory and no test file" "$([ "$(po '{}' t.tftest.json)" = 1 ] && [ "$(po 'x' m.tfmock.hcl)" = 1 ] && [ "$(po 'run "a" {\n  command = plan\n}\n' t.tftest.hcl tests)" = 1 ] && [ "$(po 'x' main.tf)" = 1 ]; echo $?)"

# --- the lease sweep: only runs whose owner is gone, or ownerless leases past their day
now=$(date +%s)
for x in dead1x alive1 reuse1 noown1 noown2; do mkdir -p "$TMP/runs/pr-review.$x/ladder"; done
dead=99999; while ps -p "$dead" > /dev/null 2>&1; do dead=$((dead - 1)); done
me="$(LC_ALL=C TZ=UTC ps -o lstart= -p $$ | tr -s ' \t' '__' | sed 's/^_//; s/_$//')"
echo "$dead Mon_Jan_1_00:00:00_2024 $((now + 999)) aa" > "$TMP/runs/pr-review.dead1x/ladder/lease"
echo "$$ $me $((now - 999)) aa" > "$TMP/runs/pr-review.alive1/ladder/lease"
echo "$$ Mon_Jan_1_00:00:00_2024 $((now + 999)) aa" > "$TMP/runs/pr-review.reuse1/ladder/lease"
echo "0 - $((now - 10)) aa" > "$TMP/runs/pr-review.noown1/ladder/lease"
echo "0 - $((now + 999)) aa" > "$TMP/runs/pr-review.noown2/ladder/lease"
reset; trig 'x' 'y' '[]' wrapper-change '["L3"]'; run > /dev/null
check "the sweep removes a run whose owner is gone, even before expiry" "$([ ! -e "$TMP/runs/pr-review.dead1x/ladder" ]; echo $?)"
check "the sweep keeps a run whose owner runs, even past expiry" "$([ -d "$TMP/runs/pr-review.alive1/ladder" ]; echo $?)"
check "the sweep removes a run whose owner pid now names another process" "$([ ! -e "$TMP/runs/pr-review.reuse1/ladder" ]; echo $?)"
check "an ownerless lease goes only after its day" "$([ ! -e "$TMP/runs/pr-review.noown1/ladder" ] && [ -d "$TMP/runs/pr-review.noown2/ladder" ]; echo $?)"
# The start time is the same text in any zone or locale: a lease the script wrote for a live
# owner (this shell) under one environment survives a sweep under another; dropping the
# normalization is caught. The leases come from real runs, not from hand-made text.
trig 'x' 'y' '[]' wrapper-change '["L3"]'
lease_env() { # name, env...: a run of the script that writes this shell's lease under that environment
  mkdir -p "$TMP/runs/pr-review.$1/clone"
  env "${@:2}" bash "$LP" run "$TMP/runs/pr-review.$1" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l0.json" --owner-pid "$$" > /dev/null 2>&1
}
lease_env tzutc1 TZ=UTC LC_ALL=C
lease_env tzoth1 TZ=Pacific/Auckland LC_ALL=C
DELOC=de_DE.UTF-8; locale -a 2> /dev/null | grep -Eix 'de_DE\.utf-?8' > /dev/null || { echo "skip the non-C locale checks: $DELOC is not installed"; DELOC=; }
[ -z "$DELOC" ] || lease_env loc1xx TZ=UTC LC_ALL="$DELOC"
mkdir -p "$TMP/runs/pr-review.deadtz/ladder"; echo "$dead Mon_Jan_1_00:00:00_2024 $((now + 999)) aa" > "$TMP/runs/pr-review.deadtz/ladder/lease"
mkdir -p "$TMP/mut"; cp -R "$REF"/. "$TMP/mut/"
perl -pi -e 's/LC_ALL=C TZ=UTC ps/ps/' "$TMP/mut/ladder-pass.sh"
reset; TZ=Asia/Tokyo LC_ALL=C run > /dev/null
check "a lease written under TZ=UTC survives a sweep under another zone" "$([ -d "$TMP/runs/pr-review.tzutc1/ladder" ]; echo $?)"
check "a lease written under another zone survives a sweep under TZ=UTC" "$([ -d "$TMP/runs/pr-review.tzoth1/ladder" ]; echo $?)"
[ -z "$DELOC" ] || check "a lease written under a non-C locale survives a sweep under LC_ALL=C" "$([ -d "$TMP/runs/pr-review.loc1xx/ladder" ]; echo $?)"
check "a lease whose owner is gone is still swept" "$([ ! -e "$TMP/runs/pr-review.deadtz/ladder" ]; echo $?)"
reset; TZ=Asia/Tokyo bash "$TMP/mut/ladder-pass.sh" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > /dev/null 2>&1
check "a sweep without the normalization deletes a live owner's run (mutation caught)" "$([ ! -e "$TMP/runs/pr-review.tzutc1/ladder" ]; echo $?)"
# An empty ps answer for a live pid is not dead: a stub ps answers nothing for lstart.
mkdir -p "$TMP/psstub" "$TMP/runs/pr-review.psempt/ladder"
printf '#!/bin/sh\ncase "$*" in *lstart=*) exit 0 ;; esac\nexec /bin/ps "$@"\n' > "$TMP/psstub/ps"; chmod 755 "$TMP/psstub/ps"
echo "$$ Mon_Jan_1_00:00:00_2024 $((now + 999)) aa" > "$TMP/runs/pr-review.psempt/ladder/lease"
reset; PATH="$TMP/psstub:$PATH" run > /dev/null
check "an empty ps answer for a live owner pid does not sweep its run" "$([ -d "$TMP/runs/pr-review.psempt/ladder" ]; echo $?)"
# A live owner the caller may not signal (kill -0 fails with EPERM) still runs: pid 1, when this
# test is not root, with its real start time, keeps its run; a copy that takes any kill -0
# failure as dead is caught.
if [ "$(id -u)" != 0 ] && [ "$(ps -o uid= -p 1 2> /dev/null | tr -d " ")" != "$(id -u)" ] && p1="$(LC_ALL=C TZ=UTC ps -o lstart= -p 1 2> /dev/null | tr -s ' \t' '__' | sed 's/^_//; s/_$//')" && [ -n "$p1" ]; then
  for x in eperm1 eperm2; do mkdir -p "$TMP/runs/pr-review.$x/ladder"; echo "1 $p1 $((now + 999)) aa" > "$TMP/runs/pr-review.$x/ladder/lease"; done
  reset; run > /dev/null
  check "a live owner pid the caller may not signal does not sweep its run" "$([ -d "$TMP/runs/pr-review.eperm1/ladder" ]; echo $?)"
  mkdir -p "$TMP/mut2"; cp -R "$REF"/. "$TMP/mut2/"
  perl -pi -e 's/^  perl -e .exit\(\(kill\(0.*$/  kill -0 "\$1" 2> \/dev\/null || return 0/' "$TMP/mut2/ladder-pass.sh"
  check "the EPERM mutation applies" "$(grep -q '^  kill -0 "\$1"' "$TMP/mut2/ladder-pass.sh"; echo $?)"
  reset; bash "$TMP/mut2/ladder-pass.sh" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > /dev/null 2>&1
  check "a sweep that takes EPERM as dead deletes that run (mutation caught)" "$([ ! -e "$TMP/runs/pr-review.eperm2/ladder" ]; echo $?)"
else echo "skip the EPERM owner checks: running as root, pid 1 is ours or has no start time"; fi

# --- the budget, taken from the script: each timeout is clipped to what is left
eval "$(sed -n '/^left() {/,/^}/p' "$LP")"
L1_BUDGET=600; START=$(( $(date +%s) - 590 ))
check "a timeout is clipped to the budget left" "$(t=$(left 120) && [ "$t" -le 10 ] && [ "$t" -ge 9 ]; echo $?)"
START=$(( $(date +%s) - 600 ))
check "no budget left refuses the command" "$(! left 60 > /dev/null; echo $?)"

# --- the runner, taken from the script: timeout, cap, process group, closed descriptors
perl -0777 -ne "print \$1 if /RUN_PL='(.*?)\n'\n/s" "$LP" > "$TMP/run.pl"
rp() { perl "$TMP/run.pl" "$TMP" "$1" "$2" 2097152 "$TMP/r.out" 131072 "${@:3}"; echo $?; }
check "the runner passes the exit status" "$([ "$(rp 10 1000 sh -c 'exit 3')" = 3 ]; echo $?)"
check "the runner stops a command at its timeout" "$([ "$(rp 1 1000 sleep 30)" = 124 ]; echo $?)"
check "the runner stops a command at its output cap" "$([ "$(rp 10 1000 sh -c 'while :; do echo xxxxxxxxxxxxxxxx; done')" = 125 ] && [ "$(wc -c < "$TMP/r.out" | tr -d ' ')" -le 1000 ]; echo $?)"
rover() { [ "$(rp 10 1000 sh -c 'head -c 1200 /dev/zero')" = 125 ] && [ "$(rp 10 1000 sh -c 'head -c 610 /dev/zero; head -c 610 /dev/zero >&2')" = 125 ] && [ "$(rp 10 1000 sh -c 'head -c 500 /dev/zero; head -c 500 /dev/zero >&2')" = 125 ] && [ "$(rp 10 1000 sh -c 'head -c 500 /dev/zero; head -c 499 /dev/zero >&2')" = 0 ]; }
rover; check "the runner refuses output that reaches the cap of a command that ended at once, both streams counted together" $?
# Output an earlier command left at the same path is not this one's: a child held back before it opens its files
rstale() { sed 's/^  setpgid(0, \$anchor) or/  select undef, undef, undef, 0.4; setpgid(0, $anchor) or/' "$1" > "$TMP/run.pl"; head -c 900 /dev/zero > "$TMP/r.out"; cp "$TMP/r.out" "$TMP/r.out.err"; [ "$(rp 10 1000 true)" = 0 ]; }
cp "$TMP/run.pl" "$TMP/run.keep"
rstale "$TMP/run.keep"; check "the runner does not count what an earlier command left at its output path" "$([ $? = 0 ] && ! cmp -s "$TMP/run.keep" "$TMP/run.pl"; echo $?)"
grep -v '^for my \$f (.*open my \$h' "$TMP/run.keep" > "$TMP/run.old"; check "the mutation that leaves it there is caught" "$(! cmp -s "$TMP/run.keep" "$TMP/run.old" && ! rstale "$TMP/run.old"; echo $?)"
grep -v '^\$rc = 125 if ' "$TMP/run.keep" > "$TMP/run.pl"; check "the mutation that looks at the cap only while the command runs is caught" "$(! cmp -s "$TMP/run.keep" "$TMP/run.pl" && ! rover; echo $?)"
perl -pe 's/\(-s \$out \/\/ 0\) \+ \(-s "\$out\.err" \/\/ 0\) >= \$cap/(-s \$out \/\/ 0) >= \$cap || (-s "\$out.err" \/\/ 0) >= \$cap/' "$TMP/run.keep" > "$TMP/run.pl"
check "the mutation that counts each stream alone is caught" "$(! cmp -s "$TMP/run.keep" "$TMP/run.pl" && ! rover; echo $?)"
sed '/^my \$over = /s/>= \$cap/> $cap/' "$TMP/run.keep" > "$TMP/run.pl"; check "the mutation that lets output of the cap's exact size pass is caught" "$(! cmp -s "$TMP/run.keep" "$TMP/run.pl" && ! rover; echo $?)"
cp "$TMP/run.keep" "$TMP/run.pl"
rp 10 1000 sh -c "sleep 30 & echo \$! > '$TMP/gc.pid'; exit 0" > /dev/null
check "the runner kills what the command left in its group" "$(sleep 0.3; ! ps -p "$(cat "$TMP/gc.pid")" > /dev/null 2>&1; echo $?)"
exec 7> "$TMP/fd7"
rp 10 1000 sh -c 'ls /dev/fd/ 2> /dev/null; [ -e /proc/self/fd/7 ] || [ -e /dev/fd/7 ] && echo has7' > /dev/null
exec 7>&-
check "the runner closes inherited descriptors" "$(! grep -q has7 "$TMP/r.out"; echo $?)"
rfs() { perl "$TMP/run.pl" "$TMP" 10 100000 2097152 "$TMP/r.out" 2 sh -c "head -c $1 /dev/zero > '$TMP/big'" > /dev/null; echo $?; }
check "the file size limit counts 1024-byte blocks" "$([ "$(rfs 2048)" = 0 ] && [ "$(rfs 2049)" != 0 ] && [ "$(wc -c < "$TMP/big" | tr -d ' ')" -le 2048 ]; echo $?)"
rp 10 1000 perl -MPOSIX -e 'my $p = fork; if ($p) { open my $f, ">", shift; print $f $p; close $f; sleep 1; exit 0 } POSIX::setsid(); sleep 30' "$TMP/ss.pid" > /dev/null
check "the runner kills a descendant that left the group with setsid" "$(sleep 0.3; ! ps -p "$(cat "$TMP/ss.pid")" > /dev/null 2>&1; echo $?)"
# A runner killed itself, as an interrupted caller kills it: its anchor ends the group.
orphan() { # runner program: 0 when its command is gone within 3 seconds of the runner's death
  rm -f "$TMP/or.pid"
  perl "$1" "$TMP" 30 1000 2097152 "$TMP/or.txt" 65536 perl -e 'open my $f, ">", shift; print $f $$; close $f; sleep 20' "$TMP/or.pid" & local r=$! n=0 c
  while [ ! -s "$TMP/or.pid" ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  c="$(cat "$TMP/or.pid")"; kill -KILL "$r"; wait "$r" 2> /dev/null; sleep 3
  ! ps -p "$c" > /dev/null 2>&1 || { kill -KILL "$c"; return 1; }
}
check "a killed runner leaves no command behind" "$(orphan "$TMP/run.pl"; echo $?)"
perl -pe 's/while \(1\) \{ sleep 1; kill "KILL", 0 if getppid != \$pp \}/sleep 1 for 1 .. 20/' "$TMP/run.pl" > "$TMP/run-anchor.pl"
check "runner self-check: an anchor that outlives the runner is caught" "$(! cmp -s "$TMP/run.pl" "$TMP/run-anchor.pl" && ! orphan "$TMP/run-anchor.pl" 2> /dev/null; echo $?)"
# The provider sweep: a process whose executable lies under LADDER_SWEEP dies, however it
# was started; here a double fork that leaves the tree before any poll can see it.
mkdir -p "$TMP/sw"
if [ "$OS" = linux ]; then cp /bin/sleep "$TMP/sw/sleep"
elif command -v cc > /dev/null 2>&1; then printf '#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n' > "$TMP/sw/s.c" && cc -o "$TMP/sw/sleep" "$TMP/sw/s.c" 2> /dev/null; fi
if [ -x "$TMP/sw/sleep" ]; then
  rc="$(LADDER_SWEEP="$TMP/none:$TMP/sw" rp 10 1000 perl -MPOSIX -e 'fork and exit; POSIX::setsid(); fork and exit; exec $ARGV[0], 30' "$TMP/sw/sleep")"
  check "the runner kills a process run from the provider tree that left its tree" "$(sleep 0.3; [ "$rc" = 0 ] && ! ps -A -o comm= | grep -qF "$TMP/sw/sleep"; echo $?)"
else
  echo "skip the provider sweep check: no C compiler to build a test binary"
fi

# --- acquisition with a stubbed curl
case "$(uname -m)" in arm64|aarch64) M=arm64 ;; *) M=amd64 ;; esac
PLAT="${OS}_$M"
printf 'zip bytes\n' > "$ST/zip"
SUM="$(perl -MDigest::SHA -e 'print Digest::SHA->new(256)->addfile(shift)->hexdigest' "$ST/zip")"
pins() { # sha256 [host]
  jq -n --arg p "$PLAT" --arg s "$1" --arg h "${2:-releases.hashicorp.com}" '{schema_version:1, artifact_hosts:["releases.hashicorp.com"],
    providers:[{source:"registry.terraform.io/hashicorp/random", version:"3.7.2",
      platforms:{($p):{url:"https://\($h)/terraform-provider-random/3.7.2/r.zip", sha256:$s}}}]}' > "$TMP/pins.json"
}
echo '{"format_version":"1.0","provider_schemas":{"registry.terraform.io/hashicorp/random":{}}}' > "$ST/schema.json"
mkdir -m 700 "$TMP/cache"
acq() { bash "$LP" acquire "$RUND" --pins "$TMP/pins.json" --cache "$TMP/cache" --schema-out "$TMP/schema.json" > "$TMP/acq.out" 2>&1; echo $?; }
reset; pins "$SUM"
check "acquisition succeeds with a matching pin" "$([ "$(acq)" = 0 ] && q "$TMP/schema.json" '.provider_schemas | has("registry.terraform.io/hashicorp/random")' | grep -qx 0; echo $?)"
check "curl reads no configuration, refuses redirects and other protocols" "$(grep -q '^-q --proto =https --max-redirs 0 ' "$ST/curl.log"; echo $?)"
check "the mirror holds the verified zip, read-only" "$(f="$RUND/ladder/mirror/registry.terraform.io/hashicorp/random/terraform-provider-random_3.7.2_$PLAT.zip"; [ -f "$f" ] && [ ! -w "$f" ]; echo $?)"
check "the pins land in the next record" "$(trig 'x' 'y' '[]' wrapper-change '["L3"]'; run > /dev/null; q "$TMP/l.json" '.pins == [{source:"registry.terraform.io/hashicorp/random", version:"3.7.2", sha256:"'"$SUM"'"}]')"
rm -f "$TMP/cache"/*.zip; reset; pins "$(printf '0%.0s' {1..64})"
check "a hash mismatch fails acquisition and keeps nothing" "$([ "$(acq)" = 1 ] && grep -q 'sha256 mismatch' "$TMP/acq.out" && ! compgen -G "$TMP/cache/*.zip*" > /dev/null; echo $?)"
pins "$SUM" evil.example.com
check "a URL on a host outside the pin list is refused" "$([ "$(acq)" = 2 ]; echo $?)"
pins "$SUM"; chmod 755 "$TMP/cache"
check "a cache that is not mode 0700 is refused" "$([ "$(acq)" = 1 ]; echo $?)"
chmod 700 "$TMP/cache"
check "the schema is cached across runs, keyed by the pins and the terraform binary" \
  "$(n="$(compgen -G "$TMP/cache/schema-*.json" | wc -l | tr -d ' ')"; [ "$n" = 1 ] && q "$(compgen -G "$TMP/cache/schema-*.json")" '.provider_schemas | has("registry.terraform.io/hashicorp/random")' | grep -qx 0; echo $?)"
echo '{"format_version":"1.0","provider_schemas":{"registry.terraform.io/hashicorp/other":{}}}' > "$ST/schema.json"
check "a later acquisition reads the cached schema in place of the schema step" \
  "$([ "$(acq)" = 0 ] && q "$TMP/schema.json" '.provider_schemas | has("registry.terraform.io/hashicorp/random")' | grep -qx 0; echo $?)"
cp "$ST/schema.json" "$(compgen -G "$TMP/cache/schema-*.json")"
check "a cached schema that fails the check is not read; the schema step runs and fails it" \
  "$([ "$(acq)" = 1 ] && grep -q 'exactly the pinned' "$TMP/acq.out"; echo $?)"
rm -f "$TMP/cache"/schema-*.json
check "a schema that does not name exactly the pinned providers fails" "$([ "$(acq)" = 1 ] && grep -q 'exactly the pinned' "$TMP/acq.out"; echo $?)"

# --- L3 with a stubbed aws provider: the curated aws_rds_cluster fixture
FX="$REF/ladder-fixtures/aws_rds_cluster/aws-6.70.0"
jq -n --arg p "$PLAT" --arg s "$SUM" '{schema_version:1, artifact_hosts:["releases.hashicorp.com"],
  providers:[{source:"registry.terraform.io/hashicorp/aws", version:"6.70.0",
    platforms:{($p):{url:"https://releases.hashicorp.com/terraform-provider-aws/6.70.0/a.zip", sha256:$s}}}]}' > "$TMP/pins.json"
FXD="$REF/ladder-fixtures/aws_db_instance/aws-6.70.0"
schema_aws() { jq -n --slurpfile r "$FX/resource-schema.json" --slurpfile d "$FXD/resource-schema.json" '{format_version:"1.0", provider_schemas:{"registry.terraform.io/hashicorp/aws":{resource_schemas:{aws_rds_cluster:$r[0], aws_db_instance:$d[0]}}}}' > "$ST/schema.json"; }
reset; schema_aws
check "acquisition of the aws pin succeeds" "$([ "$(acq)" = 0 ]; echo $?)"
PV="$RUND/ladder/providers"
check "the provider tree leaves scratch read-only, with a manifest of every entry" "$([ -f "$PV/.ladder-sentinel" ] && [ ! -w "$PV/.ladder-sentinel" ] && [ ! -e "$RUND/ladder/scratch" ] && grep -Eq "^file\+x [0-9a-f]{64} registry.terraform.io/hashicorp/aws/6.70.0/${PLAT}/terraform-provider-aws_v6.70.0_x5\$" "$RUND/ladder/providers.manifest"; echo $?)"
check "the provider configuration runs the pinned source from the tree, never direct" "$(grep -qF "\"registry.terraform.io/hashicorp/aws\" = \"$PV/registry.terraform.io/hashicorp/aws/6.70.0/$PLAT\"" "$RUND/ladder/etc/provider.tfrc" && grep -q filesystem_mirror "$RUND/ladder/etc/provider.tfrc" && ! grep -q direct "$RUND/ladder/etc/provider.tfrc"; echo $?)"
cp "$TMP/schema.json" "$TMP/aws-schema.json"
K='{"value":["a"],"unknown":false,"null":false,"omitted":false}'
CASES3="[{\"id\":\"typical\",\"inputs\":{\"vpc_security_group_ids\":$K,\"aws_security_group.this[*].id\":{\"value\":[null],\"unknown\":false,\"null\":false,\"omitted\":false,\"unknown_elements\":[0]}}},
  {\"id\":\"empty\",\"inputs\":{\"vpc_security_group_ids\":{\"value\":[],\"unknown\":false,\"null\":false,\"omitted\":false},\"aws_security_group.this[*].id\":{\"value\":[null],\"unknown\":false,\"null\":false,\"omitted\":false,\"unknown_elements\":[0]}}},
  {\"id\":\"known\",\"inputs\":{\"vpc_security_group_ids\":$K,\"aws_security_group.this[*].id\":$K}}]"
trig3() { # [cases-json] [base expression]: the pull request 556 unknown propagation trigger, L1 and L3
  trig "${2-compact(concat(aws_security_group.this[*].id, var.vpc_security_group_ids))}" 'concat(aws_security_group.this[*].id, var.vpc_security_group_ids)' \
    "${SG3:-$SG}" unknown-propagation-candidate '["L1","L3"]' "${1:-$CASES3}"
  jq '.triggers[0].address = "aws_rds_cluster.this" | .triggers[0].attribute = "vpc_security_group_ids"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
}
r3() { jq -r "[.runs[] | select(.level == \"L3\")][0].$1" "$TMP/l.json"; }
q3() { q "$TMP/l.json" "[.runs[] | select(.level == \"L3\")][0] | $1"; }
reset; trig3
check "the L3 run exits 0 with an L1 and an L3 run" "$([ "$(run --schema "$TMP/aws-schema.json")" = 0 ] && q "$TMP/l.json" '[.runs[].level] == ["L1","L3"]' | grep -qx 0; echo $?)"
check "L3 ran with a valid control and its fixture hash" "$(q3 '.state == "ran" and .reason == null and .control == "valid" and (.fixture_sha256 | test("^[0-9a-f]{64}$"))')"
check "L3 observes the cases with an unknown input, the control case apart" "$(q3 '[.observations.base[].case] == ["typical","empty"] and [.observations.head[].case] == ["typical","empty"]')"
check "base: no change planned, the prior value kept" "$(q3 '.observations.base[] | select(.case == "empty") | .action == "no-op" and .known and .unchanged_vs_prior == true and .value == ["sg-0old0000000000000"]')"
check "head: the attribute is known after apply" "$(q3 '.observations.head[] | select(.case == "empty") | .action == "update" and .known == false and .wholly_unknown and .unchanged_vs_prior == null and (has("value") | not)')"
check "the control case, its action and the library are recorded" "$(q3 '.observations.fixture | .control == {case:"known", action:"update", baseline:true} and .library == "aws_rds_cluster/aws-6.70.0" and (.prior_sha256 | test("^[0-9a-f]{64}$")) and (.base_tree_sha256 | test("^b{64}$"))')"
check "the L3 sandbox is the proven provider profile" "$(q3 '.observations.sandbox | .profile == "provider" and .proven')"
check "fixture-check runs at L3 for the curated type, with the pins" "$(grep -q 'facts fixture-check .*-L3/base --level L3 --resource aws_rds_cluster --pins .*/fc-pins.json --expect .*-L3/expect/base.json --json' "$ST/log" && q "$RUND/ladder/etc/fc-pins.json" '.providers == [{source:"registry.terraform.io/hashicorp/aws", version:"6.70.0"}]' | grep -qx 0; echo $?)"
check "the L3 manifest names the provider blocks and the target attribute as the single expression" "$(q "$ST/last-expect-L3.json" '(.files["main.tf"].blocks[:2] == [{type:"terraform",labels:[]},{type:"provider",labels:["aws"]}]) and .files["subject.tf"].blocks == [{type:"resource",labels:["aws_rds_cluster","this"]}] and .files["subject.tf"].single_expressions == [{block:"resource",labels:["aws_rds_cluster","this"],attribute:"vpc_security_group_ids"}]')"
check "the expression is the last argument of the resource under test" "$(tail -2 "$RUND/ladder/fixtures/T-001-L3/base/subject.tf" | head -1 | grep -qx '  vpc_security_group_ids = compact(concat(local.ladder_in_1, local.ladder_in_0))'; echo $?)"
check "every L3 plan reads the prior state copy in scratch, without refresh" "$([ "$(grep -c -- '-state=.*/ladder/scratch/prior.tfstate ' "$ST/plan-args.log")" = 5 ] && [ "$(grep -- '-state=' "$ST/plan-args.log" | grep -vc -- '-refresh=false')" = 0 ]; echo $?)"
if [ "$OS" = darwin ]; then
  check "the provider profile adds read and exec of the tree and unix sockets in its own directory only" "$(grep -qF "(allow process-exec (subpath \"$PV\"))" "$ST/last.sb" && grep -q '(allow network\* (local unix-socket (subpath "/private/tmp/ladder\.' "$ST/last.sb" && grep -q '(deny network\*)' "$ST/last.sb" && grep -qF "(deny file-write* (subpath \"$PV\"))" "$ST/last.sb"; echo $?)"
else
  check "bwrap binds the provider tree read-only and puts TMPDIR on its tmpfs" "$(grep -q -- "--ro-bind $PV $PV" "$ST/sbx.log" && grep -q -- '--setenv TMPDIR /ladder-tmp' "$ST/sbx.log"; echo $?)"
fi
reset; trig3; run > /dev/null
check "no schema: L3 is unverifiable and L1 still runs" "$([ "$(r3 reason)" = "no provider schema" ] && q "$TMP/l.json" '.runs[0].state == "ran"' | grep -qx 0; echo $?)"
reset; trig3; : > "$ST/control.bad"; run --schema "$TMP/aws-schema.json" > /dev/null
check "a control that does not match the baseline makes L3 unverifiable, control invalid" "$([ "$(r3 reason)" = "control does not match the baseline" ] && [ "$(r3 control)" = invalid ] && q3 '.observations.base == []' | grep -qx 0; echo $?)"
jq '.provider_schemas[].resource_schemas.aws_rds_cluster.block.attributes.vpc_security_group_ids.type = ["list","string"]' "$TMP/aws-schema.json" > "$TMP/bad-schema.json"
reset; trig3; run --schema "$TMP/bad-schema.json" > /dev/null
check "a schema whose attribute type differs refuses the fixture" "$([ "$(r3 reason)" = "the fixture does not match the provider schema" ]; echo $?)"
reset; trig3 "" ""; run --schema "$TMP/aws-schema.json" > /dev/null
check "an added attribute has no control at L3" "$([ "$(r3 reason)" = "an added attribute has no control" ]; echo $?)"
# An added attribute the classifier gives its null base (base_absent): the control is the
# base null in the all-known case, and both sides are planned.
reset; trig3 "" null; jq '.triggers[0].base_absent = true | .triggers[0].change_kind = "added"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
run --schema "$TMP/aws-schema.json" > /dev/null
check "an added attribute with its null base runs at L1 on both sides" "$(q "$TMP/l.json" '.runs[0] | .level == "L1" and .state == "ran" and .control == "valid" and [.observations.base[].case] == ["typical","empty","known"] and [.observations.head[].case] == ["typical","empty","known"]')"
check "the L1 base subject is the null" "$(grep -qx '  value = null' "$RUND/ladder/fixtures/T-001/base/subject.tf"; echo $?)"
check "an added attribute with its null base has a control at L3" "$(q3 '.state == "ran" and .control == "valid" and .observations.fixture.control.case == "known" and [.observations.base[].case] == ["typical","empty"]')"
check "the L3 base sets the target to the null, last in the resource" "$(tail -2 "$RUND/ladder/fixtures/T-001-L3/base/subject.tf" | head -1 | grep -qx '  vpc_security_group_ids = null'; echo $?)"
# A data source is never planned at L3, with or without the schema and acquisition.
for s in with without; do
  reset; trig3; jq '.triggers[0].address = "data.aws_rds_cluster.this"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
  if [ "$s" = with ]; then run --schema "$TMP/aws-schema.json" > /dev/null; else run > /dev/null; fi
  check "a data source is not planned at L3 ($s a schema), L1 still runs" "$([ "$(r3 reason)" = "a data source is not planned at L3" ] && q3 '.state == "unverifiable" and .observations == {base:[], head:[]}' | grep -qx 0 && q "$TMP/l.json" '.runs[0].state == "ran"' | grep -qx 0 && ! grep -q -- '-L3/' "$ST/log"; echo $?)"
done
reset; trig3 "$(printf '%s' "$CASES3" | jq -c '.[:2]')"; run --schema "$TMP/aws-schema.json" > /dev/null
check "no all-known case leaves L3 without a control" "$([ "$(r3 reason)" = "no all-known case for the control" ]; echo $?)"
reset; trig3; jq '.triggers[0].attribute = "tags"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run --schema "$TMP/aws-schema.json" > /dev/null
check "an attribute outside the fixture's targets is unverifiable" "$([ "$(r3 reason)" = "the attribute is not a target of the fixture" ]; echo $?)"
reset; trig3; jq '.triggers[0].address = "aws_instance.this"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run --schema "$TMP/aws-schema.json" > /dev/null
check "a resource type without a curated fixture is unverifiable" "$([ "$(r3 reason)" = "no curated fixture for aws_instance at the pinned provider" ]; echo $?)"
reset; trig3; jq '.triggers[0].address = "aws_db_instance.this"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; run --schema "$TMP/aws-schema.json" > /dev/null
check "aws_db_instance plans from its own curated fixture, with its control" "$([ "$(q3 '.state == "ran" and .control == "valid" and .observations.fixture.library == "aws_db_instance/aws-6.70.0" and (.observations.base[] | select(.case == "empty") | .action == "no-op" and .unchanged_vs_prior) and (.observations.head[] | select(.case == "empty") | .action == "update" and (.known | not))')" = 0 ] && grep -q 'level L3 --resource aws_db_instance ' "$ST/log"; echo $?)"
reset; trig3 "$(printf '%s' "$CASES3" | jq -c '[range(28) as $i | {id:"k\($i)", inputs:.[2].inputs}] + .')"; run --schema "$TMP/aws-schema.json" > /dev/null
check "L3 takes its own cases, whatever the number of L1 cases" "$(q3 '[.observations.base[].case] == ["typical","empty"]')"
reset; trig3; grep -v 'unix-pt' "$ST/canary.txt" > "$ST/canary.prov"; run --schema "$TMP/aws-schema.json" > /dev/null
check "a provider canary without the plugin socket leaves L3 unverifiable, L1 runs" "$([ "$(r3 reason)" = "sandbox unproven" ] && q3 '.observations.sandbox.reason == "plugin-socket"' | grep -qx 0 && q "$TMP/l.json" '.runs[0].state == "ran"' | grep -qx 0; echo $?)"
reset; trig3; sed 's/^denied unix .*/open unix link connected/' "$ST/canary.txt" > "$ST/canary.prov"; run --schema "$TMP/aws-schema.json" > /dev/null
check "a provider canary that reaches a socket through a link leaves L3 unverifiable" "$([ "$(r3 reason)" = "sandbox unproven" ] && q3 '.observations.sandbox.reason == "canary-leak"' | grep -qx 0; echo $?)"
B3="$PV/registry.terraform.io/hashicorp/aws/6.70.0/$PLAT/terraform-provider-aws_v6.70.0_x5"
chmod u+w "$B3" && echo x >> "$B3" && chmod a-w "$B3"
reset; trig3; run --schema "$TMP/aws-schema.json" > /dev/null
check "a provider tree changed since acquisition leaves L3 unverifiable" "$([ "$(r3 reason)" = "provider tree changed" ] && ! grep -q -- '-state=' "$ST/plan-args.log"; echo $?)"
reset; acq > /dev/null; chmod u+w "$PV"; ln -s /etc "$PV/link"; chmod a-w "$PV"
trig3; run --schema "$TMP/aws-schema.json" > /dev/null
check "a link in the provider tree refuses it" "$([ "$(r3 reason)" = "provider tree changed" ]; echo $?)"
chmod u+w "$PV"; rm -f "$PV/link"; chmod a-w "$PV"; reset; acq > /dev/null

# --- the curated library: every fixture against its schema extract, prior state and template
eval "$(sed -n '/^fixture_schema_ok() {/,/^}/p' "$LP")"
for lib in "$REF"/ladder-fixtures/*/*/; do
  lib="${lib%/}"; name="${lib#"$REF"/ladder-fixtures/}"
  L="$TMP/libchk"; mkdir -p "$L"
  jq -c '.provider | {source, version}' "$lib/fixture.json" > "$L/pins.jsonl"
  SCHEMA="$TMP/libchk/schema.json"
  jq -n --slurpfile f "$lib/fixture.json" --slurpfile r "$lib/resource-schema.json" '{provider_schemas:{($f[0].provider.source):{resource_schemas:{($f[0].resource):$r[0]}}}}' > "$SCHEMA"
  check "$name: the arguments match the provider schema extract" "$(fixture_schema_ok "$lib"; echo $?)"
  check "$name: the prior state holds every attribute of the schema at its version" "$(jq -e --slurpfile f "$lib/fixture.json" --slurpfile r "$lib/resource-schema.json" '.version == 4 and (.resources | length) == 1 and .resources[0].type == $f[0].resource and .resources[0].name == "this" and (.resources[0].instances[0] | .schema_version == $r[0].version and (.attributes | keys) == ((($r[0].block.attributes // {}) + ($r[0].block.block_types // {})) | keys))' "$lib/prior.tfstate" > /dev/null; echo $?)"
  check "$name: the baseline is the prior state without the targets" "$(jq -e --slurpfile f "$lib/fixture.json" --slurpfile p "$lib/prior.tfstate" '.after == ($p[0].resources[0].instances[0].attributes | delpaths([$f[0].targets[] | [.]])) and (.actions | length) > 0' "$lib/baseline.json" > /dev/null; echo $?)"
  check "$name: the template sets the fixture's arguments, the target last" "$(got="$(awk '/^#-- subject/ { s = 1; next } /^#-- / { s = 0 } s && /^  [A-Za-z_]+ += / { print $1 }' "$lib/template.tf.tmpl" | tr '\n' ' ')"; want="$(jq -r '[.arguments | keys[] ] - .targets | join(" ")' "$lib/fixture.json") __ATTR__ "; [ "$got" = "$want" ]; echo $?)"
done
L=; SCHEMA=

# --- probe
reset
check "probe reports a proven sandbox" "$(bash "$LP" probe "$RUND" > "$TMP/p.out" 2>&1 && grep -q "^sandbox proven $SBXNAME" "$TMP/p.out" && grep -q '^terraform 1.9.8' "$TMP/p.out"; echo $?)"
sed -i.bak 's/^denied loopback .*/open loopback tcp:127.0.0.1:9 ECONNREFUSED/' "$ST/canary.txt"
check "probe exits 1 on a leak" "$(bash "$LP" probe "$RUND" > "$TMP/p.out" 2>&1; [ $? = 1 ] && grep -q '^sandbox unproven: leak or fault' "$TMP/p.out"; echo $?)"
# The provider profile is part of the probe: a leak there alone is no proven sandbox
reset; sed 's/^denied unix link .*/open unix link connected/' "$ST/canary.txt" > "$ST/canary.prov"
check "probe exits 1 on a leak of the provider profile alone, and leaves nothing in the run" "$(bash "$LP" probe "$RUND" > "$TMP/p.out" 2>&1; [ $? = 1 ] && grep -q '^sandbox unproven: provider profile: leak or fault: open unix link' "$TMP/p.out" && ! grep -q '^sandbox proven' "$TMP/p.out" && [ ! -e "$RUND/verify" ] && [ ! -e "$RUND/plugin-cache" ]; echo $?)"
# Only exit 0 of the nested validate is a proof, also when it could not write its reason
t_silent() { # script
  local rc; mkdir -p "$TMP/refs"; cp -R "${LP%/*}/." "$TMP/refs/"; sed 's/^  unproven() { .*/  unproven() { exit 3; }/' "$1" > "$TMP/refs/ladder-pass.sh"
  bash "$TMP/refs/ladder-pass.sh" probe "$RUND" > "$TMP/p.out" 2>&1; rc=$?
  [ "$rc" = 1 ] && grep -qx 'sandbox unproven: provider profile: terraform validate of an empty configuration ended with status 3' "$TMP/p.out" && ! grep -q '^sandbox proven' "$TMP/p.out"
}
t_silent "$LP"; check "probe: a nested validate that gives no reason is no proof" $?
sed 's/^  \[ -n "\$WHY" \] || WHY="terraform validate of.*//' "$LP" > "$TMP/pw.sh"; t_silent "$TMP/pw.sh"
check "the mutation that takes an empty reason for a proof is caught" "$([ $? != 0 ] && ! cmp -s "$LP" "$TMP/pw.sh"; echo $?)"
# One owner of the clean-up: an interrupt during the nested validate, a termination, and no socket directory
# leave nothing in /tmp or in the run. The copy notes the exact path of its socket directory.
reset; : > "$TMP/socks"
t_left() { # script, INT, TERM or none (the socket directory cannot be made)
  local p n=0 rc sock=/tmp/ladder.; mkdir -p "$TMP/refs"; cp -R "${LP%/*}/." "$TMP/refs/"; rm -rf "$RUND/verify" "$RUND/plugin-cache"; rm -f "$TMP/nested"
  [ "$2" != none ] || sock="$TMP/no such directory/x."
  SOCK="$sock" MARK="$TMP/nested" perl -pe 's{/tmp/ladder\.}{$ENV{SOCK}}g unless /^#/; s{^  scratch$}{  scratch; if [ "\$CMD" = validate ]; then printf "%s\\n" "\$TMPD" > "$ENV{MARK}"; sleep 15; fi}' "$1" > "$TMP/refs/ladder-pass.sh"
  if [ "$2" = none ]; then
    sed -i.bak 's/sleep 15/:/; s/mktemp -d \(.*no such directory[^)]*\))/mktemp -d "\1")/' "$TMP/refs/ladder-pass.sh"
    bash "$TMP/refs/ladder-pass.sh" probe "$RUND" > "$TMP/p.out" 2>&1; rc=$?; [ "$rc" = 1 ] && [ ! -e "$TMP/nested" ] && grep -q '^sandbox unproven: provider profile: no directory' "$TMP/p.out" || return 2
  else # signals as a terminal gives them: to the whole group, not ignored as in a background job
    perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV' bash "$TMP/refs/ladder-pass.sh" probe "$RUND" > "$TMP/p.out" 2>&1 & p=$!
    while [ ! -s "$TMP/nested" ] && [ $n -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
    [ -s "$TMP/nested" ] || return 2 # it never got there: the case proves nothing
    cat "$TMP/nested" >> "$TMP/socks"
    kill "-$2" -- "-$p"; wait "$p" 2> /dev/null; rc=$?; [ "$rc" != 0 ] && ! grep -q '^sandbox proven' "$TMP/p.out" || return 2
  fi
  { [ "$2" = none ] || [ ! -e "$(cat "$TMP/nested")" ]; } && [ ! -e "$RUND/verify" ] && [ ! -e "$RUND/plugin-cache" ]
}
for how in INT TERM none; do t_left "$LP" $how 2> /dev/null; check "probe: nothing is left behind ($how)" $?; done
sed 's/^  local d; for d in \${OWN\[@\]+.*/  :/' "$LP" > "$TMP/pw.sh"
for how in INT none; do t_left "$TMP/pw.sh" $how 2> /dev/null; check "the mutation without the owner of the clean-up is caught ($how)" "$([ $? = 1 ] && ! cmp -s "$LP" "$TMP/pw.sh"; echo $?)"; done
while IFS= read -r p; do case "$p" in /tmp/ladder.??????) rm -rf -- "$p" ;; esac; done < "$TMP/socks" # what the mutation left
rm -rf "$RUND/verify" "$RUND/plugin-cache"
# A file someone else puts into a directory the probe made stays, and the rest goes
t_foreign() { # script
  cp -R "${LP%/*}/." "$TMP/refs/"; sed 's/^  scratch$/  scratch; [ "$CMD" != validate ] || echo x > "$RUN\/plugin-cache\/foreign"/' "$1" > "$TMP/refs/ladder-pass.sh"
  bash "$TMP/refs/ladder-pass.sh" probe "$RUND" > "$TMP/p.out" 2>&1; grep -q '^sandbox proven' "$TMP/p.out" && [ ! -e "$RUND/verify" ] && [ "$(ls -A "$RUND/plugin-cache" 2> /dev/null)" = foreign ]; }
t_foreign "$LP"; check "probe: a file of another in its plugin cache stays" $?; rm -rf "$RUND/verify" "$RUND/plugin-cache"
sed 's/rmdir -- "$d" 2> \/dev\/null; done/rm -rf -- "$d"; done/' "$LP" > "$TMP/pw.sh"
t_foreign "$TMP/pw.sh"; check "the mutation that removes it is caught" "$([ $? != 0 ] && ! cmp -s "$LP" "$TMP/pw.sh"; echo $?)"; rm -rf "$RUND/verify" "$RUND/plugin-cache"
# validate makes its sentinel in the plugin cache alone: a file of that name in verify is another's
t_foreign_mark() { # script
  cp -R "${LP%/*}/." "$TMP/refs/"; sed 's/^  scratch$/  scratch; [ "$CMD" != validate ] || echo x > "$RUN\/verify\/.ladder-sentinel"/' "$1" > "$TMP/refs/ladder-pass.sh"
  bash "$TMP/refs/ladder-pass.sh" probe "$RUND" > "$TMP/p.out" 2>&1; grep -q '^sandbox proven' "$TMP/p.out" && [ ! -e "$RUND/plugin-cache" ] && [ "$(cat "$RUND/verify/.ladder-sentinel" 2> /dev/null)" = x ]; }
t_foreign_mark "$LP"; check "probe: a marker of another in its verify directory stays" $?; rm -rf "$RUND/verify" "$RUND/plugin-cache"
sed 's/\[ "$d" != "$RUN\/plugin-cache" \] || rm -f/rm -f/' "$LP" > "$TMP/pw.sh"
t_foreign_mark "$TMP/pw.sh"; check "the mutation that removes that marker is caught" "$([ $? != 0 ] && ! cmp -s "$LP" "$TMP/pw.sh"; echo $?)"; rm -rf "$RUND/verify" "$RUND/plugin-cache"
mkdir "$RUND/verify"; bash "$LP" probe "$RUND" > "$TMP/p.out" 2>&1
check "probe: a verify directory that was there stays, with nothing added" "$(grep -q "^sandbox proven" "$TMP/p.out" && [ -d "$RUND/verify" ] && [ -z "$(ls -A "$RUND/verify")" ]; echo $?)"; rm -rf "$RUND/verify"
# A socket path the canary could not check is its own refusal, and a leak beside it still a leak
reset; echo "toolong scratch-bind 118" >> "$ST/canary.txt"; printf 'end canary\n' >> "$ST/canary.txt"; run > /dev/null
check "a socket path too long for the canary is path-too-long, no leak and no proof" "$([ "$(r0 reason)" = "sandbox unproven" ] && q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "path-too-long"' | grep -qx 0; echo $?)"
sed -i.bak 's/^denied ipv6 .*/open ipv6 tcp:x:443 connected/' "$ST/canary.txt"; run > /dev/null
check "a leak beside such a path is a leak" "$(q "$TMP/l.json" '.runs[0].observations.sandbox.reason == "canary-leak"' | grep -qx 0; echo $?)"
# un(), taken from the canary: at the limit of each system the whole path, one byte more a named refusal
unl() { # script, os, length: "whole", "cut" or the line it prints
  { echo 'use Socket qw(pack_sockaddr_un unpack_sockaddr_un); my $os = shift; my $p = "/" . "x" x (shift() - 1); sub line { print join(" ", @_), "\n" }'
    grep '^sub un {' "$1"; echo 'my $a = un("w", $p); exit unless defined $a; my ($b) = unpack_sockaddr_un($a); $b =~ s/\0.*//s; print $b eq $p ? "whole\n" : "cut\n"'; } > "$TMP/un.pl"
  perl "$TMP/un.pl" "$2" "$3" 2> /dev/null
}
unok() { [ "$(unl "$1" darwin 103)" = whole ] && [ "$(unl "$1" darwin 104)" = "toolong w 104" ] && [ "$(unl "$1" linux 108)" = "toolong w 108" ] &&
  case "$OS $(unl "$1" linux 107)" in "linux whole" | "darwin whole" | "darwin cut") ;; *) false ;; esac; } # macOS cannot hold 107 itself
unok "$LP"; check "the canary measures each socket path, 103 bytes on macOS and 107 on Linux" $?
sed 's/ if length(\$p) <= (\$os eq "darwin" ? 103 : 107)//' "$LP" > "$TMP/un-mut.sh"
check "the mutation that lets perl cut a path is caught" "$(! cmp -s "$LP" "$TMP/un-mut.sh" && ! unok "$TMP/un-mut.sh"; echo $?)"
check "every socket address of the canary comes from un()" "$([ "$(grep -c 'pack_sockaddr_un(' "$LP")" = 1 ]; echo $?)"
reset; sed -i.bak 's/^denied loopback .*/open loopback tcp:127.0.0.1:9 ECONNREFUSED/' "$ST/canary.txt"
check "probe exits 1 on a leak, again" "$(bash "$LP" probe "$RUND" > "$TMP/p.out" 2>&1; [ $? = 1 ] && grep -q '^sandbox unproven: leak or fault' "$TMP/p.out"; echo $?)"

# --- the shipped pin file is valid
check "the shipped pin file names pinned https URLs on its hosts" "$(jq -e '.schema_version == 1 and (.artifact_hosts | length) > 0 and all(.providers[].platforms[]; (.url | startswith("https://releases.hashicorp.com/")) and (.sha256 | test("^[0-9a-f]{64}$")))' "$REF/ladder-pins.json" > /dev/null; echo $?)"

# --- the engine's fixture builder: used when mtf-facts lists cmd:fixture-build, FIX_PL otherwise
reset; trig 'local.a' 'local.b' '[{"text":"local.a","kind":"local","type":null,"multi":null}]'; run > /dev/null
[ -n "${LADDER_TEST_FIXTURE_BUILD:-}" ] || check "without cmd:fixture-build the Perl builder runs and mtf-facts builds nothing" "$([ "$(r0 reason)" = 'local, module, self and other references are unverifiable at L1' ] && ! grep -q '^facts fixture-build' "$ST/log"; echo $?)"
reset; touch "$ST/fb.on" "$ST/fb.refuse"; trig 'x' 'y' '[]'; run > /dev/null
grep '^facts fixture-build ' "$ST/log" > "$TMP/fb.log"
check "with cmd:fixture-build a refusal (exit 1) is recorded with its reason, before fixture-check" "$([ "$(r0 reason)" = 'stub refusal' ] && ! grep -q '^facts fixture-check' "$ST/log"; echo $?)"
check "at L1 fixture-build gets the trigger, the template and the fixture directory, no level" "$(grep -Eq -- " --template [^ ]*/ladder-templates/l1\\.tf\\.tmpl --out [^ ]*/fixtures/T-001\$" "$TMP/fb.log"; echo $?)"
reset; touch "$ST/fb.on" "$ST/fb.error"; trig 'x' 'y' '[]'; run > /dev/null
check "with cmd:fixture-build a failure (exit 2) is the fixed reason" "$([ "$(r0 reason)" = 'fixture builder failed' ]; echo $?)"
reset; touch "$ST/fb.on" "$ST/fb.refuse"; trig2; run > /dev/null
check "at L2 fixture-build gets --level L2 and the attribute" "$(grep '^facts fixture-build ' "$ST/log" | grep -Eq -- ' --out [^ ]*/fixtures/T-001-L2 --level L2 --attribute for_each$'; echo $?)"
check "at L2 a refusal is recorded with its reason" "$([ "$(r2 reason)" = 'stub refusal' ]; echo $?)"
reset; touch "$ST/fb.on" "$ST/fb.refuse"; schema_aws; trig3; run --schema "$TMP/aws-schema.json" > /dev/null
check "at L3 fixture-build gets --level L3, the attribute, the resource and its template" "$(grep '^facts fixture-build ' "$ST/log" | grep -Eq -- ' --level L3 --attribute vpc_security_group_ids --resource aws_rds_cluster --resource-template [^ ]*/template\.tf\.tmpl$'; echo $?)"
check "at L3 a refusal is recorded with its reason" "$([ "$(r3 reason)" = 'stub refusal' ]; echo $?)"

# A faulty builder is never taken for a fixture. Nothing the ladder can know is taken from the
# engine's answer: it is derived from the trigger and the builder's own trees (fixbuild), and each
# case below forges one field of an otherwise valid answer, with one mutation of the check. The
# valid answer is the one for the default trigger of trig 'x' 'y' '[]': two cases of one list(string)
# input, its canaries u_0 and ue_0 in both trees.
fbrun() { bash "$1" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > "$TMP/run.out" 2>&1; }
FBF='fixture builder failed'
FBVALID='{"ok":true,"schema_version":1,"wrap":"none","sides":["base","head"],"canaries":["canary_ladder_u_0","canary_ladder_ue_0"],"cases":[
  {"id":"typical","inputs":{"vpc_security_group_ids":{"value":["a"],"unknown":false,"null":false,"omitted":false}},"unknown_inputs":[],"addr":""},
  {"id":"empty","inputs":{"vpc_security_group_ids":{"value":[],"unknown":false,"null":false,"omitted":false}},"unknown_inputs":[],"addr":""}]}'
fbsetup() { # filter: the builder answers the valid object edited by it, for the default trigger
  reset; touch "$ST/fb.on" "$ST/fb.shape"; printf '%s' "$1" > "$ST/fb.shape"; printf '%s' "$FBVALID" > "$ST/fb.valid"; trig 'x' 'y' '[]'
}
sc_forge() { fbsetup "$1"; fbrun "$2"; [ "$(r0 reason)" = "$FBF" ]; }
sc_valid() { fbsetup .; fbrun "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_f_canaries() { sc_forge '.canaries = []' "$1"; }
sc_f_sides() { sc_forge '.sides = ["base"]' "$1"; }
sc_f_inputs() { sc_forge '.cases[0].inputs.vpc_security_group_ids.value = ["b"]' "$1"; }
sc_f_unknown() { sc_forge '.cases[0].unknown_inputs = ["vpc_security_group_ids"]' "$1"; }
sc_f_addr() { sc_forge '.cases[0].addr = "terraform_data.subject[0]"' "$1"; }
sc_f_wrap() { sc_forge '.wrap = "count"' "$1"; }
sc_f_wraplvl() { sc_forge '.wrap = "l2-count"' "$1"; }
sc_f_extra() { sc_forge '.extra = 1' "$1"; }
sc_f_casekey() { sc_forge '.cases[0].extra = 1' "$1"; }
sc_f_schema() { sc_forge '.schema_version = 2' "$1"; }
sc_f_noschema() { sc_forge 'del(.schema_version)' "$1"; }
# ok false on exit 0 is also a failed builder at the caller, so the check of ok has no mutation of its own
sc_f_ok() { sc_forge '.ok = false' "$1"; }
sc_f_ids() { sc_forge '.cases[0].id = "other"' "$1"; }
sc_f_onecase() { sc_forge '.cases = [.cases[0]]' "$1"; }
sc_f_twodocs() { sc_forge '., .' "$1"; }
sc_f_cantrees() { fbsetup .; printf '%s' '["canary_ladder_u_0"]' > "$ST/fb.canhead"; fbrun "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_forge1() { # filter: a refusal edited by it, on exit 1
  reset; touch "$ST/fb.on" "$ST/fb.shape1"; printf '%s' "$1" > "$ST/fb.shape1"; trig 'x' 'y' '[]'; fbrun "$2"; [ "$(r0 reason)" = "$FBF" ]; }
sc_r_empty() { sc_forge1 '.reason = ""' "$1"; }
sc_r_none() { sc_forge1 'del(.reason)' "$1"; }
sc_r_type() { sc_forge1 '.reason = 5' "$1"; }
sc_r_long() { sc_forge1 '.reason = ("x" * 201)' "$1"; }
sc_r_schema() { sc_forge1 '.schema_version = 2' "$1"; }
sc_r_extra() { sc_forge1 '.extra = 1' "$1"; }
sc_r_ok() { sc_forge1 '.ok = true' "$1"; }
sc_r_valid() { reset; touch "$ST/fb.on" "$ST/fb.shape1"; printf '.' > "$ST/fb.shape1"; trig 'x' 'y' '[]'; fbrun "$1"; [ "$(r0 reason)" = 'stub refusal' ]; }
sc_r_twodocs() { reset; touch "$ST/fb.on" "$ST/fb.refuse2"; trig 'x' 'y' '[]'; fbrun "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_exit1ok() { reset; touch "$ST/fb.on" "$ST/fb.exit1ok"; trig 'x' 'y' '[]'; fbrun "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_exit1none() { reset; touch "$ST/fb.on" "$ST/fb.exit1none"; trig 'x' 'y' '[]'; fbrun "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_exit2ok() { reset; touch "$ST/fb.on" "$ST/fb.exit2ok"; trig 'x' 'y' '[]'; fbrun "$1"; [ "$(r0 reason)" = "$FBF" ]; }
# The trigger's own cases: the answer is derived from them, so a list the ladder cannot build an
# answer for (none, over 32, a repeated or unsafe id, a path reference), a count.index or each.key
# reference (the wrap and each case's instance address) and the unknown inputs all come from it.
sc_tc() { # a jq filter for the trigger file, the answer filter, the canaries of the trees, the script
  reset; touch "$ST/fb.on" "$ST/fb.shape"; printf '%s' "$2" > "$ST/fb.shape"; printf '%s' "$FBVALID" > "$ST/fb.valid"; printf '%s' "$3" > "$ST/fb.canlist"
  trig 'x' 'y' '[]'; jq -c "$1" "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"; fbrun "$4"
}
NOIN='.triggers[0] |= (.referenced_inputs = [] | .contextual_ref_details = [] | .contextual_refs = [])'
sc_c_many() { sc_tc "$NOIN | .triggers[0].cases = [range(33) | {id: (\"c\" + tostring), inputs: {}}]" '.canaries = [] | .cases = [range(33) | {id: ("c" + tostring), inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_dup() { sc_tc "$NOIN | .triggers[0].cases = [{id: \"a\", inputs: {}}, {id: \"a\", inputs: {}}]" '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}, {id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_empty() { sc_tc "$NOIN | .triggers[0].cases = []" '.canaries = [] | .cases = []' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_charset() { sc_tc "$NOIN | .triggers[0].cases = [{id: \"bad id\", inputs: {}}]" '.canaries = [] | .cases = [{id: "bad id", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_ok() { sc_tc "$NOIN | .triggers[0].cases = [{id: \"a\", inputs: {}}, {id: \"b\", inputs: {}}]" '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}, {id: "b", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_c_kinds() { sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"path.module\", kind: \"path\"}] | .triggers[0].cases = [{id: \"a\", inputs: {}}]" '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
CNT="$NOIN | .triggers[0].contextual_ref_details = [{text: \"count.index\", kind: \"count\"}] | .triggers[0].cases = [{id: \"a\", inputs: {\"count.index\": {value: 1, unknown: false, \"null\": false, omitted: false}}}]"
sc_c_count() { sc_tc "$CNT" '.canaries = [] | .wrap = "count" | .cases = [{id: "a", inputs: {"count.index": {value: 1, unknown: false, "null": false, omitted: false, unknown_elements: []}}, unknown_inputs: [], addr: "terraform_data.subject[1]"}]' '[]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_c_countaddr() { sc_tc "$CNT" '.canaries = [] | .wrap = "count" | .cases = [{id: "a", inputs: {"count.index": {value: 1, unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[0]"}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
EACH="$NOIN | .triggers[0].contextual_ref_details = [{text: \"each.key\", kind: \"each\"}] | .triggers[0].cases = [{id: \"a\", inputs: {\"each.key\": {value: \"k\", unknown: false, \"null\": false, omitted: false}}}]"
sc_c_each() { sc_tc "$EACH" '.canaries = [] | .wrap = "for_each" | .cases = [{id: "a", inputs: {"each.key": {value: "k", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[\"k\"]"}]' '[]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_c_eachaddr() { sc_tc "$EACH" '.canaries = [] | .wrap = "for_each" | .cases = [{id: "a", inputs: {"each.key": {value: "k", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[k]"}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
UNK="$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"list(string)\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: null, unknown: true, \"null\": false, omitted: false}}}, {id: \"b\", inputs: {v: {value: [\"x\"], unknown: false, \"null\": false, omitted: false, unknown_elements: [0]}}}]"
UNKANS='.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: null, unknown: true, "null": false, omitted: false}}, unknown_inputs: ["v"], addr: ""}, {id: "b", inputs: {v: {value: ["x"], unknown: false, "null": false, omitted: false, unknown_elements: [0]}}, unknown_inputs: ["v"], addr: ""}]'
sc_c_unk() { sc_tc "$UNK" "$UNKANS" '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_c_unkforged() { sc_tc "$UNK" "$UNKANS | .cases[1].unknown_inputs = []" '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
# Round 4: a case the builder must not drop, canaries derived from the inputs, refusals FIX_PL makes
# that the answer cannot show, and states checked key by key.
SK='"null": false, omitted: false'
sc_c_count10() { # count.index 1 and 10: FIX_PL refuses 10, so no answer is expected and a one-case answer is no answer
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"count.index\", kind: \"count\"}] | .triggers[0].cases = [{id: \"a\", inputs: {\"count.index\": {value: 1, unknown: false, $SK}}}, {id: \"b\", inputs: {\"count.index\": {value: 10, unknown: false, $SK}}}]" \
    '.canaries = [] | .wrap = "count" | .cases = [{id: "a", inputs: {"count.index": {value: 1, unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[1]"}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_countunk() { # an unknown count.index
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"count.index\", kind: \"count\"}] | .triggers[0].cases = [{id: \"a\", inputs: {\"count.index\": {value: 3, unknown: true, \"null\": false, omitted: false}}}]" \
    '.canaries = [] | .wrap = "count" | .cases = [{id: "a", inputs: {"count.index": {value: 3, unknown: true, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[3]"}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_eachnull() { # an each.key whose value is null
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"each.key\", kind: \"each\"}] | .triggers[0].cases = [{id: \"a\", inputs: {\"each.key\": {value: null, unknown: false, $SK}}}]" \
    '.canaries = [] | .wrap = "for_each" | .cases = [{id: "a", inputs: {"each.key": {value: null, unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[\"null\"]"}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_nocanary() { # inputs but no canary in the answer or the trees
  fbsetup '.canaries = []'; printf '[]' > "$ST/fb.canlist"; fbrun "$1"; [ "$(r0 reason)" = "$FBF" ]; }
SCAL="$NOIN | .triggers[0].referenced_inputs = [{name: \"s\", type: \"string\"}] | .triggers[0].cases = [{id: \"a\", inputs: {s: {value: \"x\", unknown: false, $SK}}}]"
SCANS='.cases = [{id: "a", inputs: {s: {value: "x", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]'
sc_c_scalar() { # a scalar input has no element canary
  sc_tc "$SCAL" ".canaries = [\"canary_ladder_u_0\", \"canary_ladder_ue_0\"] | $SCANS" '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_scalarok() { sc_tc "$SCAL" ".canaries = [\"canary_ladder_u_0\"] | $SCANS" '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
LV='{name: "v", type: "list(string)"}'
sc_c_keyset() { # a case that does not name exactly the inputs
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [$LV] | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_refs() { # contextual references without their details
  sc_tc "$NOIN | .triggers[0].contextual_refs = [\"aws_x.y.id\"] | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_omit1() { # an omitted input that is not the default being changed
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [$LV] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: null, unknown: false, \"null\": false, omitted: true}}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: null, unknown: false, "null": false, omitted: true}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_omitwrap() { # a default change in a counted context
  sc_tc "$NOIN | .triggers[0].category = \"default-change\" | .triggers[0].address = \"var.v\" | .triggers[0].referenced_inputs = [$LV] | .triggers[0].contextual_ref_details = [{text: \"count.index\", kind: \"count\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: null, unknown: false, \"null\": false, omitted: true}, \"count.index\": {value: 0, unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .wrap = "count" | .cases = [{id: "a", inputs: {v: {value: null, unknown: false, "null": false, omitted: true}, "count.index": {value: 0, unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: "terraform_data.subject[0]"}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_c_omitl2() { # a default change at L2
  reset; touch "$ST/fb.on" "$ST/fb.shape"; printf '%s' '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {vpc_security_group_ids: {value: null, unknown: false, "null": false, omitted: true}}, unknown_inputs: [], addr: ""}]' > "$ST/fb.shape"
  printf '%s' "$FBVALID" > "$ST/fb.valid"; printf '%s' '["canary_ladder_u_0", "canary_ladder_ue_0"]' > "$ST/fb.canlist"
  trig2; jq -c '.triggers[0] |= (.category = "default-change" | .address = "var.vpc_security_group_ids" | .contextual_ref_details = [] | .contextual_refs = []
    | .cases = [{id: "a", inputs: {vpc_security_group_ids: {value: null, unknown: false, "null": false, omitted: true}}}])' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
  fbrun "$1"; [ "$(r2 reason)" = "$FBF" ]; }
sc_c_badstate() { # a trigger input state with a key of its own
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [$LV] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, $SK, extra: 1}}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: [], unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_f_nullstate() { sc_forge '.cases[0].inputs.vpc_security_group_ids.unknown = null' "$1"; }
sc_f_statekey() { sc_forge '.cases[0].inputs.vpc_security_group_ids.extra = 1' "$1"; }
sc_c_big() { # 32 cases of 10 KB: the expected answer is far beyond one argument
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"s\", type: \"string\"}] | .triggers[0].cases = [range(32) | {id: (\"c\" + tostring), inputs: {s: {value: (\"x\" * 10000), unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [range(32) | {id: ("c" + tostring), inputs: {s: {value: ("x" * 10000), unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
# Round 5: refusals FIX_PL makes that the derived answer must make too, and two tolerances it shares.
sc_g_type() { # an input type outside the L1 type grammar
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"bogus\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: \"x\", unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [{id: "a", inputs: {v: {value: "x", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_typeopen() { # a type that does not close
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"list(string\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: [], unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_typeok() { # an object type with an optional member is inside the grammar
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"object({a = string, b = optional(list(string))})\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: {a: \"x\"}, unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [{id: "a", inputs: {v: {value: {a: "x"}, unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_g_reftype() { # a reference with a type outside the grammar
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"aws_x.y.arn\", kind: \"resource\", type: \"bogus\"}] | .triggers[0].cases = [{id: \"a\", inputs: {\"aws_x.y.arn\": {value: \"x\", unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [{id: "a", inputs: {"aws_x.y.arn": {value: "x", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_idnum() { # an .id reference whose type is not a string
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"aws_x.y.id\", kind: \"resource\", type: 5}] | .triggers[0].cases = [{id: \"a\", inputs: {\"aws_x.y.id\": {value: \"x\", unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [{id: "a", inputs: {"aws_x.y.id": {value: "x", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_idfallback() { # an .id reference with no type is a string
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"aws_x.y.id\", kind: \"resource\", type: null}] | .triggers[0].cases = [{id: \"a\", inputs: {\"aws_x.y.id\": {value: \"x\", unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [{id: "a", inputs: {"aws_x.y.id": {value: "x", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_g_notype() { # an attribute other than id with no type has no type to build
  sc_tc "$NOIN | .triggers[0].contextual_ref_details = [{text: \"aws_x.y.arn\", kind: \"resource\", type: null}] | .triggers[0].cases = [{id: \"a\", inputs: {\"aws_x.y.arn\": {value: \"x\", unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0"] | .cases = [{id: "a", inputs: {"aws_x.y.arn": {value: "x", unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0"]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_long() { # an expression over 16 KiB
  sc_tc "$NOIN | .triggers[0].base_expr = (\"x\" * 16385) | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_longok() { sc_tc "$NOIN | .triggers[0].base_expr = (\"x\" * 16384) | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_g_exprnum() { # an expression that is neither null nor a string is not dropped from the sides
  sc_tc "$NOIN | .triggers[0].head_expr = 5 | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .sides = ["base"] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_inputsarr() { # case inputs that are an array
  sc_tc "$NOIN | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .cases = [{id: "a", inputs: [], unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_uenull() { # unknown_elements null is []
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [$LV] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, $SK, unknown_elements: null}}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: [], unknown: false, "null": false, omitted: false, unknown_elements: null}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_g_stderr() { # a valid answer with a note on the engine's standard error
  fbsetup .; touch "$ST/fb.stderr"; fbrun "$1"; [ "$(r0 reason)" != "$FBF" ]; }
# Round 6: the type grammar is ASCII, the expression cap counts bytes, and the grammar check is linear.
sc_g_unispace() { # a type with a space the grammar does not know (U+00A0, U+2009, U+0085): no answer to take
  local u
  for u in 00a0 2009 0085; do
    sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"list(\\u$u string)\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, $SK}}}]" \
      '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: [], unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"
    [ "$(r0 reason)" = "$FBF" ] || { echo "taken with U+$u"; return 1; }
  done
}
sc_g_asciispace() { # a tab, newline, vertical tab and form feed inside a type are the grammar's own white space
  sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"list(\\t\\n\\u000b\\fstring )\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, $SK}}}]" \
    '.canaries = ["canary_ladder_u_0", "canary_ladder_ue_0"] | .cases = [{id: "a", inputs: {v: {value: [], unknown: false, "null": false, omitted: false}}, unknown_inputs: [], addr: ""}]' '["canary_ladder_u_0", "canary_ladder_ue_0"]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_g_trailing() { # tokens after a valid type, and a type that is another type's head
  local t c
  for t in 'list(string))' 'string(list' 'string string'; do
    c='["canary_ladder_u_0"]'; case "$t" in list*) c='["canary_ladder_u_0", "canary_ladder_ue_0"]' ;; esac
    sc_tc "$NOIN | .triggers[0].referenced_inputs = [{name: \"v\", type: \"$t\"}] | .triggers[0].cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, $SK}}}]" \
      ".canaries = $c | .cases = [{id: \"a\", inputs: {v: {value: [], unknown: false, \"null\": false, omitted: false}}, unknown_inputs: [], addr: \"\"}]" "$c" "$1"
    [ "$(r0 reason)" = "$FBF" ] || { echo "taken: $t"; return 1; }
  done
}
sc_g_bytes() { # 8193 two-byte characters are 16386 bytes
  sc_tc "$NOIN | .triggers[0].base_expr = (\"\\u00e9\" * 8193) | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" = "$FBF" ]; }
sc_g_bytesok() { sc_tc "$NOIN | .triggers[0].base_expr = (\"\\u00e9\" * 8192) | .triggers[0].cases = [{id: \"a\", inputs: {}}]" \
    '.canaries = [] | .cases = [{id: "a", inputs: {}, unknown_inputs: [], addr: ""}]' '[]' "$1"; [ "$(r0 reason)" != "$FBF" ]; }
sc_g_linear() { # a long run of type tokens and a bad character is a clean false, not a regex error
  local defs; defs="$(sed -n "/^FB_EXPECT_JQ='/,/^\$t\[0\] as \$t/p" "$1" | sed '$d' | sed "1s/^FB_EXPECT_JQ='//")"
  [ -n "$defs" ] || return 1
  [ "$(jq -n --arg t "$(printf 'a%.0s' $(seq 40))!" -f <(printf '%s\n$t | ptype_ok\n' "$defs") 2> /dev/null)" = false ] &&
  [ "$(jq -n --arg t "list($(printf 'a%.0s' $(seq 300))" -f <(printf '%s\n$t | ptype_ok\n' "$defs") 2> /dev/null)" = false ] &&
  [ "$(jq -n --arg t 'list(string)' -f <(printf '%s\n$t | ptype_ok\n' "$defs") 2> /dev/null)" = true ]
}
sc_relpath() { # a relative PATH entry that shadows the binary: tools finds it, facts-resolve.sh does not
  reset; touch "$ST/fb.on"; rm -rf "${TMP:?}/relcwd"; mkdir -p "$TMP/relcwd/relbin"; cp "$B/mtf-facts" "$TMP/relcwd/relbin/mtf-facts"
  trig 'local.a' 'local.b' '[{"text":"local.a","kind":"local","type":null,"multi":null}]'
  (cd "$TMP/relcwd" && PATH="relbin:$PATH" fbrun "$1")
  [ "$(r0 reason)" = "$LOCALREF" ] && ! grep -q '^facts fixture-build' "$ST/log"
}
sc_inrun() { # an mtf-facts inside the run directory is no engine: the Perl builder runs
  reset; touch "$ST/fb.on"; mkdir -p "$RUND/bin"; cp "$B/mtf-facts" "$RUND/bin/mtf-facts"
  trig 'local.a' 'local.b' '[{"text":"local.a","kind":"local","type":null,"multi":null}]'
  local keep="$PATH"; PATH="$RUND/bin:$PATH"; fbrun "$1"; PATH="$keep"; rm -rf "${RUND:?}/bin"
  [ "$(r0 reason)" = "$LOCALREF" ] && ! grep -q '^facts fixture-build' "$ST/log"
}
LOCALREF='local, module, self and other references are unverifiable at L1'
sc_nofeat() { reset; touch "$ST/fb.nofeat"; trig 'local.a' 'local.b' '[{"text":"local.a","kind":"local","type":null,"multi":null}]'; fbrun "$1"
  [ "$(r0 reason)" = "$LOCALREF" ] && ! grep -q '^facts fixture-build' "$ST/log"; }
sc_featstr() { reset; touch "$ST/fb.featstr"; trig 'local.a' 'local.b' '[{"text":"local.a","kind":"local","type":null,"multi":null}]'; fbrun "$1"
  [ "$(r0 reason)" = "$LOCALREF" ] && ! grep -q '^facts fixture-build' "$ST/log"; }
sc_once() { reset; touch "$ST/fb.on" "$ST/fb.refuse"; trig2; fbrun "$1"; [ "$(grep -c '^facts version --json' "$ST/log")" = 1 ] && grep -q '^facts fixture-build' "$ST/log"; }
t_sc() { local d="$1"; shift; "$@" "$LP"; check "$d" $?; }
t_sc "the answer for the default trigger, derived from it and its trees, is taken and runs" sc_valid
t_sc "an exit 1 with an ok:true object is a failed builder, not a fixture" sc_exit1ok
t_sc "an exit 1 with no output is a failed builder with the fixed reason" sc_exit1none
t_sc "an exit 2 with an ok:true object is a failed builder" sc_exit2ok
t_sc "canaries [] where the trees hold canaries is a failed builder" sc_f_canaries
t_sc "canaries that differ between the base and head trees are a failed builder" sc_f_cantrees
t_sc "one side for a two-sided trigger is a failed builder" sc_f_sides
t_sc "a changed case input is a failed builder" sc_f_inputs
t_sc "an unknown input the case does not make unknown is a failed builder" sc_f_unknown
t_sc "an instance address where the wrap is none is a failed builder" sc_f_addr
t_sc "a wrap the trigger's references do not give is a failed builder" sc_f_wrap
t_sc "an L2 wrap on an L1 fixture is a failed builder" sc_f_wraplvl
t_sc "an extra key on the answer is a failed builder" sc_f_extra
t_sc "an extra key on a case is a failed builder" sc_f_casekey
t_sc "another schema version is a failed builder" sc_f_schema
t_sc "no schema version is a failed builder" sc_f_noschema
t_sc "an ok that is false on exit 0 is a failed builder" sc_f_ok
t_sc "a case with another id is a failed builder" sc_f_ids
t_sc "one case of two is a failed builder" sc_f_onecase
t_sc "two documents on exit 0 are a failed builder" sc_f_twodocs
t_sc "a refusal with an empty reason is a failed builder" sc_r_empty
t_sc "a refusal with no reason is a failed builder" sc_r_none
t_sc "a refusal whose reason is no string is a failed builder" sc_r_type
t_sc "a refusal whose reason is over 200 characters is a failed builder" sc_r_long
t_sc "a refusal of another schema version is a failed builder" sc_r_schema
t_sc "a refusal with an extra key is a failed builder" sc_r_extra
t_sc "an ok:true object on exit 1 is a failed builder" sc_r_ok
t_sc "a refusal printed twice on exit 1 is a failed builder" sc_r_twodocs
t_sc "a valid refusal is recorded with its reason" sc_r_valid
t_sc "no case in the trigger is a failed builder" sc_c_empty
t_sc "33 cases in the trigger are a failed builder" sc_c_many
t_sc "a case id used twice is a failed builder" sc_c_dup
t_sc "a case id outside the safe characters is a failed builder" sc_c_charset
t_sc "a path reference in the trigger gives no answer to take" sc_c_kinds
t_sc "two cases with no inputs are built as the trigger gives them" sc_c_ok
t_sc "a count.index trigger: the wrap and the instance address come from it" sc_c_count
t_sc "a count.index trigger with another instance address is a failed builder" sc_c_countaddr
t_sc "an each.key trigger: the wrap and the instance address come from it" sc_c_each
t_sc "an each.key trigger with another instance address is a failed builder" sc_c_eachaddr
t_sc "the unknown inputs come from the trigger's cases" sc_c_unk
t_sc "an unknown input left out of a case is a failed builder" sc_c_unkforged
t_sc "count.index 1 and 10: FIX_PL refuses the 10, so a one-case answer is a failed builder" sc_c_count10
t_sc "an unknown count.index is a failed builder" sc_c_countunk
t_sc "an each.key whose value is null is a failed builder" sc_c_eachnull
t_sc "no canary where the inputs need them, in the answer and the trees, is a failed builder" sc_c_nocanary
t_sc "a scalar input with an element canary is a failed builder" sc_c_scalar
t_sc "a scalar input with its one canary is taken" sc_c_scalarok
t_sc "a case that does not name exactly the inputs gives no answer to take" sc_c_keyset
t_sc "contextual references without their details give no answer to take" sc_c_refs
t_sc "an omitted input that is not the default being changed gives no answer to take" sc_c_omit1
t_sc "a default change in a counted context gives no answer to take" sc_c_omitwrap
t_sc "a default change at L2 gives no answer to take" sc_c_omitl2
t_sc "a trigger input state with a key of its own gives no answer to take" sc_c_badstate
t_sc "an input state with a null flag is a failed builder" sc_f_nullstate
t_sc "an input state with an extra key is a failed builder" sc_f_statekey
t_sc "32 cases of 10 KB are taken: the expected answer goes through a file" sc_c_big
t_sc "an input type outside the L1 grammar gives no answer to take" sc_g_type
t_sc "a type that does not close gives no answer to take" sc_g_typeopen
t_sc "an object type with an optional member is inside the grammar" sc_g_typeok
t_sc "a reference type outside the L1 grammar gives no answer to take" sc_g_reftype
t_sc "an .id reference with a type that is no string gives no answer to take" sc_g_idnum
t_sc "an .id reference with no type is a string and is built" sc_g_idfallback
t_sc "an attribute other than id with no type gives no answer to take" sc_g_notype
t_sc "an expression over 16 KiB gives no answer to take" sc_g_long
t_sc "an expression of exactly 16 KiB is built" sc_g_longok
t_sc "an expression that is no string gives no answer to take" sc_g_exprnum
t_sc "case inputs that are an array are a failed builder" sc_g_inputsarr
t_sc "unknown_elements null is taken as an empty list" sc_g_uenull
t_sc "a note on the engine's standard error does not spoil a valid answer" sc_g_stderr
t_sc "a type with U+00A0, U+2009 or U+0085 in it gives no answer to take" sc_g_unispace
t_sc "a tab and a newline inside a type are the grammar's white space" sc_g_asciispace
t_sc "tokens after a valid type, or a type that is another type's head, give no answer to take" sc_g_trailing
t_sc "an expression of 16386 bytes in 8193 characters gives no answer to take" sc_g_bytes
t_sc "an expression of exactly 16384 bytes in 8192 characters is built" sc_g_bytesok
t_sc "the type grammar check gives false, not an error, for a long run of tokens and a bad character" sc_g_linear
t_sc "a relative PATH entry that shadows the binary: the engine is not used" sc_relpath
t_sc "a valid version report without cmd:fixture-build runs the Perl builder" sc_nofeat
t_sc "a features string that contains the name is no feature" sc_featstr
t_sc "the version report is read once per run" sc_once
t_sc "an mtf-facts inside the run directory is not the engine: the Perl builder runs" sc_inrun
# A refusal the levels share names the level that ran: the reason of the Perl builder and of
# the engine, worded for L1 at every level, is recorded for the level.
sc_l2word() { reset; trig 'toset(var.vpc_security_group_ids)' 'local.a' '[{"text":"local.a","kind":"local","type":null,"multi":null}]' \
    count-for_each-conditional-change '["L1","L2"]' "$CASES2"
  jq '.triggers[0].address = "aws_security_group_rule.this" | .triggers[0].attribute = "for_each"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
  fbrun "$1"; [ "$(r0 reason)" = "$LOCALREF" ] && [ "$(r2 reason)" = 'local, module, self and other references are unverifiable at L2' ]; }
sc_l2engine() { reset; touch "$ST/fb.on" "$ST/fb.refusel1"; trig2; fbrun "$1"
  [ "$(r0 reason)" = "$LOCALREF" ] && [ "$(r2 reason)" = 'local, module, self and other references are unverifiable at L2' ]; }
t_sc "an L2 refusal of the Perl builder names L2, the L1 one L1" sc_l2word
t_sc "an engine refusal worded for L1 is recorded at L2 for the L2 run" sc_l2engine
sc_l2model() { reset; touch "$ST/fb.on" "$ST/fb.refusel1m"; trig2; fbrun "$1"
  [ "$(r0 reason)" = 'a resource reference shape L1 cannot model' ] && [ "$(r2 reason)" = 'a resource reference shape L2 cannot model' ]; }
sc_l3model() { reset; touch "$ST/fb.on" "$ST/fb.refusel1m"; schema_aws; trig3
  bash "$1" run "$RUND" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" --schema "$TMP/aws-schema.json" > "$TMP/run.out" 2>&1
  [ "$(r3 reason)" = 'a resource reference shape L3 cannot model' ]; }
t_sc "an engine refusal saying L1 cannot model is recorded for L2 at L2" sc_l2model
t_sc "an engine refusal saying L1 cannot model is recorded for L3 at L3" sc_l3model
fbmut() { # label, perl -0 substitution, the scenario that must now fail
  rm -rf "${TMP:?}/fbmut"; mkdir -p "$TMP/fbmut"; cp -R "$REF"/. "$TMP/fbmut/"; perl -0pi -e "$2" "$TMP/fbmut/ladder-pass.sh"
  if cmp -s "$LP" "$TMP/fbmut/ladder-pass.sh"; then check "self-check: $1 (the mutation changed nothing)" 1; return; fi
  "$3" "$TMP/fbmut/ladder-pass.sh" > /dev/null 2>&1; st=$?
  check "self-check: $1 is caught" "$([ "$st" != 0 ]; echo $?)"
}
fbmut "the Perl builder's L1 wording kept at L2" 's/r="\$\{r\/\/unverifiable at L1\/unverifiable at \$\{LV:-L1\}\}"//' sc_l2word
fbmut "the engine's L1 wording kept at L2" 's/r="\$\{r\/\/unverifiable at L1\/unverifiable at \$\{LV:-L1\}\}"//' sc_l2engine
fbmut "the L1 cannot model wording kept at L2" 's/printf \x27%s\x27 "\$\{r\/\/L1 cannot model\/\$\{LV:-L1\} cannot model\}"/printf \x27%s\x27 "\$r"/' sc_l2model
fbmut "the L1 cannot model wording kept at L3" 's/printf \x27%s\x27 "\$\{r\/\/L1 cannot model\/\$\{LV:-L1\} cannot model\}"/printf \x27%s\x27 "\$r"/' sc_l3model
fbmut "the feature check dropped" 's/ && facts_has cmd:fixture-build//' sc_nofeat
fbmut "the version report read without the resolver" 's/if \[ "\$FACTS_STATE" = ok \].*; then FB_GO=1; fi/if "\$FACTS" version --json 2> \/dev\/null | grep -q cmd:fixture-build; then FB_GO=1; fi/' sc_featstr
fbmut "exit 2 taken as success" 's/    \*\) return 1 ;;\n  esac/    *) ;;\n  esac/' sc_exit2ok
fbmut "the exit 1 object not required to be a refusal" 's/ and\n         and \.ok == false and \.schema_version == 1//; s/\n         and \.ok == false and \.schema_version == 1/\n         and .schema_version == 1/' sc_r_ok
fbmut "the canaries not compared" 's/\n         and \.canaries == \$e\.canaries//' sc_f_canaries
fbmut "the canaries of the two trees not required to agree" 's/else \[ "\$c" = "\$cj" \] \|\| return 1; fi/else :; fi/' sc_f_cantrees
fbmut "the sides not compared" 's/\n         and \.sides == \$e\.sides//' sc_f_sides
fbmut "the case inputs not compared" 's/\n         and \[\.cases\[\]\.inputs \| norm\] == \[\$e\.cases\[\]\.inputs\]//' sc_f_inputs
fbmut "the unknown inputs not compared" 's/\n         and \[\.cases\[\]\.unknown_inputs\] == \[\$e\.cases\[\]\.unknown_inputs\]//' sc_f_unknown
fbmut "the instance addresses not compared" 's/\n         and \[\.cases\[\]\.addr\] == \[\$e\.cases\[\]\.addr\]//' sc_f_addr
fbmut "the wrap not compared" 's/\n         and \.wrap == \$e\.wrap//' sc_f_wrap
fbmut "the wrap not derived from the trigger" 's/elif \(\$kinds \| index\("each"\)\) != null then "for_each" else "none" end/elif ($kinds | index("each")) != null then "for_each" else "none" end/; s/if \(\$kinds \| index\("count"\)\) != null then "count"/if (false) then "count"/' sc_c_count
fbmut "any wrap string taken" 's/\n         and \.wrap == \$e\.wrap/\n         and (.wrap | type == "string")/' sc_f_wraplvl
fbmut "the keys of the answer not checked" 's/\n         and keys == \["canaries", "cases", "ok", "schema_version", "sides", "wrap"\]//' sc_f_extra
fbmut "the keys of a case not checked" 's/ and keys == \["addr", "id", "inputs", "unknown_inputs"\]\)\)/))/' sc_f_casekey
fbmut "the schema version of the answer not checked" 's/\n         and \.schema_version == 1\n         and \.wrap/\n         and .wrap/' sc_f_schema
fbmut "the case ids not compared" 's/\n         and \[\.cases\[\]\.id\] == \[\$e\.cases\[\]\.id\]//' sc_f_ids
fbmut "one document not required on exit 0" 's/\x27\$e\[0\] as \$e \| length == 1 and \(\.\[0\] \| type == "object"/\x27\$e[0] as \$e | (.[0] | type == "object"/' sc_f_twodocs
fbmut "one document not required on exit 1" 's/\x27length == 1 and \(\.\[0\] \| type == "object" and keys == \["ok", "reason", "schema_version"\]/\x27(.[0] | type == "object" and keys == ["ok", "reason", "schema_version"]/' sc_r_twodocs
fbmut "the refusal reason length cap dropped" 's/ and length <= 200//' sc_r_long
fbmut "an empty refusal reason taken" 's/\(\.reason \| type == "string" and length > 0 and length <= 200\)/(.reason | type == "string" and length <= 200)/' sc_r_empty
fbmut "the refusal schema version not checked" 's/\n         and \.ok == false and \.schema_version == 1/\n         and .ok == false/' sc_r_schema
fbmut "the refusal keys not checked" 's/ and keys == \["ok", "reason", "schema_version"\]//' sc_r_extra
fbmut "an empty case list given an answer" 's/\(\$cs \| length\) == 0 or //' sc_c_empty
fbmut "more than 32 cases given an answer" 's/ or \(\$cs \| length\) > 32//' sc_c_many
fbmut "repeated case ids given an answer" 's/\n     or \(\$cs \| map\(\.id\) \| unique \| length\) != \(\$cs \| length\)//' sc_c_dup
fbmut "the case id charset not checked" 's/ and \(\.id \| type == "string" and test\("\^\[A-Za-z0-9_\.:-\]\{1,64\}\\\\z"\)\)//' sc_c_charset
fbmut "a path or terraform reference given an answer" 's/\n     or \(\$kinds \| all\(\.\[\]; \. == "resource" or \. == "data" or \. == "count" or \. == "each"\) \| not\)//' sc_c_kinds
fbmut "the instance address of a count not derived" 's/"terraform_data\.subject\[" \+ \. \+ "\]"/""/' sc_c_count
fbmut "the instance address of an each not derived" 's/"terraform_data\.subject\[\\"" \+ \. \+ "\\"\]"/""/' sc_c_each
fbmut "the unknown inputs not derived from the cases" 's/unknown_inputs: \[\$names\[\] \| select\([^\n]*\n/unknown_inputs: [],\n/' sc_c_unk
fbmut "a count.index the pattern drops is dropped with its case" 's/("terraform_data\.subject\[" \+ \. \+ "\]") else bad end/$1 else empty end/' sc_c_count10
fbmut "an unknown count.index or each.key taken" 's/and \(if \$winput == null then true else \(\.inputs\[\$winput\][^\n]*\) end\)\)\n/and true)\n/' sc_c_countunk
fbmut "the type of a count.index or each.key value not checked" 's/if type == "number" or type == "string" then tostring else bad end/tostring/g' sc_c_eachnull
fbmut "the canaries taken from the trees" 's/canaries: \$canaries,/canaries: \$trees,/; s/\n\| \(if \$trees != \$canaries then bad else \. end\)//' sc_c_nocanary
fbmut "an element canary for every input" 's/e: \(\.type \| test\([^\n]*?\)\)\}/e: true}/' sc_c_scalar
fbmut "the case input keys not compared with the inputs" 's/ and \(\(\.inputs \| keys\) == [^\n]*\n/\n/' sc_c_keyset
fbmut "contextual references without details taken" 's/\n     or \(\(\(\$t\.contextual_refs \/\/ \[\]\) \| type == "array" and length > 0\) and \(\$det \| length\) == 0\)//' sc_c_refs
fbmut "an omitted input taken whatever it is" 's/\n        and \(\.inputs \| to_entries \| all\(\.\[\]; if \.value\.omitted == true then [^\n]*\n/\n/' sc_c_omit1
fbmut "a default change in a counted context taken" 's/\(\$wrap != "none" or \$lvl != "l1"\)/(\$lvl != "l1")/' sc_c_omitwrap
fbmut "a default change at L2 taken" 's/\(\$wrap != "none" or \$lvl != "l1"\)/(\$wrap != "none")/' sc_c_omitl2
fbmut "the states of the trigger not checked" 's/\n        and \(\.inputs \| to_entries \| all\(\.\[\]; \.value \| okstate\)\)//' sc_c_badstate
fbmut "the states of the answer not checked" 's/\n         and \(\[\.cases\[\]\.inputs\[\]\] \| all\(\.\[\]; okstate\)\)//' sc_f_nullstate
fbmut "the input type grammar not checked" 's/and \(\.type \| ptype_ok\)\n        then \{name: \.name/and (.type | type == "string")\n        then {name: .name/' sc_g_type
fbmut "an unclosed type taken" 's/ and \(try \(ty\(0\) \| length == 0\) catch false\)\)/)/' sc_g_typeopen
fbmut "the type grammar rejects an optional member" 's/elif \$k == "object" then/elif \$k == "objectx" then/' sc_g_typeok
fbmut "the grammar of a reference type not checked" 's/\(\.type != null and \(\.type \| ptype_ok\)\)/(.type != null)/' sc_g_reftype
fbmut "an .id reference with a non-string type taken" 's/\(\.type != null and \(\.type \| ptype_ok\)\) or \(\.type == null and \$m\.attr == "id"\)/(.type != null and (.type | ptype_ok)) or \$m.attr == "id"/' sc_g_idnum
fbmut "the id fallback refused" 's/ or \(\.type == null and \$m\.attr == "id"\)//' sc_g_idfallback
fbmut "an untyped attribute other than id taken" 's/ or \(\.type == null and \$m\.attr == "id"\)/ or (.type == null)/' sc_g_notype
fbmut "the expression length cap dropped" 's/\n     or \(\[\$t\.base_expr, \$t\.head_expr\] \| any\(\.\[\]; type == "string" and utf8bytelength > 16384\)\)//' sc_g_long
fbmut "the expression length cap off by one" 's/length > 16384\)\)/length >= 16384))/' sc_g_longok
fbmut "a non-string expression dropped from the sides" 's/\n     or \(\[\$t\.base_expr, \$t\.head_expr\] \| all\(\.\[\]; \. == null or type == "string"\) \| not\)//' sc_g_exprnum
fbmut "the case inputs not required to be an object" 's/ and \(\.inputs \| type == "object"\) and keys == \["addr"/ and keys == ["addr"/' sc_g_inputsarr
fbmut "a null unknown_elements refused" 's/\(\.value \| type == "array" or \. == null\)/(.value | type == "array")/' sc_g_uenull
fbmut "the engine's standard error merged into its answer" 's/FACTS_RUN_NOERR=1 //' sc_g_stderr
fbmut "the type grammar white space widened to Unicode" 's/\[ \\\\t\\\\n\\\\r\\\\f\\\\x0b\]\+"; ""\)/\\\\s+"; "")/' sc_g_unispace
fbmut "the expression cap counted in characters" 's/utf8bytelength > 16384/length > 16384/' sc_g_bytes
fbmut "the type grammar check made a nested pattern again" 's/\(gsub\(.*?"; ""\) == ""\)/test("^(\\\\s*([A-Za-z_][A-Za-z0-9_-]*|[()\\\\[\\\\]{},=]))*\\\\s*\\\\z")/' sc_g_linear
fbmut "tokens after a valid type taken" 's/try \(ty\(0\) \| length == 0\) catch false/try (ty(0)) catch false/' sc_g_trailing
fbmut "a vertical tab dropped from the grammar white space" 's/\[ \\\\t\\\\n\\\\r\\\\f\\\\x0b\]\+"; ""\)/[ \\\\t\\\\n\\\\r\\\\f]+"; "")/' sc_g_asciispace
fbmut "the binary match alone dropped" 's/ && \[ "\$FACTS_BIN" = "\$FACTS" \]//' sc_relpath
fbmut "the engine inside the run directory accepted" 's/facts_resolve "\$RUN"\n/facts_resolve\n/' sc_inrun
fbmut "the run directory and the binary match both dropped" 's/facts_resolve "\$RUN"\n/facts_resolve\n/; s/ \&\& \[ "\$FACTS_BIN" = "\$FACTS" \]//' sc_inrun
fbmut "the version report read in each builder call" 's/(fixbuild\(\) \{\n)/$1  facts_resolve "\$RUN"\n/' sc_once
rm -rf "${TMP:?}/fbmut"
reset

# --- live: pull request 556 with the real terraform, mtf-facts and sandbox, when they exist.
# The only connections are the canary's, made inside the sandbox it is proving. With
# LADDER_LIVE_REQUIRED=1 (the live CI job) a missing tool or an unproven sandbox fails.
live_skip() {
  if [ "${LADDER_LIVE_REQUIRED:-0}" = 1 ]; then check "live: $1" 1; else echo "skip live: $1"; fi
}
LR="$TMP/live/pr-review.live01"; mkdir -p "$LR/clone"
lp() { PATH="$ORIGPATH" bash "$LP" "$@"; }
if ! PATH="$ORIGPATH" command -v terraform > /dev/null || ! PATH="$ORIGPATH" command -v "$SBXNAME" > /dev/null \
  || ! PATH="$ORIGPATH" command -v mtf-facts > /dev/null; then
  live_skip "terraform, mtf-facts or $SBXNAME is not installed"
elif ! lp probe "$LR" > "$TMP/live-probe.out" 2>&1; then
  live_skip "the sandbox is not proven here: $(tail -1 "$TMP/live-probe.out")"
else
  check "live: probe proves the sandbox" "$(grep -q "^sandbox proven $SBXNAME\$" "$TMP/live-probe.out"; echo $?)"
  trig 'compact(concat(aws_security_group.this[*].id, var.vpc_security_group_ids))' 'concat(aws_security_group.this[*].id, var.vpc_security_group_ids)' \
    '[{"text":"aws_security_group.this[*].id","kind":"resource","type":"string","multi":"count"}]'
  lp run "$LR" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/live.json" > "$TMP/live.out" 2>&1
  if [ "$(jq -r '.runs[0].reason' "$TMP/live.json" 2> /dev/null)" = "fixture-check base exited 2" ]; then
    live_skip "this mtf-facts has no fixture-check --expect"
  else
    check "live: the 556 run ran with a valid control" "$(q "$TMP/live.json" '.runs[0].state == "ran" and .runs[0].control == "valid"')"
    check "live: base compact() is wholly unknown" "$(q "$TMP/live.json" '[.runs[0].observations.base[] | .wholly_unknown] == [true, true]')"
    check "live: head concat() has known length 1 with one unknown element" "$(q "$TMP/live.json" '.runs[0].observations.head[] | select(.case == "empty") | .length == 1 and .unknown_mask == [true]')"
    trig 'concat(var.vpc_security_group_ids)' '1 }
output "extra" {
  value = 2' '[]'
    lp run "$LR" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/live.json" > "$TMP/live.out" 2>&1
    check "live: an expression that closes its block fails the manifest, no plan" "$(q "$TMP/live.json" '.runs[0].state == "unverifiable" and (.runs[0].reason | test("^fixture-check head: .*manifest.block-set"))')"
    # L2: a for_each key change under terraform test, plan only: base keys against head keys.
    trig2
    lp run "$LR" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > "$TMP/live2.out" 2>&1
    if [ "$(r2 reason)" = "fixture-check base exited 2" ]; then
      live_skip "this mtf-facts has no fixture-check --level L2"
    else
      check "live: L2 ran with a valid control" "$(q2 '.state == "ran" and .control == "valid"')"
      check "live: L2 base keys are the input, head keys upper-cased" "$(q2 '.observations.base[0].value == {a:"a", b:"b"} and .observations.head[0].value == {A:"A", B:"B"}')"
      check "live: L2 no instance for an empty input" "$(q2 '[.observations.base[1], .observations.head[1]] | all(.known and .value == {})')"
      check "live: L2 unknown keys are the for_each error at both revisions" "$(q2 '[.observations.base[2], .observations.head[2]] | all(.error)')"
      # End to end: the classifier selects L2 for a for_each change, the ladder runs it on the
      # classifier's own cases, and claims-eval reads the L2 runs.
      E2="$TMP/e2e"; mkdir -p "$E2/base" "$E2/head"
      for s in base head; do
        fe='toset(var.names)'; [ "$s" = head ] && fe='toset([for n in var.names : upper(n)])'
        printf 'variable "names" {\n  type = list(string)\n}\n\nresource "aws_iam_user" "this" {\n  for_each = %s\n  name     = each.key\n}\n' "$fe" > "$E2/$s/main.tf"
      done
      if ! PATH="$ORIGPATH" mtf-facts behaviour "$E2/head" --base "$E2/base" --json > "$E2/b.json" 2> /dev/null \
        || [ "$(jq -c '.triggers[0].levels' "$E2/b.json" 2> /dev/null)" != '["L1","L2"]' ]; then
        live_skip "this mtf-facts does not select L2 for a for_each change"
      else
        lp run "$LR" --behaviour "$E2/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" > "$TMP/live-e2e.out" 2>&1
        check "live end to end: L2 ran on every case the classifier requires" "$(n=$(jq '.triggers[0].cases | length' "$E2/b.json"); q2 ".state == \"ran\" and .control == \"valid\" and (.observations.base | length) == $n and (.observations.head | length) == $n")"
        check "live end to end: base keys against head keys" "$(q2 '(.observations.base[] | select(.case == "typical") | .value == {a:"a"}) and (.observations.head[] | select(.case == "typical") | .value == {A:"A"})')"
        PATH="$ORIGPATH" mtf-facts claims-eval --behaviour "$E2/b.json" --ladder "$TMP/l.json" --head-sha "$HEAD" --base-sha "$BASE" --json > "$E2/ce.json" 2> /dev/null
        check "live end to end: claims-eval lists the L2 key changes, unexplained" "$(q "$E2/ce.json" '.triggers[0] | .state == "unverifiable" and ([.changes[] | select(.level == "L2" and .case == "typical" and .attribute == "value" and (.explained | not))] | length) == 1')"
      fi
    fi
    # End to end: an attribute the change adds, which the classifier gives its null base when
    # the schema marks it a plain attribute; L1 then evaluates both sides.
    E3="$TMP/e3e"; mkdir -p "$E3/base" "$E3/head"
    V='variable "vpc_security_group_ids" {\n  type    = list(string)\n  default = null\n}\n\n'
    printf "$V"'resource "aws_rds_cluster" "this" {\n  engine = "aurora-postgresql"\n}\n' > "$E3/base/main.tf"
    printf "$V"'resource "aws_rds_cluster" "this" {\n  engine                 = "aurora-postgresql"\n  vpc_security_group_ids = var.vpc_security_group_ids\n}\n' > "$E3/head/main.tf"
    jq -n '{format_version:"1.0", provider_schemas:{"registry.terraform.io/hashicorp/aws":{resource_schemas:{aws_rds_cluster:{version:0, block:{attributes:{
      engine:{type:"string", required:true}, vpc_security_group_ids:{type:["set","string"], optional:true, computed:true}}}}}}}}' > "$E3/schema.json"
    if ! PATH="$ORIGPATH" mtf-facts behaviour "$E3/head" --base "$E3/base" --schema "$E3/schema.json" --json > "$E3/b.json" 2> /dev/null \
      || ! jq -e 'any(.triggers[]; .category == "unknown-propagation-candidate" and .base_absent == true and .base_expr == "null")' "$E3/b.json" > /dev/null; then
      live_skip "this mtf-facts gives an added attribute no null base"
    else
      jq '.triggers |= map(select(.category == "unknown-propagation-candidate")) | .triggers[0].id = "T-001" | .entries = []' "$E3/b.json" > "$E3/b1.json"
      lp run "$LR" --behaviour "$E3/b1.json" --base "$BASE" --head "$HEAD" --out "$E3/l.json" > "$TMP/live-e3e.out" 2>&1
      check "live end to end: an added attribute runs L1 on both sides, the base null in every case" "$(n=$(jq '.triggers[0].cases | length' "$E3/b1.json"); q "$E3/l.json" ".runs[0] | .level == \"L1\" and .state == \"ran\" and .control == \"valid\" and (.observations.base | length) == $n and (.observations.head | length) == $n and all(.observations.base[]; .known and .value == null)")"
      PATH="$ORIGPATH" mtf-facts claims-eval --behaviour "$E3/b1.json" --ladder "$E3/l.json" --head-sha "$HEAD" --base-sha "$BASE" --json > "$E3/ce.json" 2> /dev/null
      check "live end to end: the null case of the new input shows no difference, the typical case does" "$(q "$E3/ce.json" '.triggers[0] | ([.changes[] | select(.level == "L1" and .case == "null")] | length) == 0 and ([.changes[] | select(.level == "L1" and .case == "typical")] | length) > 0')"
    fi
    # L3: the real hashicorp/aws 6.70.0 from the pin file. Acquisition downloads it once
    # (outside the sandbox, to its pinned host, the hash checked) into LADDER_LIVE_CACHE.
    if [ -z "${LADDER_LIVE_CACHE:-}" ] && [ "${LADDER_LIVE_REQUIRED:-0}" != 1 ]; then
      echo "skip live L3: set LADDER_LIVE_CACHE to a provider cache directory to run it (it downloads hashicorp/aws 6.70.0)"
    else
      LC="${LADDER_LIVE_CACHE:-$TMP/live-cache}"; mkdir -m 700 -p "$LC"
      lp acquire "$LR" --pins "$REF/ladder-pins.json" --cache "$LC" --schema-out "$TMP/live-schema.json" > "$TMP/live-acq.out" 2>&1
      check "live: acquisition of hashicorp/aws 6.70.0 and its schema" "$(q "$TMP/live-schema.json" '.provider_schemas["registry.terraform.io/hashicorp/aws"].resource_schemas | has("aws_rds_cluster")')"
      check "live: the provider profile is proven" "$(lp probe "$LR" > "$TMP/live-probe3.out" 2>&1; grep -q "^provider sandbox proven $SBXNAME\$" "$TMP/live-probe3.out"; echo $?)"
      SG3='[{"text":"aws_security_group.this[*].id","kind":"resource","type":"string","multi":"count"}]' trig3
      lp run "$LR" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" --schema "$TMP/live-schema.json" > "$TMP/live3.out" 2>&1
      check "live: L3 ran with a valid control (pull request 556)" "$(q3 '.state == "ran" and .control == "valid" and .observations.fixture.control.baseline')"
      check "live: at the base no change is planned, the prior value kept" "$(q3 '.observations.base[] | select(.case == "empty") | .action == "no-op" and .known and .unchanged_vs_prior == true')"
      check "live: at the head the attribute is known after apply" "$(q3 '.observations.head[] | select(.case == "empty") | .action == "update" and .known == false')"
      SG3='[{"text":"aws_security_group.this[*].id","kind":"resource","type":"string","multi":"count"}]' trig3
      jq '.triggers[0].address = "aws_db_instance.this"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
      lp run "$LR" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" --schema "$TMP/live-schema.json" > "$TMP/live3d.out" 2>&1
      check "live: aws_db_instance L3 ran with a valid control" "$(q3 '.state == "ran" and .control == "valid" and .observations.fixture.library == "aws_db_instance/aws-6.70.0"')"
      check "live: aws_db_instance at the base plans no change, at the head known after apply" "$(q3 '(.observations.base[] | select(.case == "empty") | .action == "no-op" and .unchanged_vs_prior == true) and (.observations.head[] | select(.case == "empty") | .action == "update" and .known == false)')"
      # An added attribute with its null base: the base null keeps the prior value of an
      # Optional and Computed attribute, so the control matches the baseline.
      SG3='[{"text":"aws_security_group.this[*].id","kind":"resource","type":"string","multi":"count"}]' trig3 "" null
      jq '.triggers[0].base_absent = true | .triggers[0].change_kind = "added"' "$TMP/b.json" > "$TMP/b2.json" && mv "$TMP/b2.json" "$TMP/b.json"
      lp run "$LR" --behaviour "$TMP/b.json" --base "$BASE" --head "$HEAD" --out "$TMP/l.json" --schema "$TMP/live-schema.json" > "$TMP/live3n.out" 2>&1
      check "live: an added attribute with its null base has a valid control at L3" "$(q3 '.state == "ran" and .control == "valid" and .observations.fixture.control.baseline')"
      check "live: the null base keeps the prior value, the head is known after apply" "$(q3 '(.observations.base[] | select(.case == "empty") | .action == "no-op" and .known and .unchanged_vs_prior == true) and (.observations.head[] | select(.case == "empty") | .action == "update" and .known == false)')"
      check "live: no provider process is left" "$(! ps -A -o comm= | grep -qF "$LR/ladder/providers/"; echo $?)"
    fi
  fi
fi

echo
[ "$fails" = 0 ] && echo "all checks passed" || echo "$fails check(s) failed"
[ "$fails" = 0 ]
