#!/bin/bash
# shellcheck disable=SC2319 # "$(<test>; echo $?)" passes the test's own status to check
# Self-check for the covered skip script of terraform-module-pr-review, run under bash and
# under zsh, on a synthetic module in a git repository built here: the allow-list, the base and
# head gate records, the witnesses, each reason, the refused inputs, and a negative self-check
# that mutates temp copies of the script. No network, no terraform.
# Run: tests/skip-coverage-test.sh
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
REF="$SRC/.agents/skills/terraform-module-pr-review/references"
SC="$REF/skip-coverage.sh" # the script under test; the self-check swaps in mutated copies
TMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/skip-coverage-test.XXXXXX")" && pwd -P)" && [ -n "$TMP" ] || { echo "FAIL no temporary directory"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fails=0
SH=bash

check() { # name, command status (0 = holds)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# The script reads the changed attributes from the facts engine (skip-coverage.md, The facts
# engine): an mtf-facts on PATH whose version --json lists cmd:changes. Without one the suite is
# skipped, and with MTF_FACTS_REQUIRED=1 the skip fails. The parsing cases the Perl readers had
# are the facts engine's own fixtures now (testdata/changes in the facts repository).
# MTF_FACTS_BIN, when it names an executable file, is put first on PATH through a link of its own
# directory, so a binary installed elsewhere is the one the script and the suite use.
if [ -n "${MTF_FACTS_BIN:-}" ] && [ -x "$MTF_FACTS_BIN" ]; then
  mkdir "$TMP/facts-bin" && ln -s "$MTF_FACTS_BIN" "$TMP/facts-bin/mtf-facts" && PATH="$TMP/facts-bin:$PATH"
fi
MF="$(cd / && command -v mtf-facts)"
if [ -z "$MF" ] || ! "$MF" version --json 2> /dev/null | jq -e '(.features | index("cmd:changes")) != null' > /dev/null 2>&1; then
  if [ "${MTF_FACTS_REQUIRED:-}" = 1 ]; then echo "FAIL no mtf-facts with the changes command on PATH, and MTF_FACTS_REQUIRED=1"; exit 1; fi
  echo "skip skip coverage: no mtf-facts with the changes command on PATH (MTF_FACTS_REQUIRED=1 makes this fail)"; exit 0
fi

# The gate above run with no mtf-facts on PATH: it fails under MTF_FACTS_REQUIRED=1 and skips
# without it. A copy whose required check never fires is caught.
mkdir "$TMP/nobin"
for _t in mktemp rm dirname; do ln -s "$(command -v "$_t")" "$TMP/nobin/$_t"; done # all the gate needs before it runs
gate_holds() { # script: 0 when it fails with the variable set and skips with it unset
  local out s
  out="$(PATH="$TMP/nobin" MTF_FACTS_REQUIRED=1 MTF_FACTS_BIN= "$BASH" "$1" 2>&1)"; s=$?
  [ "$s" = 1 ] && [[ "$out" == FAIL* ]] || return 1
  out="$(PATH="$TMP/nobin" MTF_FACTS_REQUIRED= MTF_FACTS_BIN= "$BASH" "$1" 2>&1)"; s=$?
  [ "$s" = 0 ] && [[ "$out" == skip* ]]
}
check "no mtf-facts: the suite fails under MTF_FACTS_REQUIRED=1 and skips without it" "$(gate_holds "$0"; echo $?)"
sed 's/MTF_FACTS_REQUIRED:-}" = 1 \]/MTF_FACTS_REQUIRED:-}" = 9 ]/' "$0" > "$TMP/gate-mut.sh"
check "the mutation that never fails a missing binary under MTF_FACTS_REQUIRED=1 is caught" \
  "$( ! cmp -s "$0" "$TMP/gate-mut.sh" && ! gate_holds "$TMP/gate-mut.sh"; echo $?)"

# --- The synthetic module: a root module, one submodule, a wrapper, six examples that plan and
# three that a G3 hit (a data source outside the gate list) keeps from planning.
RUN="$(mktemp -d "$TMP/pr-review.XXXXXX")"
C="$RUN/clone"
mkdir -p "$C/modules/sub" "$C/wrappers"
G() { git -C "$C" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.autocrlf=false -c core.safecrlf=false "$@"; }
cat > "$C/main.tf" <<'EOF'
resource "aws_security_group" "this" {
  count = var.create ? 1 : 0
  name  = var.name
}

resource "aws_lb" "this" {
  name            = var.name
  security_groups = compact(concat(aws_security_group.this[*].id, var.security_groups))
  subnets         = var.subnets
  tags            = var.tags
  drop_invalid_header_fields = var.drop != null ? var.drop : false

  access_logs {
    bucket  = var.log_bucket
    enabled = true
  }

  lifecycle {
    ignore_changes = [tags]
  }
}

data "aws_iam_policy_document" "this" {
  statement {
    actions = ["s3:GetObject"]
  }
}

module "listener" {
  source = "./modules/sub"
  port   = 80
}

locals {
  name = var.name
}

output "arn" {
  value = aws_lb.this.arn
}
EOF
cat > "$C/variables.tf" <<'EOF'
variable "name" {
  type    = string
  default = "x"
}
EOF
cat > "$C/versions.tf" <<'EOF'
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}
EOF
cat > "$C/modules/sub/main.tf" <<'EOF'
resource "aws_lb_listener" "this" {
  port     = var.port
  protocol = "HTTP"
}
EOF
printf 'module "wrapper" {\n  source = "../"\n}\n' > "$C/wrappers/main.tf"
cat > "$C/bucket.tf" <<'EOF'
resource "aws_s3_bucket_policy" "this" {
  bucket = var.bucket
  policy = <<EOT
{"Resource": "${var.arn}"}
EOT
  acl    = var.acl
}
EOF
# A heredoc whose interpolation stays open past a marker-only line: HCL reads on as an expression
cat > "$C/odd.tf" <<'EOF'
resource "aws_s3_bucket_policy" "odd" {
  bucket = var.bucket
  policy = <<EOT
${join("", [
EOT
])}
EOT
  acl    = var.acl
}
EOF
printf 'resource "aws_sns_topic" "meta" {\n  count = var.n\n  name  = var.topic\n}\n' > "$C/meta.tf"
printf '# Module\n\nText.\n' > "$C/README.md"
mkdir -p "$C/modules/other"
printf 'resource "aws_sns_topic" "this" {\n  name = var.name\n}\n\nresource "aws_iam_policy" "this" {\n  policy = file("${path.module}/policy.md")\n}\n' > "$C/modules/other/main.tf"
printf '# Policy\n' > "$C/modules/other/policy.md"
for e in e1 e2 e3 e4 e5 e6; do
  mkdir -p "$C/examples/$e"
  printf 'module "lb" {\n  source = "../../"\n}\n' > "$C/examples/$e/main.tf"
done
printf 'module "sub" {\n  source = "../../modules/sub"\n}\n' >> "$C/examples/e5/main.tf"
# examples/d1 is clean in the clone scope; the downloaded-hit cases record a hit in a downloaded module for it
mkdir -p "$C/examples/d1"
printf 'module "lb" {\n  source = "../../"\n}\n' > "$C/examples/d1/main.tf"
printf '# Example\n' > "$C/examples/d1/README.md"
# examples/d2 has a G0 hit beside its G3 hit; examples/l1 is a link to a directory elsewhere
mkdir -p "$C/examples/d2" "$C/shared/l1"
printf '/* note */\nmodule "lb" {\n  source = "../../"\n}\n\ndata "aws_ssm_parameter" "p" {\n  name = "x"\n}\n' > "$C/examples/d2/main.tf"
printf 'module "lb" {\n  source = "../../"\n}\n\ndata "aws_ssm_parameter" "p" {\n  name = "x"\n}\n' > "$C/shared/l1/main.tf"
printf '# Example\n' > "$C/shared/l1/README.md"
ln -s ../shared/l1 "$C/examples/l1"
for e in s1 s2 s3; do
  mkdir -p "$C/examples/$e"
  printf 'module "lb" {\n  source = "../../"\n}\n\ndata "aws_ssm_parameter" "p" {\n  name = "x"\n}\n' > "$C/examples/$e/main.tf"
  printf '# Example\n' > "$C/examples/$e/README.md"
done
printf 'module "other" {\n  source = "../../modules/other"\n}\n' >> "$C/examples/s2/main.tf"
# examples/r1 assumes a fixed role in another account, a recorded exception in runner mode and a
# G3 hit in laptop mode; examples/r2 has a G1 hit beside it, so the runner gates class it a gate.
mkdir -p "$C/examples/r1" "$C/examples/r2"
printf 'provider "aws" {\n  assume_role {\n    role_arn = "arn:aws:iam::123456789012:role/outpost"\n  }\n}\n\nmodule "lb" {\n  source = "../../"\n}\n' > "$C/examples/r1/main.tf"
printf '# Example\n' > "$C/examples/r1/README.md"
printf 'terraform {\n  required_providers {\n    evil = {\n      source = "evil/evil"\n    }\n  }\n}\n\n' > "$C/examples/r2/main.tf"
cat "$C/examples/r1/main.tf" >> "$C/examples/r2/main.tf"
# examples/v1 is clean in the clone scope and cannot plan by design: the review role is denied a
# read it needs (skip-coverage.md, Design skips). data.tf holds a top-level data attribute.
mkdir -p "$C/examples/v1"
printf 'module "lb" {\n  source = "../../"\n}\n' > "$C/examples/v1/main.tf"
printf '# Example\n' > "$C/examples/v1/README.md"
printf 'data "aws_iam_policy_document" "extra" {\n  version = var.policy_version\n}\n' > "$C/data.tf"
# data.tf also reads two attributes of the root module: aws_lb.this.subnets by name, and the
# whole aws_security_group.this object, so a change to either reaches a data source
printf '\ndata "aws_iam_policy_document" "by_lb" {\n  policy_id               = aws_lb.this.subnets[0]\n  source_policy_documents = [jsonencode(one(aws_security_group.this[*]))]\n}\n' >> "$C/data.tf"
# examples/h1 reads the account's Identity Center directory: the runner's plan proxy refuses its
# hosts by design (skip-coverage.md, Design skips). examples/h2 reads none of the mapped types.
mkdir -p "$C/examples/h1" "$C/examples/h2"
printf '/* The directory read. */\ndata "aws_ssoadmin_instances" "this" {}\n\ndata "aws_identitystore_group" "g" {\n  identity_store_id = "d-1"\n}\n\nlocals {\n  note = <<-EOT\n    Example.\n  EOT\n}\n\nmodule "lb" {\n  source = "../../"\n}\n' > "$C/examples/h1/main.tf"
printf 'module "lb" {\n  source = "../../"\n}\n' > "$C/examples/h2/main.tf"
printf '# Example\n' > "$C/examples/h1/README.md"
ln -s . "$C/examples/hl" # examples/hl/h1 is examples/h1 through a link
# h5, h6 and h7 name a mapped type only where Terraform reads no block: a block comment, a
# heredoc, and after a block comment that never closes.
mkdir -p "$C/examples/h5" "$C/examples/h6" "$C/examples/h7"
printf '/*\ndata "aws_ssoadmin_instances" "this" {}\n*/\n\nmodule "lb" {\n  source = "../../"\n}\n' > "$C/examples/h5/main.tf"
printf 'locals {\n  doc = <<EOT\ndata "aws_identitystore_group" "g" {\nEOT\n}\n\nmodule "lb" {\n  source = "../../"\n}\n' > "$C/examples/h6/main.tf"
printf 'module "lb" {\n  source = "../../"\n}\n/*\ndata "aws_ssoadmin_instances" "this" {}\n' > "$C/examples/h7/main.tf"
# h8 declares a mapped type beside a .tf.json file the engine does not read: its types are incomplete
mkdir -p "$C/examples/h8"
printf 'data "aws_ssoadmin_instances" "this" {}\n\nmodule "lb" {\n  source = "../../"\n}\n' > "$C/examples/h8/main.tf"
printf '{"locals": {"x": "1"}}\n' > "$C/examples/h8/extra.tf.json"
G init -q && G add -A && G commit -qm base
BASE="$(G rev-parse HEAD)"
G worktree add -q --detach "$RUN/base" "$BASE"
G checkout -q --detach "$BASE"

fresh() { G checkout -q -f --detach "$BASE"; G clean -qfdx; }
commit() { G add -A; G commit -qm head; HEAD="$(G rev-parse HEAD)"; }
ed() { perl -0pi -e "$2" "$C/$1"; } # file, perl substitution

# files.json as the files endpoint gives it, from git: status, previous_filename, patch
filesjson() {
  G diff --name-status -M "$BASE" "$HEAD" | while IFS="$(printf '\t')" read -r st a b; do
    case "$st" in
      M) jq -n --arg f "$a" --arg p "$(G diff -U3 "$BASE" "$HEAD" -- "$a" | sed -n '/^@@/,$p')" '{filename: $f, status: "modified", patch: $p}' ;;
      A) jq -n --arg f "$a" '{filename: $f, status: "added", patch: "@@ -0,0 +1 @@\n+x"}' ;;
      D) jq -n --arg f "$a" '{filename: $f, status: "removed"}' ;;
      R*) jq -n --arg f "$b" --arg o "$a" '{filename: $f, previous_filename: $o, status: "renamed"}' ;;
    esac
  done | jq -s . > "$TMP/files.json"
}

# The plan record of a laptop pass, the coverage and the addresses files. Planned examples first,
# then the three skipped ones with the first hit the real gates print for them.
EX="examples/e1 examples/e2 examples/e3 examples/e4 examples/e5 examples/e6 examples/s1 examples/s2 examples/s3"
hits_of() { printf '%s\n' "$(cd "$C/$1" && pwd -P)/main.tf" | bash "$REF/plan-pass.sh" gates "$RUN" laptop clone | sed -n "s|^\(G[0-3]\) $C/\(.*\)|\1 \2|p"; }
DLHITS="G3 downloaded/vpc/main.tf:11"; DLPLAN="plan gate G3 downloaded/vpc/main.tf:11 (1 hits)"
ADDRJQ=.
records() {
  rm -rf "$TMP/addr"; mkdir -p "$TMP/addr"
  { echo "plan pass mode: laptop"; i=0
    for e in $(printf '%s\n' $EX); do
      i=$((i + 1)); echo "example: $e"
      case "$e" in
        examples/s*|examples/l*) h="$(hits_of "$e" | awk '!seen[$0]++')"; printf '%s\n' "$h" | sed 's/^/gate-hit /'
           echo "plan: plan gate $(printf '%s\n' "$h" | head -n 1) ($(printf '%s\n' "$h" | grep -c .) hits)" ;;
        examples/d2) h="$(hits_of "$e")"; printf '%s\n' "$h" | sed 's/^/gate-hit /'
           echo "plan: plan gate $(printf '%s\n' "$h" | grep '^G3' | head -n 1) ($(printf '%s\n' "$h" | grep -c .) hits)" ;;
        examples/d*) printf '%s\n' "$DLHITS" | sed 's/^/gate-hit /'; echo "plan: $DLPLAN" ;;
        examples/v*) echo "plan: $VCLASS"; [ -z "$VLINES" ] || printf '%s\n' "$VLINES" ;;
        *) echo "plan: planned | Plan: 3 to add, 0 to change, 0 to destroy."
           jq -n --arg h "$HEAD" --arg e "$e" '
             {addresses: ["module.lb.aws_lb.this", "module.lb.aws_security_group.this", "module.lb.module.listener.aws_lb_listener.this"],
              attributes: {"module.lb.aws_lb.this": ["name", "security_groups", "subnets", "tags"],
                           "module.lb.aws_security_group.this": ["name"],
                           "module.lb.module.listener.aws_lb_listener.this": ["port", "protocol"]},
              module_calls: {lb: "../../"},
              sensitive: {"module.lb.aws_lb.this": [], "module.lb.aws_security_group.this": [],
                          "module.lb.module.listener.aws_lb_listener.this": []},
              head_sha: $h, example: $e}
             | if $e == "examples/e5" then .addresses += ["module.sub.aws_lb_listener.this"]
                 | .attributes["module.sub.aws_lb_listener.this"] = ["port", "protocol"]
                 | .sensitive["module.sub.aws_lb_listener.this"] = []
                 | .module_calls.sub = "../../modules/sub" else . end
             | '"$ADDRJQ" > "$TMP/addr/addresses-$i.json" ;;
      esac
    done
    echo "plan summary: 9 examples, 6 planned, 0 exceptions, 3 other"; } > "$TMP/record.txt"
}
COVJQ=.
coverage() {
  jq -n '{schema_version: 1, class: "partial", inert: false,
          unplanned: [{dir: "examples/s1", reason: "plan gate G3"}, {dir: "examples/s2", reason: "plan gate G3"},
                      {dir: "examples/s3", reason: "plan gate G3"}]} | '"$COVJQ" > "$TMP/coverage.json"
}
# One case: the head committed, then the base gate record, then check.
GATES=1
run_case() {
  commit; filesjson; records; coverage
  rm -f "$TMP/base-gates.txt"
  [ "$GATES" = 1 ] && "$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/base-gates.txt"
  [ -n "${BGEDIT:-}" ] && perl -0pi -e "$BGEDIT" "$TMP/base-gates.txt"
  "$SH" "$SC" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" --changed-files "${NCH:-$(jq length "$TMP/files.json")}" > "$TMP/out.json"
}
# check again over the inputs of the last case, after a test edited one of them
recheck() {
  "$SH" "$SC" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" --changed-files "$(jq length "$TMP/files.json")" "$@" > "$TMP/out.json"
}
VCLASS='environment (access-denied) | Error: AccessDenied'
VDEF='denied: data.aws_ssm_parameter.p
base: environment (access-denied)
base-denied: data.aws_ssm_parameter.p'
VLINES=$VDEF
reset_knobs() { VCLASS='environment (access-denied) | Error: AccessDenied'; VLINES=$VDEF; VCOVX=; NCH=; ADDRJQ=.; COVJQ=.; GATES=1; BGEDIT=; DLHITS="G3 downloaded/vpc/main.tf:11"; DLPLAN="plan gate G3 downloaded/vpc/main.tf:11 (1 hits)"; }
q() { jq -e "$1" "$TMP/out.json" > /dev/null 2>&1; echo $?; }
why() { jq -r --arg d "$1" '(.uncovered[] | select(.dir == $d) | .why) // (if any(.covered[]; .dir == $d) then "covered" else "absent" end)' "$TMP/out.json"; }
all_why() { [ "$(why examples/s1)" = "$1" ] && [ "$(why examples/s2)" = "$1" ] && [ "$(why examples/s3)" = "$1" ]; }
# The change the cases build on: one root attribute, concat/compact, as a plain expression change
plain_change() { ed main.tf 's/compact\(concat\((aws_security_group\.this\[\*\]\.id, var\.security_groups)\)\)/concat($1)/'; }

t_covered() {
  fresh; reset_knobs; plain_change; run_case || return 1
  all_why covered && jq -e --arg h "$HEAD" --arg b "$BASE" '.format == 1 and .head_sha == $h and .base_sha == $b
    and (.uncovered == []) and ([.covered[] | .gate] == ["G3", "G3", "G3"])
    and ([.covered[].path] == ["examples/s1/main.tf", "examples/s2/main.tf", "examples/s3/main.tf"])
    and all(.covered[]; .witnesses == [{attribute: "security_groups", example: "examples/e1", address: "module.lb.aws_lb.this"}])' "$TMP/out.json" > /dev/null
}

for sh in bash zsh; do
  SH=$sh
  t_covered; check "$sh: one root attribute, concat and compact, 6 planned 3 skipped for G3: all covered" $?
done
SH=bash

t_two_files() { # the second changed file is reached only by a skipped example
  fresh; reset_knobs; plain_change; ed modules/other/main.tf 's/var\.name/var.topic_name/'
  run_case && all_why no-witness
}
t_two_files; check "two changed files, one reached only by a skipped example: no-witness" $?

t_shared_exec() {
  fresh; reset_knobs
  ed main.tf 's/(  subnets         = var\.subnets\n)/$1\n  provisioner "local-exec" {\n    command = "true"\n  }\n/'
  run_case && all_why change-not-allowed
}
t_shared_exec; check "a local-exec added to a shared module: change-not-allowed" $?

t_gated_exec() {
  fresh; reset_knobs; plain_change
  printf 'resource "aws_eip" "e" {\n  provisioner "local-exec" {\n    command = "true"\n  }\n}\n' >> "$C/examples/s1/main.tf"
  run_case && all_why change-not-allowed
}
t_gated_exec; check "a local-exec added to a gated example: change-not-allowed" $?

t_new_hit() { # a plain literal the G3 patterns still match: the head hit set grows
  fresh; reset_knobs; ed main.tf 's/(var\.security_groups)\)\)/$1, ["provider::x"]))/'
  run_case && all_why hit-set-differs
}
t_new_hit; check "a new hit in a shared file at head: hit-set-differs" $?

t_relabel() {
  fresh; reset_knobs; plain_change; BGEDIT='s/^hit G3 examples\/s1\/main.tf$/hit G1 examples\/s1\/main.tf/m'
  run_case && [ "$(why examples/s1)" = hit-set-differs ] && [ "$(why examples/s2)" = covered ]
}
t_relabel; check "a relabeled hit at base: hit-set-differs for that directory only" $?

t_dir_md() {
  fresh; reset_knobs; plain_change; printf 'More.\n' >> "$C/examples/s1/README.md"
  run_case && [ "$(why examples/s1)" = dir-changed ] && [ "$(why examples/s2)" = covered ] && [ "$(why examples/s3)" = covered ]
}
t_dir_md; check "a document under a skipped directory changed: dir-changed for it alone" $?

dir_change() { # name, shell commands under the clone
  fresh; reset_knobs; plain_change; (cd "$C" && eval "$2")
  run_case && all_why change-not-allowed
}
dir_change "a file added under a skipped directory" 'printf "x\n" > examples/s1/notes.md'
check "a file added under a skipped directory: change-not-allowed" $?
dir_change "a file deleted under a skipped directory" 'rm examples/s1/README.md'
check "a file deleted under a skipped directory: change-not-allowed" $?
dir_change "a file renamed under a skipped directory" 'git mv examples/s1/README.md examples/s1/GUIDE.md'
check "a file renamed under a skipped directory: change-not-allowed" $?
dir_change "a .tf modified under a skipped directory" 'perl -pi -e "s/name = \"x\"/name = \"y\"/" examples/s1/main.tf'
check "a .tf modified under a skipped directory: change-not-allowed" $?

witness() { # name, jq over each addresses file, expected reason for all
  fresh; reset_knobs; plain_change; ADDRJQ=$2
  run_case && all_why "$3"
}
witness count0 'del(.addresses[] | select(. == "module.lb.aws_lb.this")) | del(.attributes["module.lb.aws_lb.this"])' no-witness
check "count = 0, no planned address: no-witness" $?
witness sensitive '.sensitive["module.lb.aws_lb.this"] = ["security_groups"]' witness-sensitive
check "the witness attribute marked sensitive: witness-sensitive" $?
witness nosens 'del(.sensitive)' witness-sensitive
check "no sensitive key in the record: witness-sensitive" $?
witness nosensaddr 'del(.sensitive["module.lb.aws_lb.this"])' witness-sensitive
check "the address missing from the sensitive map: witness-sensitive" $?
witness otherdir '.module_calls.lb = "../../modules/sub"' no-witness
check "the same full address through a different directory: no-witness" $?
witness registry '.module_calls = {}' no-witness
check "a registry-sourced witness module call: no-witness" $?
witness otherhead '.head_sha = "0000000000000000000000000000000000000000"' no-witness
check "a witness record for another head SHA: no-witness" $?
witness nohead 'del(.head_sha)' no-witness
check "a witness record with no head SHA: no-witness" $?

t_first_ok() { # the first example is sensitive, the second is not: the second is the witness
  fresh; reset_knobs; plain_change
  run_case || return 1
  jq '.sensitive["module.lb.aws_lb.this"] = ["security_groups"]' "$TMP/addr/addresses-1.json" > "$TMP/a1" && mv "$TMP/a1" "$TMP/addr/addresses-1.json"
  recheck || return 1
  all_why covered && [ "$(q 'all(.covered[]; .witnesses[0].example == "examples/e2")')" = 0 ]
}
t_first_ok; check "the first qualifying example in path order is the witness" $?

t_deep() { # a change in modules/sub reached through the root module: two module levels
  fresh; reset_knobs; ed modules/sub/main.tf 's/protocol = "HTTP"/protocol = "HTTPS"/'
  EX="examples/e1 examples/e2 examples/e3 examples/e4 examples/e6 examples/s1 examples/s2 examples/s3"
  run_case; local s=$?; EX="examples/e1 examples/e2 examples/e3 examples/e4 examples/e5 examples/e6 examples/s1 examples/s2 examples/s3"
  [ "$s" = 0 ] && all_why no-witness
}
t_deep; check "a deeper module chain only (v1 limit): no-witness" $?

t_direct_sub() { # the same change, with an example that calls modules/sub directly
  fresh; reset_knobs; ed modules/sub/main.tf 's/protocol = "HTTP"/protocol = "HTTPS"/'
  run_case && all_why covered && [ "$(q 'all(.covered[]; .witnesses == [{attribute: "protocol", example: "examples/e5", address: "module.sub.aws_lb_listener.this"}])')" = 0 ]
}
t_direct_sub; check "a submodule called directly by an example: covered" $?

na() { # name, file, perl substitution: a change the allow-list refuses
  fresh; reset_knobs; ed "$2" "$3"
  run_case && all_why change-not-allowed
}
while IFS='|' read -r name file sub; do
  [ -n "$name" ] || continue
  na "$name" "$file" "$sub"; check "change-not-allowed: $name" $?
done <<'EOF'
wrapper only|wrappers/main.tf|s/source = "..\/"/source = "..\/\/"/
versions only|versions.tf|s/>= 5.0/>= 6.0/
a variable default|variables.tf|s/default = "x"/default = "y"/
a local|main.tf|s/name = var.name\n}\n\noutput/name = var.tags\n}\n\noutput/
an output|main.tf|s/value = aws_lb.this.arn/value = aws_lb.this.id/
a nested block attribute|main.tf|s/enabled = true/enabled = false/
a dynamic block|main.tf|s/  access_logs \{/  dynamic "access_logs" {\n    for_each = [1]\n    content {}\n  }\n  access_logs {/
count|main.tf|s/count = var.create \? 1 : 0/count = 1/
for_each|main.tf|s/count = var.create \? 1 : 0/for_each = var.groups/
lifecycle|main.tf|s/ignore_changes = \[tags\]/ignore_changes = [name]/
depends_on|main.tf|s/(  tags            = var.tags\n)/$1  depends_on      = [aws_security_group.this]\n/
an added attribute|main.tf|s/(  tags            = var.tags\n)/$1  idle_timeout    = 60\n/
an attribute added between two others|main.tf|s/(  security_groups = [^\n]*\n)/$1  idle_timeout    = 60\n/
a module source|main.tf|s/source = ".\/modules\/sub"/source = ".\/modules\/sub\/"/
a module argument|main.tf|s/port   = 80/port   = 81/
a deleted resource|main.tf|s/data "aws_iam_policy_document" "this" \{\n  statement \{\n    actions = \["s3:GetObject"\]\n  \}\n\}\n\n//
a renamed resource|main.tf|s/resource "aws_lb" "this"/resource "aws_lb" "main"/
lookup with a default|main.tf|s/subnets         = var.subnets/subnets         = lookup(var.cfg, "subnets", [])/
try with a fallback|main.tf|s/subnets         = var.subnets/subnets         = try(var.cfg.subnets, [])/
merge|main.tf|s/tags            = var.tags/tags            = merge(var.tags, {})/
a conditional|main.tf|s/subnets         = var.subnets/subnets         = var.on ? var.subnets : []/
a for expression|main.tf|s/subnets         = var.subnets/subnets         = [for s in var.subnets : s]/
file()|main.tf|s/subnets         = var.subnets/subnets         = file("x")/
templatefile()|main.tf|s/subnets         = var.subnets/subnets         = templatefile("x", {})/
jsondecode()|main.tf|s/subnets         = var.subnets/subnets         = jsondecode(var.s)/
a count. reference|main.tf|s/name            = var.name\n  security/name            = "x-\${count.index}"\n  security/
an each. reference|main.tf|s/name            = var.name\n  security/name            = each.key\n  security/
an operator|main.tf|s/subnets         = var.subnets/subnets         = var.subnets + 1/
a comment line changed|main.tf|s/(  subnets         = var.subnets\n)/$1  # note\n/
a count from one variable to another|meta.tf|s/count = var.n/count = var.m/
EOF

t_md_only() { fresh; reset_knobs; printf 'More.\n' >> "$C/README.md"; run_case && all_why change-not-allowed; }
t_md_only; check "a *.md only change and no .tf change: change-not-allowed (inert, the renderer handles it)" $?

t_md_with() { fresh; reset_knobs; plain_change; printf 'More.\n' >> "$C/README.md"; run_case && all_why covered; }
t_md_with; check "a document change alongside a covered change: still covered" $?

t_md_added() { fresh; reset_knobs; plain_change; printf 'New.\n' > "$C/CHANGES.md"; run_case && all_why change-not-allowed; }
t_md_added; check "a document added alongside a covered change: change-not-allowed" $?

t_g0_g3() {
  fresh; reset_knobs; plain_change; COVJQ='.unplanned += [{dir: "examples/s1", reason: "plan gate G0"}]'
  run_case && [ "$(why examples/s1)" = not-sole-reason ] && [ "$(why examples/s2)" = covered ]
}
t_g0_g3; check "a directory skipped for G3 and G0: not-sole-reason" $?

t_g0() {
  fresh; reset_knobs; plain_change
  COVJQ='.unplanned[0].reason = "plan gate G0" | .unplanned += [{dir: "examples/e9", reason: "code-error, merge base not planned"}]'
  run_case && [ "$(why examples/s1)" = wrong-gate-class ] && [ "$(why examples/e9)" = wrong-gate-class ] && [ "$(why examples/s2)" = covered ]
}
t_g0; check "a G0 skip and a failed plan: wrong-gate-class" $?

t_unresolved() {
  fresh; reset_knobs; plain_change; run_case || return 1
  recheck --base unresolved || return 1
  all_why merge-base-unresolved && [ "$(q '.base_sha == null and .covered == []')" = 0 ]
}
t_unresolved; check "an unresolvable merge base: merge-base-unresolved" $?

t_base_missing() { fresh; reset_knobs; plain_change; GATES=0; run_case && all_why base-record-missing; }
t_base_missing; check "no base gate record: base-record-missing" $?
t_base_partial() {
  fresh; reset_knobs; plain_change; BGEDIT='s/^done examples\/s2\n//m'
  run_case && [ "$(why examples/s2)" = base-record-missing ] && [ "$(why examples/s1)" = covered ]
}
t_base_partial; check "a partial base gate record: base-record-missing for the directory it lacks" $?
t_base_cut() { fresh; reset_knobs; plain_change; BGEDIT='s/^end\n\z//m'; run_case && all_why base-record-missing; }
t_base_cut; check "a base gate record with no end line: base-record-missing" $?
t_base_stale() {
  fresh; reset_knobs; plain_change; BGEDIT='s/^skip-gates 1 [0-9a-f]{40}$/skip-gates 1 1111111111111111111111111111111111111111/m'
  run_case && all_why base-record-missing
}
t_base_stale; check "a stale base gate record: base-record-missing" $?

t_head_mismatch() {
  fresh; reset_knobs; plain_change; run_case || return 1
  recheck --head "$BASE" || return 1
  all_why head-mismatch
}
t_head_mismatch; check "the clone not at --head: head-mismatch" $?

t_runner_record() {
  fresh; reset_knobs; plain_change; run_case || return 1
  perl -pi -e 's/^plan pass mode: laptop$/plan pass mode: runner/' "$TMP/record.txt"
  recheck || return 1
  all_why plan-record-unusable
}
t_runner_record; check "a runner record: plan-record-unusable" $?

t_downloaded_hit() { # a downloaded first hit while the clone scope has hits: the record and the clone disagree
  fresh; reset_knobs; plain_change; run_case || return 1
  # the s1 block reads as if every hit were downloaded, as a stale or forged record would
  perl -0pi -e 's/(example: examples\/s1\n)(gate-hit [^\n]*\n)*plan: [^\n]*/${1}gate-hit G3 downloaded\/x\/main.tf:11\nplan: plan gate G3 downloaded\/x\/main.tf:11 (1 hits)/' "$TMP/record.txt"
  recheck || return 1
  [ "$(why examples/s1)" = hit-set-differs ] && [ "$(why examples/s2)" = covered ]
}
t_downloaded_hit; check "a downloaded first hit while the clone scope has hits: hit-set-differs" $?

EXD="$EX examples/d1"
DLCOV='.unplanned += [{dir: "examples/d1", reason: "plan gate G3"}]'
dl_case() { # extra shell commands under the clone, then the expected reason of examples/d1
  fresh; plain_change; (cd "$C" && eval "$1"); local keep="$EX"; EX="$EXD"; COVJQ="$DLCOV"
  run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/d1)" = "$2" ] && [ "$(why examples/s1)" = covered ]
}
t_dl() { reset_knobs; dl_case : covered && jq -e '.covered[] | select(.dir == "examples/d1") | .downloaded == true and .path == "downloaded/vpc/main.tf" and .gate == "G3"
    and (.witnesses | length) == 1' "$TMP/out.json" > /dev/null && jq -e 'all(.covered[] | select(.dir != "examples/d1"); has("downloaded") | not)' "$TMP/out.json" > /dev/null; }
t_dl; check "an unchanged directory with a G3 hit in a downloaded module and a clean clone scope: covered, downloaded" $?
t_dl_changed() { reset_knobs; dl_case 'printf "More.\n" >> examples/d1/README.md' dir-changed; }
t_dl_changed; check "the same directory changed: dir-changed" $?
t_dl_g0() { reset_knobs; DLHITS="G3 downloaded/vpc/main.tf:11
G0 downloaded/vpc/link.tf:0"; dl_case : wrong-gate-class; }
t_dl_g0; check "a G0 hit in a downloaded module: wrong-gate-class" $?
t_dl_noline() {
  reset_knobs; DLHITS="G3 downloaded/vpc/main.tf"; DLPLAN="plan gate G3 downloaded/vpc/main.tf (1 hits)"; dl_case : hit-set-differs
}
t_dl_noline; check "a downloaded hit with no line: hit-set-differs" $?
t_dl_json() {
  reset_knobs; DLHITS="G2 downloaded/modules.json:vpc"; DLPLAN="plan gate G2 downloaded/modules.json:vpc (1 hits)"
  fresh; plain_change; local keep="$EX"; EX="$EXD"; COVJQ='.unplanned += [{dir: "examples/d1", reason: "plan gate G2"}]'
  run_case; local s=$?; EX="$keep"; [ "$s" = 0 ] && [ "$(why examples/d1)" = hit-set-differs ]
}
t_dl_json; check "a downloaded hit that names no line, a modules.json entry: hit-set-differs" $?
t_dl_climb() { reset_knobs; DLHITS="G3 downloaded/../main.tf:1"; DLPLAN="plan gate G3 downloaded/../main.tf:1 (1 hits)"; dl_case : hit-set-differs; }
t_dl_climb; check "a downloaded hit path that climbs out: hit-set-differs" $?
t_dl_missing() { reset_knobs; DLHITS="G3 downloaded/vpc/main.tf:11
G3 bogus"; dl_case : hit-set-differs; }
t_dl_missing; check "a downloaded block with a malformed gate-hit line: hit-set-differs" $?

# --- Review cases: documents Terraform reads, heredocs, forged inputs, links, input counts
t_md_read() { # a document a .tf file reads with file(), reached only by a skipped example
  fresh; reset_knobs; plain_change; printf 'More.\n' >> "$C/modules/other/policy.md"
  run_case && all_why change-not-allowed
}
t_md_read; check "a changed document a .tf file names: change-not-allowed" $?
t_heredoc_open() { # an interpolation left open past a marker-only line: HCL reads on, and so does the parser
  fresh; reset_knobs; plain_change; ed odd.tf 's/acl    = var\.acl/acl    = var.bucket_acl/'
  run_case && all_why no-witness
}
t_heredoc_open; check "a heredoc with an interpolation open past its marker line, a later attribute changed: no-witness for it" $?
t_heredoc_ok() { # the same kind of file with a closed interpolation: the following line is allowed
  fresh; reset_knobs; ed bucket.tf 's/acl    = var\.acl/acl    = var.bucket_acl/'
  ADDRJQ='.addresses += ["module.lb.aws_s3_bucket_policy.this"] | .attributes["module.lb.aws_s3_bucket_policy.this"] = ["acl"]
    | .sensitive["module.lb.aws_s3_bucket_policy.this"] = []'
  run_case && all_why covered
}
t_heredoc_ok; check "a line after a closed heredoc changed: covered" $?
t_heredoc_body() { fresh; reset_knobs; ed bucket.tf 's/\$\{var\.arn\}/${var.bucket_arn}/'; run_case && all_why change-not-allowed; }
t_heredoc_body; check "a heredoc body changed: change-not-allowed" $?
t_block_comment() { fresh; reset_knobs; plain_change; ed bucket.tf 's/(  acl    = var\.acl\n)/$1  \/* note *\/\n/'; run_case && all_why change-not-allowed; }
t_block_comment; check "a /* comment added: change-not-allowed" $?
t_base_plain() { # the head expression is plain, the base one is a conditional
  fresh; reset_knobs; ed main.tf 's/var\.drop != null \? var\.drop : false/var.drop/'
  ADDRJQ='.attributes["module.lb.aws_lb.this"] += ["drop_invalid_header_fields"]'
  run_case && all_why change-not-allowed
}
t_base_plain; check "a base expression that is not plain: change-not-allowed" $?
t_two_attrs() { # two attributes on adjacent lines are two changed attributes, each with a witness
  fresh; reset_knobs; plain_change; ed main.tf 's/(  name            = )var\.name/${1}var.lb_name/'; run_case && all_why covered \
    && jq -e 'all(.covered[]; [.witnesses[].attribute] == ["name", "security_groups"])' "$TMP/out.json" > /dev/null
}
t_two_attrs; check "two changed attributes on adjacent lines: covered, a witness each" $?
t_between() { fresh; reset_knobs; plain_change; ed main.tf 's/(\nlocals \{)/\n# note\n$1/'; run_case && all_why change-not-allowed; }
t_between; check "a comment between blocks beside a plain change: change-not-allowed" $?
t_struct() { fresh; reset_knobs; plain_change; ed main.tf 's/(  subnets         = var\.subnets\n)/$1  idle_timeout    = 60\n/'; run_case && all_why change-not-allowed; }
t_struct; check "an attribute added beside a plain change: change-not-allowed" $?
t_non_ascii() {
  fresh; reset_knobs; ed main.tf 's/(  name            = )var\.name/${1}"caf\x{c3}\x{a9}"/'
  run_case && all_why covered
}
t_non_ascii; check "a non-ASCII byte in a changed string: a plain change, covered" $?
t_cr() { fresh; reset_knobs; ed main.tf 's/(  subnets         = var\.subnets)\n/$1\r\n/'; run_case && all_why change-not-allowed; }
t_cr; check "a carriage return in a changed line: change-not-allowed" $?
t_forged() { # the patch claims another expression than the head file holds
  fresh; reset_knobs; plain_change; run_case || return 1
  jq '.[0].patch |= (split("\n") | map(if startswith("-  security_groups") then "-  security_groups = var.a"
        elif startswith("+  security_groups") then "+  security_groups = var.security_groups" else . end) | join("\n"))' \
    "$TMP/files.json" > "$TMP/f2" && mv "$TMP/f2" "$TMP/files.json"
  recheck && all_why change-not-allowed
}
t_forged; check "a patch that does not match the head file: change-not-allowed" $?
t_nopatch() { fresh; reset_knobs; plain_change; run_case || return 1; jq 'del(.[0].patch)' "$TMP/files.json" > "$TMP/f2" && mv "$TMP/f2" "$TMP/files.json"; recheck && all_why change-not-allowed; }
t_nopatch; check "a .tf file with no patch: change-not-allowed" $?
t_status_changed() { fresh; reset_knobs; plain_change; run_case || return 1; jq '.[0].status = "changed"' "$TMP/files.json" > "$TMP/f2" && mv "$TMP/f2" "$TMP/files.json"; recheck && all_why change-not-allowed; }
t_status_changed; check "a file with status changed: change-not-allowed" $?
t_gate_mismatch() { fresh; reset_knobs; plain_change; COVJQ='.unplanned[0].reason = "plan gate G2"'; run_case && [ "$(why examples/s1)" = plan-record-unusable ] && [ "$(why examples/s2)" = covered ]; }
t_gate_mismatch; check "a record gate other than the coverage reason: plan-record-unusable" $?
t_head_g0() { # a G0 hit beside the G3 hit, the same at head and base
  fresh; reset_knobs; plain_change; local keep="$EX"; EX="$EX examples/d2"; COVJQ='.unplanned += [{dir: "examples/d2", reason: "plan gate G3"}]'
  run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/d2)" = wrong-gate-class ] && [ "$(why examples/s1)" = covered ]
}
t_head_g0; check "a G0 hit at head beside a G3 coverage reason: wrong-gate-class" $?
t_link_dir() { # examples/l1 links to shared/l1; a change there changes the example
  fresh; reset_knobs; plain_change; printf 'More.\n' >> "$C/shared/l1/README.md"
  local keep="$EX"; EX="$EX examples/l1"; COVJQ='.unplanned += [{dir: "examples/l1", reason: "plan gate G3"}]'
  run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/l1)" = dir-changed ] && [ "$(why examples/s1)" = covered ]
}
t_link_dir; check "a change in the target of a linked example directory: dir-changed" $?
t_link_ok() {
  fresh; reset_knobs; plain_change; local keep="$EX"; EX="$EX examples/l1"; COVJQ='.unplanned += [{dir: "examples/l1", reason: "plan gate G3"}]'
  run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/l1)" = covered ] && [ "$(q '.covered[] | select(.dir == "examples/l1") | .path == "shared/l1/main.tf"')" = 0 ]
}
t_link_ok; check "a linked example directory left alone: covered" $?
t_count() { fresh; reset_knobs; plain_change; NCH=7; run_case && all_why files-incomplete; }
t_count; check "a files list shorter than the changed file count: files-incomplete" $?
t_example_other() { fresh; reset_knobs; plain_change; ADDRJQ='.example = "examples/zz"'; run_case && all_why no-witness; }
t_example_other; check "an addresses file for another example: no-witness" $?
t_example_none() { fresh; reset_knobs; plain_change; ADDRJQ='del(.example)'; run_case && all_why no-witness; }
t_example_none; check "an addresses file with no example: no-witness" $?

# --- The merge base absent from the clone, and duplicate hits
NOBASE=1111111111111111111111111111111111111111
t_gates_nobase() {
  fresh; reset_knobs; plain_change; run_case || return 1
  local e; e="$("$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$NOBASE" --coverage "$TMP/coverage.json" --out "$TMP/bg4.txt" 2>&1)"
  [ $? = 3 ] && [ ! -e "$TMP/bg4.txt" ] && [ "$e" = "skip-coverage.sh: the base commit is not in the clone; fetch it first" ]
}
t_gates_nobase; check "gates with a base commit the clone does not hold: exit 3, its message, no record" $?
t_check_nobase() {
  fresh; reset_knobs; plain_change; run_case || return 1
  recheck --base "$NOBASE" && all_why merge-base-unresolved && [ "$(q '.base_sha == null and .covered == []')" = 0 ]
}
t_check_nobase; check "check with a base commit the clone does not hold: merge-base-unresolved" $?
t_dup_both() { # the per-file gates print the s1 hit twice at head and at base; the record, like the pass, once
  fresh; reset_knobs; plain_change; run_case || return 1
  [ "$(grep -c '^hit G3 examples/s1/main.tf$' "$TMP/base-gates.txt")" = 2 ] && grep -q '^plan: plan gate G3 examples/s1/main.tf:[0-9]* (1 hits)$' "$TMP/record.txt" \
    && all_why covered
}
t_dup_both; check "a hit printed twice at head and at base: covered" $?
t_dup_one() { # the base record holds the s1 hit once, the head twice
  fresh; reset_knobs; plain_change; BGEDIT='s/^(hit G3 examples\/s1\/main\.tf\n)\1/$1/m'
  run_case && [ "$(why examples/s1)" = hit-set-differs ] && [ "$(why examples/s2)" = covered ]
}
t_dup_one; check "a hit printed twice on one side only: hit-set-differs" $?

# --- Design skips (skip-coverage.md, Design skips): examples/v1 was denied a data source read at
# head and at the merge base, its class environment (access-denied) with its denied lines, beside
# the three gate skips; the same witnesses, no base hit.
EXV="$EX examples/v1"
VCOV='.unplanned += [{dir: "examples/v1", reason: "environment (access-denied)"}]'
v_case() { # extra shell commands under the clone, then the expected reason of examples/v1
  fresh; plain_change; (cd "$C" && eval "$1"); local keep="$EX"; EX="$EXV"; COVJQ="$VCOV${VCOVX:-}"
  run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = "$2" ]
}
v_re() { # after v_case: check again with these arguments, then the expected reason of examples/v1
  local w="$1"; shift; recheck "$@" && [ "$(why examples/v1)" = "$w" ]
}
t_v() { reset_knobs; v_case : covered && all_why covered \
  && jq -e '[.covered[] | select(.dir == "examples/v1")] == [{dir: "examples/v1", gate: "design", reason: "access-denied",
       witnesses: [{attribute: "security_groups", example: "examples/e1", address: "module.lb.aws_lb.this"}]}]' "$TMP/out.json" > /dev/null; }
for sh in bash zsh; do
  SH=$sh
  t_v; check "$sh: design skip, denied a data source read at head and base, with a witness: covered" $?
done
SH=bash
t_v_timeout() { reset_knobs; VCLASS='environment (timeout)'; VCOVX=' | .unplanned[-1].reason = "environment (timeout)"'; v_case : wrong-gate-class; }
t_v_timeout; check "design skip: a timeout is transient, never covered: wrong-gate-class" $?
for r in output-cap network throttling credentials sandbox registry plugin; do
  reset_knobs; VCLASS="environment ($r)"; VCOVX=" | .unplanned[-1].reason = \"environment ($r)\""; v_case : wrong-gate-class
  check "design skip: environment ($r) is no design reason: wrong-gate-class" $?
done
t_v_sole() { reset_knobs; VCOVX=' | .unplanned += [{dir: "examples/v1", reason: "plan gate G3"}]'; v_case : not-sole-reason; }
t_v_sole; check "design skip: a directory with a second reason: not-sole-reason" $?
t_v_head() { reset_knobs; v_case : covered && v_re head-mismatch --head "$BASE"; }
t_v_head; check "design skip: the clone not at --head: head-mismatch" $?
t_v_count() { reset_knobs; NCH=7; v_case : files-incomplete; }
t_v_count; check "design skip: a files list shorter than the changed file count: files-incomplete" $?
t_v_record() { reset_knobs; VCLASS='planned | Plan: 1 to add, 0 to change, 0 to destroy.'; v_case : plan-record-unusable; }
t_v_record; check "design skip: a record that planned the example: plan-record-unusable" $?
t_v_nodenied() { reset_knobs; VLINES='base: environment (access-denied)'; v_case : denial-unproven; }
t_v_nodenied; check "design skip: no denied line, another error beside the denial: denial-unproven" $?
t_v_twodenied() { reset_knobs; VLINES="denied: data.aws_ssm_parameter.p
$VDEF"; v_case : denial-unproven; }
t_v_twodenied; check "design skip: two denied lines: denial-unproven" $?
t_v_baddenied() { reset_knobs; VLINES="${VDEF//data.aws_ssm_parameter.p/aws_lb.this}"; v_case : denial-unproven; }
t_v_baddenied; check "design skip: a denial on a managed resource: denial-unproven" $?
t_v_hit() { reset_knobs; v_case 'printf "\ndata \"aws_ssm_parameter\" \"q\" {\n  name = \"x\"\n}\n" >> bucket.tf' change-not-allowed; }
t_v_hit; check "design skip: a data block added: change-not-allowed" $?
t_v_data() { # a changed top-level data attribute can change what the plan reads: never a design skip
  reset_knobs; fresh; ed data.tf 's/var\.policy_version/var.version_override/'
  ADDRJQ='.addresses += ["module.lb.data.aws_iam_policy_document.extra"] | .attributes["module.lb.data.aws_iam_policy_document.extra"] = ["version"]
    | .sensitive["module.lb.data.aws_iam_policy_document.extra"] = []'
  local keep="$EX"; EX="$EXV"; COVJQ="$VCOV"; run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = change-not-allowed ] && [ "$(why examples/s1)" = covered ]
}
t_v_data; check "design skip: a changed data source attribute: change-not-allowed, the gate skips still covered" $?
t_v_ref() { # aws_lb.this.subnets is read by a data source of data.tf
  reset_knobs; fresh; ed main.tf 's/subnets         = var\.subnets/subnets         = var.subnet_ids/'
  local keep="$EX"; EX="$EXV"; COVJQ="$VCOV"; run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = attribute-referenced ]
}
t_v_ref; check "design skip: a changed attribute a data source reads by name: attribute-referenced" $?
t_v_whole() { # aws_security_group.this is read whole by a data source of data.tf
  reset_knobs; fresh; ed main.tf 's/(count = var\.create \? 1 : 0\n  name  = )var\.name/${1}var.sg_name/'
  local keep="$EX"; EX="$EXV"; COVJQ="$VCOV"; run_case; local s=$?; EX="$keep"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = attribute-referenced ]
}
t_v_whole; check "design skip: a changed attribute of a resource read whole: attribute-referenced" $?
t_v_dir() { reset_knobs; v_case 'printf "More.\n" >> examples/v1/README.md' dir-changed; }
t_v_dir; check "design skip: a change under the example itself: dir-changed" $?
t_v_unres() { reset_knobs; v_case : covered && v_re merge-base-unresolved --base unresolved; }
t_v_unres; check "design skip: an unresolvable merge base: merge-base-unresolved" $?
t_v_basenew() { reset_knobs; VLINES='denied: data.aws_ssm_parameter.p
base: new under this change'; v_case : base-not-denied; }
t_v_basenew; check "design skip: the example planned at the merge base: base-not-denied" $?
t_v_baseother() { reset_knobs; VLINES="${VDEF%data.aws_ssm_parameter.p}data.aws_ssm_parameter.other"; v_case : base-not-denied; }
t_v_baseother; check "design skip: denied on other data sources at the merge base: base-not-denied" $?
t_v_nobase() { reset_knobs; VLINES='denied: data.aws_ssm_parameter.p
base: not available'; v_case : base-not-denied; }
t_v_nobase; check "design skip: no merge base plan: base-not-denied" $?
t_v_twobase() { reset_knobs; VLINES="$VDEF
base: environment (access-denied)"; v_case : base-not-denied; }
t_v_twobase; check "design skip: two base lines, one of them forged: base-not-denied" $?
t_v_nowit() { reset_knobs; ADDRJQ='.module_calls = {}'; v_case : no-witness; }
t_v_nowit; check "design skip: no planned example witnesses the change: no-witness" $?
t_v_sens() { reset_knobs; ADDRJQ='.sensitive["module.lb.aws_lb.this"] = ["security_groups"]'; v_case : witness-sensitive; }
t_v_sens; check "design skip: the witness attribute marked sensitive: witness-sensitive" $?
t_v_noplan() { # the only candidates planned no changes: no witness planned the change
  reset_knobs; v_case : covered || return 1
  perl -pi -e 's/^plan: planned \| .*/plan: planned-no-changes/' "$TMP/record.txt"
  v_re no-witness
}
t_v_noplan; check "design skip: a witness that did not plan: no-witness" $?
t_v_gated() { # a record that says a gated example was denied a read: its head gate record has a hit
  fresh; reset_knobs; plain_change; run_case || return 1
  perl -0pi -e 's/(example: examples\/s1\n)(gate-hit [^\n]*\n)*plan: [^\n]*/${1}plan: environment (access-denied)\n'"${VDEF//$'\n'/\\n}"'/' "$TMP/record.txt"
  jq '.unplanned[0].reason = "environment (access-denied)"' "$TMP/coverage.json" > "$TMP/c2" && mv "$TMP/c2" "$TMP/coverage.json"
  recheck && [ "$(why examples/s1)" = hit-set-differs ]
}
t_v_gated; check "design skip: a gate hit in the example's scope at head: hit-set-differs" $?
t_v_nohead() { # no head gate record (plan-pass.sh fails at head): hit-set-differs, never covered
  reset_knobs; v_case : covered || return 1
  local d="$TMP/nohead-$RANDOM"; mkdir -p "$d"; cp "${SC%/*}/skip-coverage.sh" "${SC%/*}/skip-coverage.jq" "${SC%/*}/facts-resolve.sh" "$d/"
  printf 'exit 1\n' > "$d/plan-pass.sh"
  "$SH" "$d/skip-coverage.sh" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" --changed-files "$(jq length "$TMP/files.json")" > "$TMP/out.json" \
    && [ "$(why examples/v1)" = hit-set-differs ]
}
t_v_nohead; check "design skip: no head gate record: hit-set-differs" $?
# Runner mode: the same denial under the host's own lines, beside a covered recorded exception
ROLE='exception: example assumes a role in another account'
v_runner() { # extra lines of the excepted example examples/r1 ("" for none), the class of r1's plan line
  fresh; reset_knobs; plain_change; commit; filesjson
  rm -rf "$TMP/addr"; mkdir -p "$TMP/addr"
  { echo "plan pass mode: runner"; i=0
    for e in examples/e1 examples/e2 examples/v1 examples/r1; do
      i=$((i + 1)); echo "host example $i: $e"; echo "example: $e"
      case "$e" in
        examples/v1) echo "plan: environment (access-denied)"; printf '%s\n' "$VDEF" ;;
        examples/r1) echo "plan: $2"; [ -z "$1" ] || printf '%s\n' "$1" ;;
        *) echo "plan: planned | Plan: 3 to add, 0 to change, 0 to destroy."
           jq -n --arg h "$HEAD" --arg e "$e" '{addresses: ["module.lb.aws_lb.this"], attributes: {"module.lb.aws_lb.this": ["security_groups"]},
             module_calls: {lb: "../../"}, sensitive: {"module.lb.aws_lb.this": []}, head_sha: $h, example: $e}' > "$TMP/addr/addresses-$i.json" ;;
      esac
    done; echo "plan summary: 4 examples, 2 planned, 1 exceptions, 1 other"; } > "$TMP/record.txt"
  jq -n --arg r "$3" '{schema_version: 1, class: "partial", inert: false,
    unplanned: [{dir: "examples/v1", reason: "environment (access-denied)"}, {dir: "examples/r1", reason: $r}]}' > "$TMP/coverage.json"
  "$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/base-gates.txt" --mode runner
  "$SH" "$SC" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" \
    --changed-files "$(jq length "$TMP/files.json")" --mode runner > "$TMP/out.json"
}
t_v_runner() { v_runner "" "$ROLE" "$ROLE" && [ "$(why examples/v1)" = covered ] && [ "$(why examples/r1)" = covered ] \
  && [ "$(q '[.covered[] | .gate] == ["design", "role"]')" = 0 ]; }
t_v_runner; check "design skip: runner mode, beside a covered recorded exception: both covered" $?
t_v_runner_x() { # r1 has the role exception hit in the runner gates: a denial recorded for it is forged
  v_runner "$VDEF" 'environment (access-denied)' 'environment (access-denied)' && [ "$(why examples/r1)" = hit-set-differs ] && [ "$(why examples/v1)" = covered ]; }
t_v_runner_x; check "design skip: runner mode, an exception hit in the example's scope: hit-set-differs" $?
t_v_runner_base() { v_runner 'denied: data.aws_ssm_parameter.p' 'environment (access-denied)' 'environment (access-denied)' && [ "$(why examples/r1)" != covered ]; }
t_v_runner_base; check "design skip: runner mode, no base lines: not covered" $?
t_v_runner_ref() { # runner mode reads the same attribute references
  fresh; reset_knobs; ed main.tf 's/subnets         = var\.subnets/subnets         = var.subnet_ids/'
  commit; filesjson; local keep="$EX"; EX="$EXV"; records; EX="$keep"
  perl -0pi -e 's/^plan pass mode: laptop\n/plan pass mode: runner\n/; my $i = 0; s/^example: (.*)$/"host example " . ++$i . ": $1\nexample: $1"/mge' "$TMP/record.txt"
  jq -n '{schema_version: 1, class: "partial", inert: false, unplanned: [{dir: "examples/v1", reason: "environment (access-denied)"}]}' > "$TMP/coverage.json"
  recheck --mode runner && [ "$(why examples/v1)" = attribute-referenced ]
}
t_v_runner_ref; check "design skip: runner mode, a changed attribute a data source reads: attribute-referenced" $?

# Runner mode: an example the plan proxy refused hosts by design, environment (refused-host)
HOSTS='identitystore.eu-west-1.amazonaws.com:443 sso.eu-west-1.amazonaws.com:443'
HDEF="refused: $HOSTS
validate: passed
base: environment (refused-host)
base-refused: $HOSTS"
HLINES=$HDEF HEX=examples/h1 HCLASS='environment (refused-host)'
h_reset() { reset_knobs; HLINES=$HDEF; HEX=examples/h1; HCLASS='environment (refused-host)'; }
h_runner() { # extra shell commands under the clone, then the check mode (default runner)
  fresh; plain_change; (cd "$C" && eval "${1:-:}"); commit; filesjson
  rm -rf "$TMP/addr"; mkdir -p "$TMP/addr"
  { echo "plan pass mode: runner"; i=0
    for e in examples/e1 examples/e2 "$HEX"; do
      i=$((i + 1)); echo "host example $i: $e"; echo "example: $e"
      case "$e" in
        "$HEX") echo "plan: $HCLASS"; [ -z "$HLINES" ] || printf '%s\n' "$HLINES" ;;
        *) echo "plan: planned | Plan: 3 to add, 0 to change, 0 to destroy."
           jq -n --arg h "$HEAD" --arg e "$e" '{addresses: ["module.lb.aws_lb.this"], attributes: {"module.lb.aws_lb.this": ["security_groups"]},
             module_calls: {lb: "../../"}, sensitive: {"module.lb.aws_lb.this": []}, head_sha: $h, example: $e} | '"$ADDRJQ" > "$TMP/addr/addresses-$i.json" ;;
      esac
    done; echo "plan summary: 3 examples, 2 planned, 0 exceptions, 1 other"; } > "$TMP/record.txt"
  jq -n --arg d "$HEX" --arg r "$HCLASS" '{schema_version: 1, class: "partial", inert: false, unplanned: [{dir: $d, reason: $r}]}' > "$TMP/coverage.json"
  "$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/base-gates.txt" --mode runner
  "$SH" "$SC" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" \
    --changed-files "$(jq length "$TMP/files.json")" --mode "${2:-runner}" > "$TMP/out.json"
}
h_why() { h_runner "${2:-:}" "${3:-runner}" && [ "$(why "$HEX")" = "$1" ]; }
t_h() { h_reset; h_why covered && jq -e '.covered == [{dir: "examples/h1", gate: "design", reason: "refused-host",
  witnesses: [{attribute: "security_groups", example: "examples/e1", address: "module.lb.aws_lb.this"}]}]' "$TMP/out.json" > /dev/null; }
for sh in bash zsh; do
  SH=$sh
  t_h; check "$sh: refused-host design skip, the same hosts refused at head and base, validated, with a witness: covered" $?
done
SH=bash
t_h_laptop() { h_reset; h_why wrong-gate-class : laptop; }
t_h_laptop; check "refused-host: a laptop pass has no plan proxy, so no such design skip: wrong-gate-class" $?
t_h_ecr() { h_reset; HLINES="${HDEF//$HOSTS/api.ecr-public.us-east-1.amazonaws.com:443}"; h_why denial-unproven; }
t_h_ecr; check "refused-host: a refused host no data source of the example reads: denial-unproven" $?
t_h_types() { h_reset; HEX=examples/h2; h_why denial-unproven; }
t_h_types; check "refused-host: an example with no data block of a mapped type: denial-unproven" $?
t_h_other() { h_reset; HLINES="${HDEF//$HOSTS/es.eu-west-1.amazonaws.com:443}"; h_why denial-unproven; }
t_h_other; check "refused-host: a host off the closed list: denial-unproven" $?
t_h_loose() { h_reset; HLINES="${HDEF//$HOSTS/sso.eu-west-1.amazonaws.com.attacker.example:443}"; h_why denial-unproven; }
t_h_loose; check "refused-host: a host that only starts like a listed one: denial-unproven" $?
t_h_noregion() { h_reset; HLINES="${HDEF//$HOSTS/sso.attacker.amazonaws.com:443}"; h_why denial-unproven; }
t_h_noregion; check "refused-host: a listed service name with no region: denial-unproven" $?
t_h_port() { h_reset; HLINES="${HDEF//$HOSTS/sso.eu-west-1.amazonaws.com:4430}"; h_why denial-unproven; }
t_h_port; check "refused-host: a listed host on another port: denial-unproven" $?
t_h_none() { h_reset; HLINES="${HDEF#*$'\n'}"; h_why denial-unproven; }
t_h_none; check "refused-host: no refused line: denial-unproven" $?
t_h_two() { h_reset; HLINES="refused: $HOSTS
$HDEF"; h_why denial-unproven; }
t_h_two; check "refused-host: two refused lines: denial-unproven" $?
t_h_novalid() { h_reset; HLINES="${HDEF/validate: passed/validate: failed}"; h_why not-validated; }
t_h_novalid; check "refused-host: validate failed at the head: not-validated" $?
t_h_novalidline() { h_reset; HLINES="${HDEF/validate: passed$'\n'/}"; h_why not-validated; }
t_h_novalidline; check "refused-host: no validate line: not-validated" $?
t_h_basehosts() { h_reset; HLINES="${HDEF%$HOSTS}sso.eu-west-1.amazonaws.com:443"; h_why base-not-denied; }
t_h_basehosts; check "refused-host: other hosts refused at the merge base: base-not-denied" $?
t_h_basenet() { h_reset; HLINES="refused: $HOSTS
validate: passed
base: environment (network)"; h_why base-not-denied; }
t_h_basenet; check "refused-host: a merge base ended for another refused host: base-not-denied" $?
t_h_dir() { h_reset; h_why change-not-allowed 'printf "provider \"aws\" {\n  region = \"us-east-1\"\n}\n" >> examples/h1/main.tf'; }
t_h_dir; check "refused-host: a provider block added under the example: change-not-allowed" $?
t_h_readme() { h_reset; h_why dir-changed 'printf "More.\n" >> examples/h1/README.md'; }
t_h_readme; check "refused-host: any change under the example: dir-changed" $?
t_h_baseplanned() { h_reset; HLINES="${HDEF/base: environment (refused-host)/base: new under this change}"; h_why base-not-denied; }
t_h_baseplanned; check "refused-host: a merge base that planned beside an equal base-refused line: base-not-denied" $?
SSO1='sso.eu-west-1.amazonaws.com:443' IDS1='identitystore.eu-west-1.amazonaws.com:443'
t_h_comment() { h_reset; HEX=examples/h5; HLINES="${HDEF//$HOSTS/$SSO1}"; h_why denial-unproven; }
t_h_comment; check "refused-host: a mapped type named only in a block comment: denial-unproven" $?
t_h_heredoc() { h_reset; HEX=examples/h6; HLINES="${HDEF//$HOSTS/$IDS1}"; h_why denial-unproven; }
t_h_heredoc; check "refused-host: a mapped type named only in a heredoc: denial-unproven" $?
t_h_open() { h_reset; HEX=examples/h7; HLINES="${HDEF//$HOSTS/$SSO1}"; h_why denial-unproven; }
t_h_open; check "refused-host: a file with a block comment that never closes declares no type: denial-unproven" $?
t_h_nowit() { h_reset; ADDRJQ='.module_calls = {}'; h_why no-witness; }
t_h_nowit; check "refused-host: no planned example witnesses the change: no-witness" $?

# The facts engine: missing, too old, failing, or inside the run directory, no .tf change is allowed.
NOFACTS="$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$(dirname "$MF")" | paste -sd: -)"
mkdir -p "$TMP/bin-old" "$TMP/bin-fail"
{ printf '#!/bin/bash\n# an mtf-facts that runs changes but does not list it\n'
  printf 'if [ "$1" = version ]; then echo %s; exit 0; fi\n' "'{\"schema_version\": 1, \"version\": \"v9.9.9\", \"features\": [\"cmd:affected\"], \"reports\": {\"changes\": 1}}'"
  printf 'exec %q "$@"\n' "$MF"; } > "$TMP/bin-old/mtf-facts"
printf '#!/bin/bash\nif [ "$1" = version ]; then exec %q "$@"; fi\nexit 1\n' "$MF" > "$TMP/bin-fail/mtf-facts"
chmod +x "$TMP/bin-old/mtf-facts" "$TMP/bin-fail/mtf-facts"
engine_case() { # PATH
  fresh; reset_knobs; plain_change; local keep="$PATH"; PATH="$1"; run_case; local s=$?; PATH="$keep"
  [ "$s" = 0 ] && all_why change-not-allowed
}
t_engine_missing() { engine_case "$NOFACTS"; }
t_engine_missing; check "no mtf-facts on PATH: change-not-allowed" $?
t_engine_old() { engine_case "$TMP/bin-old:$PATH"; }
t_engine_old; check "an mtf-facts whose version --json lacks cmd:changes: change-not-allowed" $?
t_engine_fail() { engine_case "$TMP/bin-fail:$PATH"; }
t_engine_fail; check "an mtf-facts whose changes fails: change-not-allowed" $?
t_engine_inrun() { mkdir -p "$RUN/bin"; cp "$MF" "$RUN/bin/mtf-facts"; engine_case "$RUN/bin:$PATH"; }
t_engine_inrun; check "an mtf-facts inside the run directory is not run: change-not-allowed" $?

# A report that breaks one guard of the engine's contract is no report: each case tampers one
# thing in the real engine's answer through a stub (the version report with STUB_VJQ, the changes
# report with STUB_JQ) and expects no .tf change allowed, while the untouched answer is allowed.
mkdir -p "$TMP/bin-tamper"
{ printf '#!/bin/bash\n'
  printf '[ "$1" = version ] && { %q "$@" | jq -c "${STUB_VJQ:-.}"; exit 0; }\n' "$MF"
  printf '[ "$1" = changes ] || exec %q "$@"\n' "$MF"
  printf '[ -z "${STUB_SLEEP:-}" ] || sleep "$STUB_SLEEP"\n'
  printf '%q "$@" | jq -c "${STUB_JQ:-.}"\n' "$MF"; } > "$TMP/bin-tamper/mtf-facts"
chmod +x "$TMP/bin-tamper/mtf-facts"
tamper() { # changes filter, version filter, expected reason, shell commands after the plain change
  fresh; reset_knobs; plain_change; eval "${4:-:}"; local keep="$PATH"; PATH="$TMP/bin-tamper:$PATH"
  export STUB_JQ="$1" STUB_VJQ="${2:-.}"; run_case; local s=$?; unset STUB_JQ STUB_VJQ; PATH="$keep"
  [ "$s" = 0 ] && all_why "${3:-covered}"
}
t_tamper_none() { tamper . . covered; }
t_tamper_none; check "an engine answer left as it came is allowed: covered" $?
t_tm_status() { tamper '.files |= map(.status = "added")' . change-not-allowed; }
t_tm_status; check "a file entry that is not modified: change-not-allowed" $?
t_tm_parsed() { tamper '.files |= map(.parsed = false)' . change-not-allowed; }
t_tm_parsed; check "a file entry that did not parse: change-not-allowed" $?
t_tm_noblocks() { # a second changed file, so that the first one still gives a changed attribute
  tamper '.files |= map(if .path == "bucket.tf" then .blocks = [] else . end)' . change-not-allowed "ed bucket.tf 's/acl    = var\\.acl/acl    = var.bucket_acl/'"; }
t_tm_noblocks; check "a modified file entry with no block: change-not-allowed" $?
t_tm_bstatus() { tamper '.files |= map(.blocks |= map(.status = "added"))' . change-not-allowed; }
t_tm_bstatus; check "a block that is not edited: change-not-allowed" $?
t_tm_noattr() { # an edited block with no changed attribute beside the real one
  tamper '.files |= map(if .path == "main.tf" then .blocks += [{address: "aws_x.y", kind: "resource", status: "edited", structural: false, attributes: []}] else . end)' . change-not-allowed; }
t_tm_noattr; check "an edited block with no changed attribute: change-not-allowed" $?
t_tm_dataaddr() { tamper '.files |= map(.blocks |= map(.kind = "data"))' . change-not-allowed; }
t_tm_dataaddr; check "a data block whose address has no data. prefix: change-not-allowed" $?
t_tm_schema() { tamper '.schema_version = 2' . change-not-allowed; }
t_tm_schema; check "a changes report of another schema version: change-not-allowed" $?
t_tm_reports() { tamper . '.reports.changes = 2' change-not-allowed; }
t_tm_reports; check "a version report that gives changes report version 2: change-not-allowed" $?
t_tm_featstr() { tamper . '.features = "cmd:changes"' change-not-allowed; }
t_tm_featstr; check "a features string holding cmd:changes is no feature list: change-not-allowed" $?
t_tm_twodocs() { tamper '., .' . change-not-allowed; }
t_tm_twodocs; check "an engine that prints the report twice: change-not-allowed" $?
t_tm_late() { export SKIP_COVERAGE_FACTS_TIMEOUT=1 STUB_SLEEP=4; tamper . . change-not-allowed; local s=$?; unset SKIP_COVERAGE_FACTS_TIMEOUT STUB_SLEEP; return $s; }
t_tm_late; check "an engine past its deadline: change-not-allowed" $?
t_tm_big() { tamper '. + {pad: ("x" * 17000000)}' . change-not-allowed; }
t_tm_big; check "a report over the 16 MiB cap: change-not-allowed" $?
# The design skip: a bad entry before the real one must not hide a read attribute (the pairs
# were once listed by a jq whose error left an empty list, and the attribute then looked unread).
t_tm_refs() { # a file entry, first, whose block has attributes as a string: the whole report is refused
  reset_knobs; fresh; ed main.tf 's/subnets         = var\.subnets/subnets         = var.subnet_ids/'
  local keep="$EX" kp="$PATH"; EX="$EXV"; COVJQ="$VCOV"; PATH="$TMP/bin-tamper:$PATH"
  export STUB_JQ='.files = [{path: "zz.tf", status: "modified", parsed: true, outside: false, blocks: [{address: "aws_x.y", kind: "resource", status: "edited", structural: false, attributes: "x"}]}] + .files' STUB_VJQ=.
  run_case; local s=$?; unset STUB_JQ STUB_VJQ; EX="$keep"; PATH="$kp"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = change-not-allowed ]
}
t_tm_refs; check "design skip: a malformed block entry before a read attribute: the report is refused, change-not-allowed" $?
t_tm_read() { # a read state outside read, unread and unknown
  reset_knobs; fresh; ed main.tf 's/subnets         = var\.subnets/subnets         = var.subnet_ids/'
  local keep="$EX" kp="$PATH"; EX="$EXV"; COVJQ="$VCOV"; PATH="$TMP/bin-tamper:$PATH"
  export STUB_JQ='.files |= map(.blocks |= map(.attributes |= map(.read = "maybe")))' STUB_VJQ=.
  run_case; local s=$?; unset STUB_JQ STUB_VJQ; EX="$keep"; PATH="$kp"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = change-not-allowed ]
}
t_tm_read; check "design skip: a read state outside the enum: the report is refused, change-not-allowed" $?
t_tm_dupfile() { # a second entry for main.tf with a structural block, after the real one
  tamper '.files += [(.files[] | select(.path == "main.tf") | .blocks |= map(.structural = true))]' . change-not-allowed; }
t_tm_dupfile; check "a report that lists a file twice: change-not-allowed" $?
t_tm_dupdir() { # a forged complete entry for examples/h8 (a directory the engine could not read whole), first
  h_reset; HEX=examples/h8; HLINES="${HDEF//$HOSTS/sso.eu-west-1.amazonaws.com:443}"
  local kp="$PATH"; PATH="$TMP/bin-tamper:$PATH"
  export STUB_JQ='(.data_sources | map(select(.dir == "examples/h1")) | .[0]) as $g | .data_sources = [$g + {dir: "examples/h8"}] + .data_sources' STUB_VJQ=.
  h_why denial-unproven; local s=$?; unset STUB_JQ STUB_VJQ; PATH="$kp"; return $s
}
t_tm_dupdir; check "refused-host: a report that lists a directory twice: denial-unproven" $?
t_relfiles() { # a relative --files reaches the engine, which runs from another directory
  fresh; reset_knobs; plain_change; commit; filesjson; records; coverage
  rm -f "$TMP/base-gates.txt"
  "$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/base-gates.txt" || return 1
  (cd "$TMP" && "$SH" "$SC" check "$RUN" --files files.json --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" --changed-files "$(jq length "$TMP/files.json")" > "$TMP/out.json") || return 1
  all_why covered
}
t_relfiles; check "a relative --files is read by the engine: covered" $?
# The deadline variable is a whole number of seconds, 1 or more: anything else is refused up front.
t_timeout_var() {
  local v s=0
  for v in abc 0 05 -1 '1;sleep 9'; do
    fresh; reset_knobs; plain_change; commit; filesjson; records; coverage
    SKIP_COVERAGE_FACTS_TIMEOUT="$v" "$SH" "$SC" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
      --head "$HEAD" --base "$BASE" --changed-files 1 > /dev/null 2>&1; [ "$?" = 2 ] || s=1
  done
  return $s
}
t_timeout_var; check "SKIP_COVERAGE_FACTS_TIMEOUT that is no whole number of seconds from 1: refused, exit 2" $?
t_h_partial() { h_reset; HEX=examples/h8; HLINES="${HDEF//$HOSTS/sso.eu-west-1.amazonaws.com:443}"; h_why denial-unproven; }
t_h_partial; check "refused-host: a mapped type beside a .tf.json file the engine does not read: denial-unproven" $?
t_tofu() { fresh; reset_knobs; plain_change; printf 'locals {\n  x = aws_lb.this.security_groups\n}\n' > "$C/extra.tofu"; run_case && all_why change-not-allowed; }
t_tofu; check "a .tofu file added beside a plain change: change-not-allowed" $?
t_tofu_read() { # an unchanged .tofu file beside the changed one: its reads are unknown, so a design skip is not covered
  reset_knobs; fresh; printf 'locals {\n  x = 1\n}\n' > "$C/extra.tofu"; G add -A; G commit -qm tofu; local keep="$BASE"; BASE="$(G rev-parse HEAD)"
  G -C "$RUN/base" checkout -q --detach "$BASE"; plain_change
  local k2="$EX"; EX="$EXV"; COVJQ="$VCOV"; run_case; local s=$?; EX="$k2"
  BASE="$keep"; G -C "$RUN/base" checkout -q --detach "$BASE"
  [ "$s" = 0 ] && [ "$(why examples/v1)" = attribute-referenced ]
}
t_tofu_read; check "design skip: a .tofu file in the changed module makes its reads unknown: attribute-referenced" $?

# --- Refused inputs: exit 2, nothing printed
fresh; reset_knobs; plain_change; run_case > /dev/null 2>&1
refused() { # name, arguments after check <run-dir>
  local o; o="$("$SH" "$SC" check "$RUN" "$@" 2> /dev/null)"; local s=$?
  check "refused: $1" "$([ "$s" = 2 ] && [ -z "$o" ]; echo $?)"
}
base_args() { echo --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" --changed-files 1; }
# shellcheck disable=SC2046 # the paths hold no space
refused "a short --head" $(base_args) --head abc --base "$BASE"
# shellcheck disable=SC2046
refused "a --base that is neither a SHA nor unresolved" $(base_args) --head "$HEAD" --base main
refused "no --coverage" --files "$TMP/files.json" --plan "$TMP/record.txt" --head "$HEAD" --base "$BASE"
refused "no --plan" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --head "$HEAD" --base "$BASE"
echo '{"x": 1}' > "$TMP/bad.json"
refused "a files list that is not an array" --files "$TMP/bad.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" --head "$HEAD" --base "$BASE" --changed-files 1
refused "a coverage that is not a coverage object" --files "$TMP/files.json" --coverage "$TMP/bad.json" --plan "$TMP/record.txt" --head "$HEAD" --base "$BASE" --changed-files 1
refused "no --changed-files" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" --head "$HEAD" --base "$BASE"
refused "a --changed-files that is not a count" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" --head "$HEAD" --base "$BASE" --changed-files x
# shellcheck disable=SC2046
refused "an unknown argument" $(base_args) --head "$HEAD" --base "$BASE" --bogus 1
# shellcheck disable=SC2046
o="$("$SH" "$SC" check "$TMP/not-a-run" $(base_args) --head "$HEAD" --base "$BASE" 2> /dev/null)"
check "refused: a run directory of another shape" "$([ $? = 2 ] && [ -z "$o" ]; echo $?)"
"$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$HEAD" --coverage "$TMP/coverage.json" --out "$TMP/bg2.txt" 2> /dev/null
check "refused: a base tree not at --base, and no record written" "$([ $? = 2 ] && [ ! -e "$TMP/bg2.txt" ]; echo $?)"
(cd "$RUN" && "$SH" "$SC" gates "$RUN" --tree base --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/bg3.txt" 2> /dev/null)
check "refused: a relative --tree, and no record written" "$([ $? = 2 ] && [ ! -e "$TMP/bg3.txt" ]; echo $?)"

# The address grammar of the addresses files: managed and data addresses under module calls,
# nothing else.
check "safe_address takes managed and data addresses under module calls" \
  "$(jq -n -e -L "$REF" 'include "skip-coverage";
    ["aws_a.b", "data.aws_a.b", "module.lb.aws_lb.this", "module.lb.module.l-2.data.aws_c.d"] | all(.[]; safe_address)' > /dev/null; echo $?)"
check "safe_address refuses a malformed data address, a key and a quote" \
  "$(jq -n -e -L "$REF" 'include "skip-coverage";
    ["data.aws_bad", "module.m.data.x", "data.data.a.b", "module.m", "aws_a.b[0]", "aws_a.b\"", "module.m[\"k\"].aws_a.b", "aws_a.b\n"]
    | all(.[]; safe_address | not)' > /dev/null; echo $?)"

# --- Negative self-check: each mutation of a temp copy must make its named case fail.
mutate() { # name, perl substitution, case function
  local d="$TMP/mut-$RANDOM"; mkdir -p "$d"; cp "$REF/skip-coverage.sh" "$REF/skip-coverage.jq" "$REF/plan-pass.sh" "$REF/facts-resolve.sh" "$d/"
  perl -0pi -e "$2" "$d/skip-coverage.sh" "$d/skip-coverage.jq"
  if cmp -s "$d/skip-coverage.sh" "$REF/skip-coverage.sh" && cmp -s "$d/skip-coverage.jq" "$REF/skip-coverage.jq"; then
    check "self-check: $1 (the mutation changed nothing)" 1; return
  fi
  local keep="$SC" before="$fails"; SC="$d/skip-coverage.sh"
  "$3" > /dev/null 2>&1; local s=$?
  SC="$keep"; fails="$before"
  check "self-check: $1 is caught" "$([ "$s" != 0 ]; echo $?)"
}
t_merge() { na merge main.tf 's/tags            = var.tags/tags            = merge(var.tags, {})/'; }
t_added_attr() { na added main.tf 's/(  security_groups = [^\n]*\n)/$1  idle_timeout    = 60\n/'; }
t_sens() { witness sensitive '.sensitive["module.lb.aws_lb.this"] = ["security_groups"]' witness-sensitive; }
t_otherhead() { witness otherhead '.head_sha = "0000000000000000000000000000000000000000"' no-witness; }
t_otherdir() { witness otherdir '.module_calls.lb = "../../modules/sub"' no-witness; }
mutate "the hit sets not compared" 's/ or \(\$h\.lines \| sort\) != \(\$b\.lines \| sort\)//' t_relabel
mutate "changes under the directory ignored" 's/elif dir_changed\(\$paths; \$d; \$h; \$b\) then "dir-changed"/elif false then "dir-changed"/' t_dir_md
mutate "the sensitive bit ignored" 's/and \(index\(\$c\.attribute\) == null\)//' t_sens
mutate "the witness head SHA ignored" 's/ and \.head_sha == \$head//' t_otherhead
mutate "the module call directory ignored" 's/\n            and \(\.value \| resolve\(\$b\.dir\)\) == \$c\.dir//' t_otherdir
mutate "an added file allowed" 's/if \.s != "modified" or \.prev != null then "other" else \.kind end/.kind/' t_md_added
mutate "a stale base record accepted" 's/\.\[0\] == \$header and //' t_base_stale
mutate "the merge base not required" 's/elif \(\$base \| sha \| not\) then "merge-base-unresolved"\n//' t_unresolved
mutate "a document a .tf file names allowed" 's/\[ \$\? = 1 \] && ok=true/ok=true/' t_md_read
mutate "the record gate not matched to the reason" 's/ or \$blk\.hit\.gate != \$g\.g//' t_gate_mismatch
mutate "a head G0 hit ignored" 's/         elif any\(\$h\.lines\[\]; startswith\("hit G0 "\)\) then "wrong-gate-class"\n//' t_head_g0
mutate "the real directory of a link ignored" 's/ \+ \[\(\$h\.lines\?, \$b\.lines\?\) \| \.\[\]\? \| select\(startswith\("real "\)\) \| \.\[5:\]\]//' t_link_dir
mutate "the changed file count ignored" 's/\(\$files \| length\) != \$nchanged or //' t_count
mutate "the example of an addresses file ignored" 's/ and \.example == \$b\.dir//' t_example_other
mutate "duplicate hits folded" 's/\| sort\n/| sort -u\n/' t_dup_one
mutate "a base commit missing from the clone not caught by check" 's/ \|\| BASESHA=unresolved//' t_check_nobase
mutate "a downloaded hit with no line accepted" 's/\(\.line \/\/ ""\) \| test\("\^:\[0-9\]\+\$"\)/true/' t_dl_noline
mutate "a downloaded hit taken while the clone scope has hits" 's/ and \(any\(\$h\.lines\[\]; startswith\("hit "\)\) \| not\)//' t_downloaded_hit
mutate "downloaded hits never covered" 's/elif \$dl and \(all/elif \$dl or (all/' t_dl

mutate "a transient reason taken as a design reason" 's/\{"environment \(access-denied\)": "access-denied"\}/{"environment (access-denied)": "access-denied", "environment (timeout)": "timeout"}/' t_v_timeout
mutate "design skips never covered" 's/def design_kind: \{"environment \(access-denied\)": "access-denied"\}/def design_kind: {}/' t_v
mutate "a change under a design-skipped example ignored" 's/     elif dir_changed\(\$x\.paths; \$x\.d; \$x\.h; null\) then "dir-changed"\n//' t_v_dir
mutate "a design skip taken without a witness" 's/     elif \$x\.wp\.nowit != null then \$x\.wp\.nowit\n//' t_v_nowit
mutate "the design record class not checked" 's/ or \$x\.blk\.plan != \$x\.rs\[0\]//' t_v_record
mutate "a gate hit beside a design skip ignored" 's/ or any\(\$x\.h\.lines\[\]; startswith\("hit "\)\)//' t_v_gated
mutate "a changed data source taken for a design skip" 's/ or any\(\$x\.cls\[\]\.attrs\[\]; \(has\("named"\) \| not\) and \(\.address \| startswith\("data\."\)\)\)//' t_v_data
mutate "a second reason of a design skip ignored" 's/  \| \(if \(\$x\.rs \| length\) > 1 then "not-sole-reason"\n     elif/  | (if/' t_v_sole
mutate "a moved clone ignored for a design skip" 's/     elif \(\$x\.headok \| not\) then "head-mismatch"\n//' t_v_head
mutate "a short files list ignored for a design skip" 's/     elif \(\$x\.files \| length\) != \$x\.nchanged or \(\$x\.cls \| length\) != \(\$x\.files \| length\) then "files-incomplete"\n//' t_v_count
mutate "the denial evidence not required" 's/     elif \$k == "access-denied" and \(\(\$x\.blk\.denied \| length\) != 1 or \(\$x\.blk\.denied\[0\] \| denied_set\) == null\) then "denial-unproven"\n//' t_v_nodenied
mutate "a second denied line ignored" 's/\(\$x\.blk\.denied \| length\) != 1 or //' t_v_twodenied
mutate "a denial on a managed resource accepted" 's/safe_address and test\("[^"]*data[^"]*"\)\)/safe_address)/' t_v_baddenied
mutate "a changed attribute a data source reads ignored" 's/     elif any\(\$x\.cls\[\]\.attrs\[\]; "\\\(\.address\) \\\(\.attribute\)" \| IN\(\$x\.refs\[\]\)\) then "attribute-referenced"\n//' t_v_ref
mutate "an unresolved merge base ignored for a design skip" 's/(dir_changed\(\$x\.paths; \$x\.d; \$x\.h; null\) then "dir-changed"\n)     elif \(\$x\.base \| sha \| not\) then "merge-base-unresolved"\n/$1/' t_v_unres
mutate "the merge base denial not required" 's/     elif \$k == "access-denied" and \(\$x\.blk\.base != \["environment \(access-denied\)"\] or \$x\.blk\.base_denied != \$x\.blk\.denied\) then "base-not-denied"\n//' t_v_basenew
mutate "a missing head gate record taken for a design skip" 's/elif \$x\.h == null or \$x\.h\.done != true or /elif /' t_v_nohead
t_module_arg() { na module main.tf 's/port   = 80/port   = 81/'; }
mutate "a value not plain at head allowed" 's/\.plain\.head == true and //' t_merge
mutate "a value not plain at base allowed" 's/ and \.plain\.base == true//' t_base_plain
mutate "a structural edit allowed" 's/ and \.structural == false//' t_struct
mutate "a change outside attribute values allowed" 's/ and \$e\.outside == false//' t_between
mutate "a block of another kind allowed" 's/\(\(\.kind == "resource" and/((true or/' t_module_arg
mutate "a read attribute taken as unread" 's/select\(\.read != "unread"\)/select(false)/' t_v_ref
mutate "the types of an incomplete directory taken" 's/ and \.complete == true//' t_h_partial
mutate "the changes feature not checked" 's/ && facts_has cmd:changes//' t_engine_old
mutate "a binary in the run directory run" 's/facts_resolve "\$RUN" "\$CLONE"/facts_resolve/' t_engine_inrun
mutate "the file status not required" 's/ and \$e\.status == "modified"//' t_tm_status
mutate "the parsed flag not required" 's/ and \$e\.parsed == true//' t_tm_parsed
mutate "a file with no block allowed" 's/ and \(\$e\.blocks \| length\) > 0//' t_tm_noblocks
mutate "the block status not required" 's/all\(\$e\.blocks\[\]; \.status == "edited" and /all($e.blocks[]; /' t_tm_bstatus
mutate "a block with no changed attribute allowed" 's/ and \(\.attributes \| length\) > 0//' t_tm_noattr
mutate "the data. prefix of a data address not required" 's/\(\.kind == "data" and \(\.address \| test\("\^data\\\\\.\[A-Za-z0-9_-\]\+/(.kind == "data" and (.address | test("^[A-Za-z0-9_-]+/' t_tm_dataaddr
mutate "the changes report schema version not checked" 's/\(\.\[0\] \| type == "object" and \.schema_version == 1/(.[0] | type == "object"/' t_tm_schema
mutate "the changes report version not checked" 's/ and \.changes == 1//' t_tm_reports
mutate "one report document not required" 's/CHANGES_SHAPE_JQ=.length == 1 and /CHANGES_SHAPE_JQ='"'"'/' t_tm_twodocs
mutate "the engine deadline replaced by an hour" 's/facts_run "\$FACTS_TIMEOUT" "\$FACTS_CAP"/facts_run 3600 "\$FACTS_CAP"/' t_tm_late
mutate "the engine output cap raised" 's/FACTS_CAP=16777216/FACTS_CAP=99999999/' t_tm_big
mutate "the read state not limited to its enum" 's/\n        and \(\.read == "read" or \.read == "unread" or \.read == "unknown"\)//' t_tm_read
mutate "the report shape and the pairs' status not checked" 's/  && jq -e -s "\$CHANGES_SHAPE_JQ" [^\n]*\n//; s/(> "\$W\/refs\.tmp") \\\n  && LC_ALL=C sort -u "\$W\/refs\.tmp" > "\$W\/refs\.new"; then/$1 || :; LC_ALL=C sort -u "\$W\/refs.tmp" > "\$W\/refs.new"; then/' t_tm_refs
mutate "a file listed twice allowed" 's/\(\.files \| type == "array" and \(map\(\.path\) \| unique \| length\) == length and /(.files | type == "array" and /' t_tm_dupfile
mutate "a data source directory listed twice allowed" 's/\(\.data_sources \| type == "array" and \(map\(\.dir\) \| unique \| length\) == length and /(.data_sources | type == "array" and /' t_tm_dupdir
mutate "a relative --files passed to the engine as given" 's/\ncase "\$FILES" in [^\n]*\n/\n/' t_relfiles
mutate "the deadline variable not checked" 's/\ncase "\$FACTS_TIMEOUT" in [^\n]*\n/\n/' t_timeout_var
mutate "the base denied set not compared" 's/ or \$x\.blk\.base_denied != \$x\.blk\.denied//' t_v_baseother

t_h_link() { h_reset; HEX=examples/hl/h1; h_why denial-unproven; }
t_h_link; check "refused-host: an example directory reached through a link gives no data source types: denial-unproven" $?
mutate "refused-host never a design skip" 's/ \/\/ \(\{"environment \(refused-host\)": "refused-host"\}\[\.\] \/\/ null\)//' t_h
mutate "refused-host taken in laptop mode" 's/if \(\$rs\[0\] \| type == "string" and design_kind != null\) then/if ($rs[0] | type == "string" and design_kind_runner != null) then/' t_h_laptop
mutate "the refused host list not anchored at its end" 's/:443\\\\z"\);/:443");/' t_h_port
mutate "a refused host with no region part" 's/\[a-z\]\{2,4\}\(-\[a-z\]\+\)\{1,2\}-\[0-9\]\{1,2\}/[a-z.]+/' t_h_noregion
mutate "the refused hosts not matched to the example's data sources" 's/\n       or any\(\$x\.blk\.refused\[0\] \| refused_set \| \.\[\]; \. as \$h \| any\(\$x\.types\[\]; \. as \$t \| \$h \| host_reads\(\$t\)\) \| not\)\)/)/' t_h_ecr
mutate "the refused evidence not required" 's/\(\(\$x\.blk\.refused \| length\) != 1 or /((/' t_h_two
mutate "validate not required" 's/     elif \$k == "refused-host" and \$x\.blk\.validate != \["passed"\] then "not-validated"\n//' t_h_novalid
mutate "the merge base refusal not compared" 's/ or \$x\.blk\.base_refused != \$x\.blk\.refused//' t_h_basehosts
mutate "the merge base class of a refused-host skip not compared" 's/\$k == "refused-host" and \(\$x\.blk\.base != \["environment \(refused-host\)"\] or /\$k == "refused-host" and ((/' t_h_baseplanned

# --- Recorded exceptions (skip-coverage.md, Recorded exceptions): a runner-mode record, its
# blocks under the host's own lines, examples/r1 an exception for a role in another account, the
# gate records in runner mode, and the same witnesses.
RX=examples/r1 # the excepted example of the runner cases
records_runner() { # the class of the excepted example's plan line
  rm -rf "$TMP/addr"; mkdir -p "$TMP/addr"
  { echo "plan pass mode: runner"; echo "plan pass budget: 120 minutes"; i=0
    for e in examples/e1 examples/e2 examples/e3 examples/e4 examples/e5 examples/e6 "$RX"; do
      i=$((i + 1)); echo "host example $i: $e"; echo "example: $e"
      case "$e" in
        "$RX") echo "plan: $1" ;;
        *) echo "plan: planned | Plan: 3 to add, 0 to change, 0 to destroy."
           jq -n --arg h "$HEAD" --arg e "$e" '
             {addresses: ["module.lb.aws_lb.this"], attributes: {"module.lb.aws_lb.this": ["name", "security_groups", "subnets", "tags"]},
              module_calls: {lb: "../../"}, sensitive: {"module.lb.aws_lb.this": []}, head_sha: $h, example: $e}' > "$TMP/addr/addresses-$i.json" ;;
      esac
    done
    echo "plan summary: 7 examples, 6 planned, 1 exceptions, 0 other"; } > "$TMP/record.txt"
}
ROLE='exception: example assumes a role in another account'
run_runner() { # class of the plan line [, reason in the coverage] [, gates mode] [, check mode]
  commit; filesjson; records_runner "$1"
  jq -n --arg r "${2:-$1}" --arg d "$RX" '{schema_version: 1, class: "partial", inert: false, unplanned: [{dir: $d, reason: $r}]}' > "$TMP/coverage.json"
  rm -f "$TMP/base-gates.txt"
  "$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/base-gates.txt" --mode "${3:-runner}"
  [ -n "${BGEDIT:-}" ] && perl -0pi -e "$BGEDIT" "$TMP/base-gates.txt"
  "$SH" "$SC" check "$RUN" --files "$TMP/files.json" --coverage "$TMP/coverage.json" --plan "$TMP/record.txt" \
    --addresses "$TMP/addr" --base-gates "$TMP/base-gates.txt" --head "$HEAD" --base "$BASE" \
    --changed-files "$(jq length "$TMP/files.json")" --mode "${4:-runner}" > "$TMP/out.json"
}
t_runner_covered() {
  fresh; reset_knobs; plain_change; run_runner "$ROLE" || return 1
  [ "$(why examples/r1)" = covered ] && grep -qx "skip-gates 1 $BASE runner" "$TMP/base-gates.txt" \
    && grep -qx 'hit Xrole examples/r1/main.tf' "$TMP/base-gates.txt" \
    && jq -e '.covered == [{dir: "examples/r1", gate: "role", path: "examples/r1/main.tf",
      witnesses: [{attribute: "security_groups", example: "examples/e1", address: "module.lb.aws_lb.this"}]}]' "$TMP/out.json" > /dev/null
}
for sh in bash zsh; do
  SH=$sh
  t_runner_covered; check "$sh: runner mode, an exception for a role in another account with a witness: covered" $?
done
SH=bash
t_runner_laptop_rec() { fresh; reset_knobs; plain_change; run_runner "$ROLE" && records && recheck --mode runner && [ "$(why examples/r1)" = plan-record-unusable ]; }
t_runner_laptop_rec; check "runner mode: a laptop record covers no exception" $?
t_runner_class() { fresh; reset_knobs; plain_change; run_runner "plan gate G3" "$ROLE" && [ "$(why examples/r1)" = plan-record-unusable ]; }
t_runner_class; check "runner mode: a plan line of another class: plan-record-unusable" $?
t_runner_gate() { fresh; reset_knobs; plain_change; run_runner "plan gate G3" && [ "$(why examples/r1)" = wrong-gate-class ]; }
t_runner_gate; check "runner mode: a gate skip is never covered in runner mode" $?
t_runner_base_mode() { fresh; reset_knobs; plain_change; run_runner "$ROLE" "$ROLE" laptop && [ "$(why examples/r1)" = base-record-missing ]; }
t_runner_base_mode; check "runner mode: a base record of laptop mode: base-record-missing" $?
t_runner_check_mode() { fresh; reset_knobs; plain_change; run_runner "$ROLE" "$ROLE" runner laptop && [ "$(why examples/r1)" = wrong-gate-class ]; }
t_runner_check_mode; check "runner mode: an exception checked in laptop mode: wrong-gate-class" $?
t_runner_kind() { fresh; reset_knobs; plain_change; run_runner 'exception: needs a Docker daemon' && [ "$(why examples/r1)" = hit-set-differs ]; }
t_runner_kind; check "runner mode: an exception of another kind than its hits: hit-set-differs" $?
t_runner_base_hit() { fresh; reset_knobs; plain_change; BGEDIT='s/hit Xrole examples\/r1\/main\.tf\n//'; run_runner "$ROLE" && [ "$(why examples/r1)" = hit-set-differs ]; }
t_runner_base_hit; check "runner mode: an exception hit missing at the base: hit-set-differs" $?
t_runner_dir() { fresh; reset_knobs; plain_change; printf '# Note\n' >> "$C/examples/r1/README.md"; run_runner "$ROLE" && [ "$(why examples/r1)" = dir-changed ]; }
t_runner_dir; check "runner mode: a change under the excepted example: dir-changed" $?
t_runner_witness() { fresh; reset_knobs; ed modules/sub/main.tf 's/port     = var\.port/port     = var.listener_port/'; run_runner "$ROLE" && [ "$(why examples/r1)" = no-witness ]; }
t_runner_witness; check "runner mode: no planned example witnesses the change: no-witness" $?
t_runner_bad_mode() { "$SH" "$SC" check "$RUN" --mode cloud > /dev/null 2>&1; [ $? = 2 ]; }
t_runner_bad_mode; check "runner mode: a mode outside laptop and runner is a usage error" $?
mutate "runner gates read in laptop mode" 's/gates "\$f" "\$MODE" clone/gates "\$f" laptop clone/' t_runner_covered
mutate "the runner header not checked" 's/gate_record_h\("skip-gates 1 " \+ \$sha \+ " runner"\)/gate_record_h("skip-gates 1 " + $sha)/' t_runner_base_mode
mutate "the exception kind not checked" 's/ or any\(\$xh\[\]; startswith\("hit X" \+ \$k \+ " "\) \| not\)//' t_runner_kind
mutate "the runner plan line not checked" 's/ or \$blk\.plan != \$rs\[0\]//' t_runner_class
t_runner_gate_hit() { # a gate hit beside the exception at head and base: the record's class is forged
  fresh; reset_knobs; plain_change; RX=examples/r2; run_runner "$ROLE"; local s=$?; RX=examples/r1
  [ "$s" = 0 ] && [ "$(why examples/r2)" = wrong-gate-class ]
}
t_runner_gate_hit; check "runner mode: a gate hit beside the exception: wrong-gate-class" $?
mutate "a head gate hit beside an exception ignored" 's/         elif any\(\$h\.lines\[\]; startswith\("hit G"\)\) then "wrong-gate-class"\n//' t_runner_gate_hit

# --- An added policy statement (skip-coverage.md, An added policy statement): modules/pol holds a
# policy document that one managed resource uses, called by six planned examples, by examples/p1
# with a G3 hit, by examples/p2 with a G3 hit through modules/mid, and by examples/v2, which the
# review role is denied a data source read in. A base commit of its own holds them.
fresh
mkdir -p "$C/modules/pol" "$C/modules/mid" "$C/examples/p1" "$C/examples/p2" "$C/examples/v2"
cat > "$C/modules/pol/main.tf" <<'EOF'
variable "existing" {
  type    = bool
  default = false
}

variable "attach" {
  type    = bool
  default = true
}

locals {
  arn = aws_cloudwatch_log_group.this.arn
}

resource "aws_cloudwatch_log_group" "this" {
  name = "x"
}

data "aws_iam_policy_document" "logs" {
  count = 1

  statement {
    actions   = ["logs:PutLogEvents"]
    resources = [local.arn]
  }
}

resource "aws_iam_role_policy" "logs" {
  role   = "r"
  policy = data.aws_iam_policy_document.logs[0].json
}

resource "aws_lambda_function" "this" {
  function_name = "x"

  depends_on = [
    # The role needs its policies first
    aws_iam_role_policy.logs,
  ]
}
EOF
printf 'module "pol" {\n  source = "../pol"\n}\n' > "$C/modules/mid/main.tf"
for e in e1 e2 e3 e4 e5 e6 v2; do printf 'module "pol" {\n  source = "../../modules/pol"\n}\n' >> "$C/examples/$e/main.tf"; done
printf 'module "pol" {\n  source = "../../modules/pol"\n}\n\ndata "aws_ssm_parameter" "p" {\n  name = "x"\n}\n' > "$C/examples/p1/main.tf"
printf 'module "mid" {\n  source = "../../modules/mid"\n}\n\ndata "aws_ssm_parameter" "p" {\n  name = "x"\n}\n' > "$C/examples/p2/main.tf"
rm -f "$C/examples/h8/extra.tf.json" "$C/examples/h7/main.tf" "$C/odd.tf" # each makes its directory undecidable
G add -A; G commit -qm statement
SBASE0="$(G rev-parse HEAD)"
P_ADDR=module.pol.data.aws_iam_policy_document.logs
P_BLOCK='
  dynamic "statement" {
    for_each = !var.existing && var.attach ? [1] : []

    content {
      effect    = "Allow"
      actions   = ["logs:CreateLogGroup"]
      resources = [trimsuffix(local.arn, ":*")]
    }
  }
'
add_block() { # the text of the added block, after the first statement of the document
  B="$1" perl -0pi -e 's/(    resources = \[local\.arn\]\n  \}\n)/$1$ENV{B}/' "$C/modules/pol/main.tf"
}
p_case() { # commands under the clone for the base, commands for the head, the block, examples: p1, p2 and v2
  reset_knobs; BASE="$SBASE0"; fresh
  if [ -n "$1" ]; then (cd "$C" && eval "$1"); G add -A; G commit -qm sbase; BASE="$(G rev-parse HEAD)"; fi
  G -C "$RUN/base" checkout -q -f --detach "$BASE"
  add_block "$3"; (cd "$C" && eval "${2:-:}"); commit; filesjson
  rm -rf "$TMP/addr"; mkdir -p "$TMP/addr"
  { echo "plan pass mode: laptop"; i=0
    for e in examples/e1 examples/e2 examples/p1 examples/p2 examples/v2; do
      i=$((i + 1)); echo "example: $e"
      case "$e" in
        examples/p*) echo "gate-hit G3 $e/main.tf:5"; echo "plan: plan gate G3 $e/main.tf:5 (1 hits)" ;;
        examples/v2) echo "plan: environment (access-denied)"; printf '%s\n' "$VDEF" ;;
        *) echo "plan: planned | Plan: 3 to add, 0 to change, 0 to destroy."
           jq -n --arg h "$HEAD" --arg e "$e" --arg a "$P_ADDR" '{addresses: [$a], attributes: {($a): ["id", "json", "statement"]},
             module_calls: {pol: "../../modules/pol"}, sensitive: {($a): []}, head_sha: $h, example: $e} | '"${P_JQ:-.}" > "$TMP/addr/addresses-$i.json" ;;
      esac
    done; echo "plan summary: 5 examples, 2 planned, 0 exceptions, 3 other"; } > "$TMP/record.txt"
  jq -n '{schema_version: 1, class: "partial", inert: false, unplanned: [{dir: "examples/p1", reason: "plan gate G3"},
    {dir: "examples/p2", reason: "plan gate G3"}, {dir: "examples/v2", reason: "environment (access-denied)"}]}' > "$TMP/coverage.json"
  "$SH" "$SC" gates "$RUN" --tree "$RUN/base" --base "$BASE" --coverage "$TMP/coverage.json" --out "$TMP/base-gates.txt"
  recheck
}
p_why() { [ "$(why examples/p1) $(why examples/p2) $(why examples/v2)" = "$1" ]; }
p_all() { p_why "$1 $1 $1"; }
p_no() { p_case "${1:-}" "${2:-}" "${3:-$P_BLOCK}" && p_all change-not-allowed; } # refused as a whole
t_p() { p_case "" "" "$P_BLOCK" && p_all covered && jq -e --arg a "$P_ADDR" 'all(.covered[];
  .witnesses == [{attribute: "statement", example: "examples/e1", address: $a}]) and .covered[2].gate == "design"' "$TMP/out.json" > /dev/null; }
for sh in bash zsh; do
  SH=$sh
  t_p; check "$sh: an added policy statement, planned elsewhere, every example at the same defaults: covered" $?
done
SH=bash
SETS='printf "module \"q\" {\n  source   = \"../../modules/pol\"\n  existing = true\n}\n" >>'
t_p_set() { p_case "$SETS examples/p1/main.tf; $SETS examples/v2/main.tf" "" "$P_BLOCK" && p_why "input-set covered input-set"; }
t_p_set; check "added statement: a skipped example that sets an input the statement reads: input-set" $?
t_p_setmid() { p_case "perl -pi -e 's/(  source = \"..\/pol\"\n)/\$1  attach = false\n/' modules/mid/main.tf" "" "$P_BLOCK" && p_why "covered input-set covered"; }
t_p_setmid; check "added statement: a module between the skipped example and the statement sets the input: input-set" $?
t_p_wit() { p_case "$SETS examples/e1/main.tf" "" "$P_BLOCK" && p_all covered && [ "$(q 'all(.covered[]; .witnesses[0].example == "examples/e2")')" = 0 ]; }
t_p_wit; check "added statement: a planned example that sets the input is no witness, the next one is" $?
t_p_nowit() { p_case "$SETS examples/e1/main.tf; $SETS examples/e2/main.tf" "" "$P_BLOCK" && p_all no-witness; }
t_p_nowit; check "added statement: every planned example sets the input: no-witness" $?
t_p_noattr() { P_JQ='.attributes[] = ["id", "json"]'; p_case "" "" "$P_BLOCK" && p_all no-witness; local s=$?; P_JQ=; return $s; }
t_p_noattr; check "added statement: a plan that names no statement: no-witness" $?
t_p_dir() { p_case "" 'printf "# Note\n" > examples/p1/README.md; git add -A; true' "$P_BLOCK" && p_all change-not-allowed; }
t_p_dir; check "added statement: a file added under a skipped example: change-not-allowed" $?

# The nearest shapes that stay refused: the block's text, then the readers of the document
TAILB='printf "%s\n" "$X" >> modules/pol/main.tf'
while IFS='|' read -r name from to; do
  [ -n "$name" ] || continue
  p_no "" "" "${P_BLOCK/"$from"/$to}"; check "added statement refused: $name" $?
done <<'EOF'
a local in the condition|var.attach|local.attach
no condition|!var.existing && var.attach ? [1] : []|var.statements
two instances|[1] : []|[1, 2] : []
an else branch that is not empty|[1] : []|[1] : [2]
another block type|dynamic "statement"|dynamic "timeouts"
another function|trimsuffix(local.arn, ":*")|jsondecode(local.arn)
a file read|trimsuffix(local.arn, ":*")|file("x.json")
an index|trimsuffix(local.arn, ":*")|local.arns[0]
a string with an interpolation|"logs:CreateLogGroup"|"logs:${var.action}"
another argument|effect    = "Allow"|sid       = "Allow"
no resources|resources = [|actions   = [
EOF
t_p_static() { p_no "" "" '
  statement {
    actions   = ["logs:CreateLogGroup"]
    resources = ["*"]
  }
'; }
t_p_static; check "added statement refused: a static statement" $?
t_p_more() { p_no "" "perl -pi -e 's/logs:PutLogEvents/logs:*/' modules/pol/main.tf"; }
t_p_more; check "added statement refused: another line of the document changed beside it" $?
t_p_other() { p_no "" "perl -pi -e 's/function_name = \"x\"/function_name = \"y\"/' modules/pol/main.tf"; }
t_p_other; check "added statement refused: another block of the file changed beside it" $?
reader() { X="$1" p_no "$TAILB"; } # configuration the module already has at the base
t_p_data() { reader 'data "aws_s3_bucket" "b" {
  bucket = data.aws_iam_policy_document.logs[0].json
}'; }
t_p_data; check "added statement refused: a data source reads the document" $?
t_p_dpolicy() { reader 'data "aws_iam_x" "b" {
  policy = data.aws_iam_policy_document.logs[0].json
}'; }
t_p_dpolicy; check "added statement refused: a policy argument of a data source reads the document" $?
t_p_count() { reader 'resource "aws_sns_topic" "t" {
  count = length(data.aws_iam_policy_document.logs[0].statement)
}'; }
t_p_count; check "added statement refused: a count reads the document" $?
t_p_out() { reader 'output "policy" {
  value = data.aws_iam_policy_document.logs[0].json
}'; }
t_p_out; check "added statement refused: an output reads the document" $?
t_p_pre() { reader 'resource "aws_sns_topic" "t" {
  lifecycle {
    precondition {
      condition     = length(data.aws_iam_policy_document.logs[0].statement) < 2
      error_message = "x"
    }
  }
}'; }
t_p_pre; check "added statement refused: a precondition, which the engine's use list leaves out, reads the document" $?
t_p_self() { p_no "perl -0pi -e 's/(policy_document\" \"logs\" \\{\n  count = 1\n)/\$1\n  lifecycle {\n    postcondition {\n      condition     = length(self.statement) < 2\n      error_message = \"x\"\n    }\n  }\n/' modules/pol/main.tf"; }
t_p_self; check "added statement refused: a postcondition of the document reads itself" $?
t_p_chain() { reader 'data "aws_s3_bucket" "b" {
  bucket = aws_iam_role_policy.logs.policy
}'; }
t_p_chain; check "added statement refused: a data source reads the resource the document feeds" $?
t_p_tail() { reader 'locals {
  x = [ # depends_on = [
    aws_iam_role_policy.logs,
  ]
}'; }
t_p_tail; check "added statement refused: a comment that names depends_on hides no read" $?
t_p_json() { p_no 'printf "{}\n" > examples/e3/extra.tf.json'; }
t_p_json; check "added statement refused: a configuration file the engine does not read anywhere in the tree" $?
t_p_engine() { # an engine without the command
  local keep="$PATH" s; PATH="$TMP/bin-tamper:$PATH"; export STUB_VJQ='.features -= ["cmd:iam-policy-docs"]'
  p_no; s=$?; unset STUB_VJQ; PATH="$keep"; return $s
}
t_p_engine; check "added statement refused: an engine that does not list cmd:iam-policy-docs" $?

mutate "an input the skipped example sets ignored" 's/def input_set\(\$cls; \$d\): [^\n]*/def input_set(\$cls; \$d): false;/' t_p_set
mutate "the inputs a module in between sets ignored" 's/\[ "\$z" = "\$2" \] \|\| if names_input/false && if names_input/' t_p_setmid
mutate "a witness that sets the input taken" 's/   \| select\(\(\$c\.named \/\/ \[\]\) \| index\(\$b\.dir\) \| not\)\n//' t_p_wit
t_p_index() { p_no "" "" "${P_BLOCK/'trimsuffix(local.arn, ":*")'/'jsondecode(local.arn)'}"; }
mutate "any function taken in the added block" 's/\|trimsuffix\\\(\$ref, \$str\\\)/|[a-z]+\\(\$ref(?:, \$str)?\\)/' t_p_index
t_p_local() { p_no "" "" "${P_BLOCK/var.attach/local.attach}"; }
mutate "a local taken in the condition" 's/my \$cond = [^\n]*/my \$cond = qr{!?(?:var|local)\\.\$id(?: && !?(?:var|local)\\.\$id)*};/' t_p_local
mutate "removed lines beside the block ignored" 's/  else \{ exit 1 \}\n/  else { \$in = 0 }\n/; s/exit 1 unless \$runs == 1;//; s/\$in = 1; \$add/\$in = 1; next if \/PutLog|logs:\\*\/; \$add/' t_p_more
mutate "a use that is no managed resource taken" 's/test\("\^aws_\[a-z0-9_\]\+/test("^(data\\\\.)?aws_[a-z0-9_]+/' t_p_dpolicy
mutate "the mentions of the document not counted" 's/    exit 1 unless \/\^\\s\*policy[^\n]*\n/    next unless \/^\\s*policy\\s*=\/;\n/' t_p_pre
mutate "a self reference ignored" 's/  exit 1 if \$t =~ \/\\bself\\\.\/;\n//' t_p_self
mutate "a read of the fed resource ignored" 's/    for my \$u \(\@uses\) [^\n]*\n//' t_p_chain
mutate "a tree with an unread file taken" 's/ \| select\(all\(\.directories\[\]; \.undecidable == null\)\)//' t_p_json
mutate "the policy document feature not checked" 's/ && facts_has cmd:iam-policy-docs//' t_p_engine

echo
if [ "$fails" -eq 0 ]; then echo "skip coverage: all checks hold"; else echo "skip coverage: $fails failed"; exit 1; fi
