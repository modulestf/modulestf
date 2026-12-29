#!/usr/bin/env bash
# shellcheck disable=SC2016 # the jq programs below are single-quoted on purpose
# The covered skip of terraform-module-pr-review: which examples skipped by a plan gate, kept
# by a recorded exception, or denied a data source read under the review role or refused a host
# by the runner's plan proxy by design (a design skip) are covered by the plan of other examples,
# as one file. Rules and reasons: skip-coverage.md.
# Runs the same under bash and zsh. Invoke it by an absolute path in the skill as installed,
# never from the head or the workspace:
#
#   <bash|zsh> /abs/path/skip-coverage.sh gates <run-dir> --tree <dir> --base <sha> \
#       --coverage <coverage.json> --out <file> [--mode laptop|runner]
#       The base gate record: for every unplanned example directory in <coverage.json>, the
#       clone scope plan-pass.sh gives in <dir>, a worktree at <sha>, and the per-file gates
#       plan-pass.sh runs over it. Writes <file> complete or not at all. Exit 3 when the
#       clone does not hold <sha>: the caller fetches the merge base first.
#   <bash|zsh> /abs/path/skip-coverage.sh check <run-dir> --files <files.json> \
#       --coverage <coverage.json> --plan <record> --head <sha> --base <sha|unresolved> \
#       --changed-files <n> [--addresses <dir>] [--base-gates <file>] [--prefix <module-root>]
#       [--mode laptop|runner]
#       Prints one JSON object: the covered and the uncovered unplanned directories
#       (skip-coverage.md, Output). Never runs terraform and never reads the network.
#   --mode runner covers the recorded exceptions of a runner-mode pass instead of the laptop gate
#   skips (skip-coverage.md, Recorded exceptions); laptop is the default. Both modes decide the
#   design skips (skip-coverage.md, Design skips).
#
# <run-dir> is the absolute run directory Workspace printed, "<root>/pr-review.XXXXXX", holding
# the clone at head at <run-dir>/clone. Exit 2 is a usage error or a refused input.

CMD=${1:-}
RUN=${2:-}
die() { echo "skip-coverage.sh: $1" >&2; exit 2; }
case "$CMD" in gates|check) ;; *) die "usage: skip-coverage.sh gates|check <run-dir> ..." ;; esac
ROOT="${RUN%/*}"
case "$ROOT" in /?*) ;; *) die "the run directory must be absolute" ;; esac
case "$RUN" in "$ROOT"/pr-review.??????) ;; *) die "not a run directory: $RUN" ;; esac
[ -d "$RUN/clone" ] || die "no clone in $RUN"
shift 2
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)"
# shellcheck source=facts-resolve.sh
. "$HERE/facts-resolve.sh" || die "facts-resolve.sh cannot be read"
PP="$HERE/plan-pass.sh"
[ -f "$PP" ] || die "no plan-pass.sh beside this script"

FILES=; COV=; PLANREC=; ADDRS=; BGATES=; HEADSHA=; BASESHA=; PREFIX=; TREE=; OUT=; NCHANGED=; MODE=laptop
while [ $# -gt 0 ]; do
  case "$1" in
    --files) FILES=${2:-} ;;
    --changed-files) NCHANGED=${2:-} ;;
    --coverage) COV=${2:-} ;;
    --plan) PLANREC=${2:-} ;;
    --addresses) ADDRS=${2:-} ;;
    --base-gates) BGATES=${2:-} ;;
    --head) HEADSHA=${2:-} ;;
    --base) BASESHA=${2:-} ;;
    --prefix) PREFIX=${2:-} ;;
    --tree) TREE=${2:-} ;;
    --out) OUT=${2:-} ;;
    --mode) MODE=${2:-} ;;
    *) die "unknown argument: $1" ;;
  esac
  [ $# -ge 2 ] || die "$1 needs a value"
  shift 2
done

case "$MODE" in laptop|runner) ;; *) die "--mode must be laptop or runner" ;; esac

sha_ok() { # a full lowercase commit SHA, one line, nothing else
  [ "${#1}" -eq 40 ] || return 1
  case "$1" in *[!0-9a-f]*) return 1 ;; esac
  return 0
}
regular() { # name, path: a regular file, not a link, at most 5 MiB
  [ -f "$2" ] && [ ! -L "$2" ] && [ "$(wc -c < "$2")" -le 5242880 ] || die "$1 must name a regular file of at most 5 MiB"
}

W="$(mktemp -d "${TMPDIR:-/tmp}/pr-review.XXXXXX")" || die "no temporary directory"
trap 'rm -rf -- "$W"' EXIT
trap 'rm -rf -- "$W"; exit 130' INT TERM

# The engine runs from the temporary directory, so a relative --files is made absolute first
case "$FILES" in ''|/*) ;; *) FILES="$PWD/$FILES" ;; esac
regular --coverage "$COV"
# The unplanned example directories, once each, in order: data only
jq -r 'if type == "object" and (.unplanned | type == "array") then
         [.unplanned[] | .dir | select(type == "string" and test("^[A-Za-z0-9._/-]{1,300}$"))] | unique[]
       else error("not a coverage object") end' "$COV" > "$W/dirs.txt" 2> /dev/null \
  || die "--coverage is not a plan coverage object"

# The gate record of one tree: per directory its clone scope and the per-file gate hits, both
# from plan-pass.sh, the same two functions the plan pass ran, paths relative to the tree and
# hits without their line, which a change elsewhere in a shared file moves. plan-pass.sh is
# pointed at the tree through a run directory of its own whose clone is a link to the tree.
# In runner mode the gates are the runner's, and its exception hits, Xrole and Xdocker, are kept
# beside the gate hits; the header names the mode, so a record of one mode never stands for the other.
record_gates() { # tree, sha: the record on standard output; non-zero when a step failed
  f="$(mktemp -d "$W/pr-review.XXXXXX")" || return 1
  ln -s "$1" "$f/clone" || return 1
  t="$(cd "$1" && pwd -P)" || return 1
  if [ "$MODE" = runner ]; then echo "skip-gates 1 $2 runner"; else echo "skip-gates 1 $2"; fi
  while IFS= read -r d; do
    echo "dir $d"
    if [ -d "$t/$d" ]; then
      r="$(cd "$t/$d" && pwd -P)" || return 1
      case "$r" in "$t") echo "real ." ;; "$t"/*) echo "real ${r#"$t"/}" ;; *) echo "real $r" ;; esac
      s="$(bash "$PP" scope "$f" "$t/$d")" || return 1
      printf '%s\n' "$s" | awk -v r="$t/" 'NF { if (index($0, r) == 1) print "file " substr($0, length(r) + 1); else print "file " $0 }'
      printf '%s\n' "$s" | bash "$PP" gates "$f" "$MODE" clone "$t/$d" | awk -v r="$t/" -v m="$MODE" '
        $1 ~ /^G[0-3]$/ || (m == "runner" && $1 ~ /^X(role|docker)$/) {
          g = $1; p = substr($0, length(g) + 2); sub(/:[^:]*$/, "", p); if (index(p, r) == 1) p = substr(p, length(r) + 1)
          print "hit " g " " p }' | sort
    else
      echo "file MISSING"
    fi
    echo "done $d"
  done < "$W/dirs.txt"
  echo end
}

if [ "$CMD" = gates ]; then
  sha_ok "$BASESHA" || die "--base must be a full commit SHA"
  case "$TREE" in /?*) ;; *) die "--tree must be an absolute path" ;; esac
  [ -d "$TREE" ] || die "--tree must name a directory"
  case "$OUT" in /?*) ;; *) die "--out must be an absolute path" ;; esac
  [ -d "${OUT%/*}/" ] || die "the directory of --out must exist"
  # The merge base must be in the clone: a worktree cannot be added for a commit never fetched
  git -C "$RUN/clone" cat-file -e "$BASESHA^{commit}" 2> /dev/null \
    || { echo "skip-coverage.sh: the base commit is not in the clone; fetch it first" >&2; exit 3; }
  [ "$(git -C "$TREE" rev-parse --verify 'HEAD^{commit}' 2> /dev/null)" = "$BASESHA" ] || die "--tree is not at --base"
  record_gates "$TREE" "$BASESHA" > "$OUT.tmp" || { rm -f -- "$OUT.tmp"; die "the gates did not run"; }
  mv -- "$OUT.tmp" "$OUT" || die "cannot write $OUT"
  exit 0
fi

# --- check
sha_ok "$HEADSHA" || die "--head must be a full commit SHA"
[ "$BASESHA" = unresolved ] || sha_ok "$BASESHA" || die "--base must be a full commit SHA or unresolved"
regular --files "$FILES"
regular --plan "$PLANREC"
printf '%s\n' "$NCHANGED" | grep -Eqx '[0-9]{1,6}' || die "--changed-files must be the pull request's changed file count"
PREFIX="${PREFIX%/}"
case "$PREFIX" in /*|*..*|.) die "--prefix must be repository-relative" ;; esac
[ -n "$PREFIX" ] && PREFIX="$PREFIX/"
jq -e 'type == "array" and all(.[]; type == "object" and (.filename | type == "string") and (.status | type == "string")
  and ([.filename, .previous_filename // ""][] | test("[\\x00-\\x1f\\x7f]") | not))' "$FILES" > /dev/null 2>&1 \
  || die "--files is not a JSON array of file objects"

CLONE="$(cd "$RUN/clone" && pwd -P)"
# A merge base the clone does not hold cannot be resolved here: --base unresolved, in effect
[ "$BASESHA" = unresolved ] || git -C "$CLONE" cat-file -e "$BASESHA^{commit}" 2> /dev/null || BASESHA=unresolved
HEADOK=false
[ "$(git -C "$CLONE" rev-parse --verify 'HEAD^{commit}' 2> /dev/null)" = "$HEADSHA" ] && HEADOK=true

# The facts engine's changes report (skip-coverage.md, The facts engine). mtf-facts is found by
# facts-resolve.sh: from /, canonical, outside the run directory and the clone, its version
# report read once under its limits. The engine runs only when that report lists the feature
# cmd:changes and changes report version 1, under a deadline of SKIP_COVERAGE_FACTS_TIMEOUT
# seconds and an output cap, and its whole report must have the shape below before any of it
# is read: one document, every file path and data source directory once. It rebuilds the base from --files and reads both sides with the HCL parser. A
# missing, old, failing, late, oversized or malformed engine leaves the report null: no .tf file
# is then allowed and no directory declares a data source type.
FACTS_TIMEOUT=${SKIP_COVERAGE_FACTS_TIMEOUT:-120}
case "$FACTS_TIMEOUT" in ''|*[!0-9]*|0*) die "SKIP_COVERAGE_FACTS_TIMEOUT must be a whole number of seconds, 1 or more" ;; esac
FACTS_CAP=16777216
# shellcheck disable=SC2016 # a jq program
CHANGES_SHAPE_JQ='length == 1 and (.[0] | type == "object" and .schema_version == 1
  and (.files | type == "array" and (map(.path) | unique | length) == length and all(.[]; type == "object" and (.path | type == "string") and (.status | type == "string")
    and (.parsed | type == "boolean") and (.outside | type == "boolean")
    and (.blocks | type == "array" and all(.[]; type == "object" and (.address | type == "string" and test("^[!-~]{1,300}\\z"))
      and (.kind | type == "string") and (.status | type == "string") and (.structural | type == "boolean")
      and (.attributes | type == "array" and all(.[]; type == "object"
        and (.name | type == "string" and test("^[A-Za-z0-9_-]{1,255}\\z"))
        and (.read == "read" or .read == "unread" or .read == "unknown")
        and (.plain | type == "object" and (.head | type == "boolean") and (.base | type == "boolean"))))))))
  and (.data_sources | type == "array" and (map(.dir) | unique | length) == length and all(.[]; type == "object" and (.dir | type == "string") and (.complete | type == "boolean")
    and (.types | type == "array" and all(.[]; type == "string")))))'
facts_resolve "$RUN" "$CLONE"
FACTS=$FACTS_BIN
echo null > "$W/changes.json"
: > "$W/refs.txt"
# The changed attributes some expression of the module reads (skip-coverage.md, Design skips):
# each "<address> <attribute>" pair the report does not give as unread. A report whose pairs
# cannot be listed is no report.
if [ "$FACTS_STATE" = ok ] && facts_has cmd:changes \
  && printf '%s\n' "$FACTS_REPORT" | jq -e '.reports | type == "object" and .changes == 1' > /dev/null 2>&1 \
  && (cd "$W" && facts_run "$FACTS_TIMEOUT" "$FACTS_CAP" "$FACTS" changes "$CLONE" --diff "$FILES" --json --timeout "${FACTS_TIMEOUT}s") > "$W/changes.out" \
  && jq -e -s "$CHANGES_SHAPE_JQ" "$W/changes.out" > /dev/null 2>&1 \
  && jq -r '.files[]?.blocks[]? | .address as $a | .attributes[] | select(.read != "unread") | "\($a) \(.name)"' \
       "$W/changes.out" > "$W/refs.tmp" \
  && LC_ALL=C sort -u "$W/refs.tmp" > "$W/refs.new"; then
  mv -- "$W/changes.out" "$W/changes.json"
  mv -- "$W/refs.new" "$W/refs.txt"
fi

# The witness records: addresses-<n>.json from --addresses, data only, as the plan coverage reads them
: > "$W/addr.jsonl"
if [ -n "$ADDRS" ] && [ -d "$ADDRS" ] && [ ! -L "$ADDRS" ]; then
  for af in "$ADDRS"/addresses-*.json; do
    an="${af##*/addresses-}"; an="${an%.json}"
    printf '%s\n' "$an" | grep -Eqx '[1-9][0-9]{0,5}' || continue
    [ -f "$af" ] && [ ! -L "$af" ] && [ "$(wc -c < "$af")" -le 1048576 ] || continue
    jq -c --arg n "$an" '{($n): .}' "$af" >> "$W/addr.jsonl" 2> /dev/null || true
  done
fi

# One statement added to a policy document (skip-coverage.md, An added policy statement). The perl
# program reads the patch of the file and the module's own .tf files; it prints each variable the
# added block reads, and exits 1 for a patch outside the closed form or a read of the document, or
# of a resource it feeds, that is not one of the counted policy arguments.
# shellcheck disable=SC2016 # a perl program
STATEMENT_PL='
use strict; use warnings;
my ($patch, $doc, $n, $uses, @files) = @ARGV;
sub slurp { open my $f, "<", $_[0] or exit 1; local $/; my $t = <$f>; defined $t ? $t : "" }
my @l = split /\n/, slurp($patch);
exit 1 unless @l && shift(@l) =~ /^@@ /;
my ($add, $runs, $in) = ("", 0, 0);
for (@l) {
  if (s/^\+//) { $runs++ unless $in; $in = 1; $add .= "$_\n" }
  elsif (/^ / || $_ eq "") { $in = 0 }
  else { exit 1 }
}
exit 1 unless $runs == 1;
my $id = qr/[A-Za-z_][A-Za-z0-9_-]*/;
my $str = qr/"[^"\\\$%\n]*"/;
my $ref = qr/(?:local|var)\.$id/;
my $val = qr/(?:$str|$ref|trimsuffix\($ref, $str\))/;
my $list = qr/\[$val(?:, $val)*\]/;
my $cond = qr/!?var\.$id(?: && !?var\.$id)*/;
my $attr = qr/[ ]*(?:effect +=[ ]"(?:Allow|Deny)"|actions +=[ ]$list|resources +=[ ]$list)\n/;
exit 1 unless $add =~ /\A\n?[ ]*dynamic[ ]"statement"[ ]\{\n[ ]*for_each[ ]=[ ]$cond[ ]\?[ ]\[1\][ ]:[ ]\[\]\n\n?[ ]*content[ ]\{\n$attr{2,3}[ ]*\}\n[ ]*\}\n\n?\z/;
my %seen; $seen{$_}++ for $add =~ /^[ ]*(effect|actions|resources) /mg;
exit 1 if !$seen{actions} || !$seen{resources} || grep { $_ > 1 } values %seen;
my @uses = split / /, $uses;
my $item = qr/(?:data\.|module\.)?$id(?:\.$id)?(?:\[0\])?/;
my $got = 0;
for my $f (@files) {
  my $t = slurp($f);
  exit 1 if $t =~ /\bself\./;
  # a depends_on list of plain addresses reads no value
  $t =~ s/^[ \t]*depends_on[ \t]*=[ \t]*\[(?:\s|,|$item(?=[\s,\]])|#(?:(?!\*\/)[^\n])*\n)*\]//mg;
  for (split /\n/, $t) {
    for my $u (@uses) { exit 1 if /(?<![A-Za-z0-9_-])\Q$u\E(?![A-Za-z0-9_-])/ }
    next unless /(?<![A-Za-z0-9_-])\Q$doc\E(?![A-Za-z0-9_-])/;
    exit 1 unless /^\s*policy\s*=\s*\Q$doc\E(?:\[0\])?\.json\s*$/;
    $got++;
  }
}
exit 1 unless $got == $n;
my %v; $v{$_} = 1 for $add =~ /(?<![A-Za-z0-9_.-])var\.($id)/g;
print "$_\n" for sort keys %v;
'
DOCS_SHAPE_JQ='length == 1 and (.[0] | type == "object" and .schema_version == 1 and (.head | type == "object"
  and (.directories | type == "array" and length > 0 and all(.[]; type == "object" and has("undecidable")))
  and (.documents | type == "array" and all(.[]; type == "object" and has("uses_undecidable") and (.uses | type == "array" or . == null)))))'
# The policy documents and the blocks that use each, from the same engine under the same limits;
# null without the command, and read only for a change that may be an added statement.
echo null > "$W/docs.json"
if [ "$FACTS_STATE" = ok ] && facts_has cmd:iam-policy-docs \
  && jq -e 'any(.files[]?.blocks[]?; .structural == true and (.address | startswith("data.aws_iam_policy_document.")))' "$W/changes.json" > /dev/null 2>&1 \
  && printf '%s\n' "$FACTS_REPORT" | jq -e '.reports["iam-policy-docs"] == 1' > /dev/null 2>&1 \
  && (cd "$W" && facts_run "$FACTS_TIMEOUT" "$FACTS_CAP" "$FACTS" iam-policy-docs "$CLONE" --timeout "${FACTS_TIMEOUT}s") > "$W/docs.out" \
  && jq -e -s "$DOCS_SHAPE_JQ" "$W/docs.out" > /dev/null 2>&1; then
  mv -- "$W/docs.out" "$W/docs.json"
fi

# The gate record of the head, computed now over the clone
HEADGATES=
if [ "$HEADOK" = true ]; then HEADGATES="$(record_gates "$CLONE" "$HEADSHA")" || HEADGATES=; fi

names_input() { # a file: 0 unless it surely names none of the variables in $W/vars.txt
  grep -qF -f "$W/vars.txt" -- "$1" 2> /dev/null; [ $? != 1 ]
}
# The class line of a file whose one change is an added statement, or nothing. Its attribute
# carries named: the example directories that name a variable the statement reads, in their own
# configuration or, for an example not planned, in any file of its scope outside the module.
statement_class() { # file, directory
  a="$(jq -r --arg f "$1" 'first(.files[]? | select(.path == $f)) // null
    | select(. != null and .status == "modified" and .parsed == true and .outside == false and (.blocks | length) == 1)
    | .blocks[0] | select(.kind == "data" and .status == "edited" and .structural == true and .attributes == [])
    | .address | select(test("^data\\.aws_iam_policy_document\\.[A-Za-z0-9_-]+\\z"))' "$W/changes.json")"
  [ -n "$a" ] || return 0
  # every use the policy argument of a managed resource of the module, in a tree read whole
  u="$(jq -r --arg d "$2" --arg f "$1" --arg a "$a" 'select(. != null) | .head | select(all(.directories[]; .undecidable == null))
    | [.documents[] | select(.dir == $d and .address == $a)] | select(length == 1) | .[0]
    | select((if $d == "." then .file else "\($d)/\(.file)" end) == $f and .uses_undecidable == null and (.uses | length) > 0
        and all(.uses[]; .dir == $d and .argument == "policy" and (.address | type == "string" and test("^aws_[a-z0-9_]+\\.[A-Za-z0-9_-]+\\z"))))
    | [.uses[].address] | select(length == (unique | length)) | join(" ")' "$W/docs.json")"
  [ -n "$u" ] || return 0
  jq -r --arg f "$1" 'first(.[] | select(.filename == $f)) | .patch // ""' "$FILES" > "$W/patch.txt"
  find "$CLONE/$2" -maxdepth 1 -name '*.tf' -exec perl -e "$STATEMENT_PL" "$W/patch.txt" "$a" "$(printf '%s\n' "$u" | wc -w | tr -d ' ')" "$u" {} + > "$W/vars.txt" || return 0
  [ -s "$W/vars.txt" ] || return 0
  : > "$W/named.txt"
  { cat "$W/dirs.txt"; jq -r '.[].example? // empty | select(type == "string" and test("^[A-Za-z0-9._/-]{1,300}$"))' "$W/addr.jsonl"; } | sort -u |
  while IFS= read -r x; do
    find -L "$CLONE/$x" -maxdepth 1 -type f \( -name '*.tf' -o -name '*.tf.json' -o -name '*.tofu' -o -name '*.tofu.json' \) 2> /dev/null |
    while IFS= read -r y; do if names_input "$y"; then printf '%s\n' "$x"; fi; done
  done >> "$W/named.txt"
  printf '%s\n' "$HEADGATES" | awk '/^dir / { d = substr($0, 5) } /^file / { print d "\t" substr($0, 6) }' |
  while IFS="$(printf '\t')" read -r x y; do
    case "$y" in */*) z="${y%/*}" ;; *) z=. ;; esac
    [ "$z" = "$2" ] || if names_input "$CLONE/$y"; then printf '%s\n' "$x"; fi
  done >> "$W/named.txt"
  jq -n -c --arg f "$1" --arg d "$2" --arg a "$a" --rawfile named "$W/named.txt" \
    '{file: $f, dir: $d, ok: true, attrs: [{address: $a, attribute: "statement", named: ($named | split("\n") | map(select(length > 0)) | unique)}]}'
}

# Per changed file one JSON line {file, dir, ok, attrs}: a modified *.md is allowed with no
# attribute; a modified .tf at the module root or under modules/ is allowed when the report gives
# it parsed and modified with no change outside attribute values, and every block it changed is
# an edited resource or data block with two labels, no structural edit and only changed attributes
# that are plain at both sides (skip-coverage.md, The allow-list); the report gives a change of
# count, for_each, provider or depends_on as a structural edit. One structural edit is allowed, a
# statement added to a policy document (statement_class). Anything else is not allowed.
: > "$W/classes.jsonl"
jq -c --arg pre "$PREFIX" '.[] | {f: .filename, s: .status, prev: (.previous_filename // null),
    kind: (if .filename | test("\\.md$") then "md"
           elif (.filename | startswith($pre)) and (.filename[($pre | length):] | test("^([^/]+|modules/.+)\\.tf$"))
             and (.filename[($pre | length):] | test("(^|/)(examples|wrappers)/") | not) then "tf"
           else "other" end)}' "$FILES" > "$W/files.jsonl" || die "--files cannot be read"
while IFS= read -r row; do
  f="$(printf '%s\n' "$row" | jq -r .f)"
  kind="$(printf '%s\n' "$row" | jq -r 'if .s != "modified" or .prev != null then "other" else .kind end')"
  ok=false
  case "$kind" in
    md)
      # A document a .tf file names, by its file name, may be read by Terraform: not allowed
      grep -rqF --include='*.tf' --exclude-dir=.git -- "${f##*/}" "$CLONE" 2> /dev/null; [ $? = 1 ] && ok=true ;;
  esac
  jq -c --arg f "$f" --arg kind "$kind" --argjson mdok "$ok" '
    (if $kind == "tf" then first(.files[]? | select(.path == $f)) // null else null end) as $e
    | (if $kind == "md" then {ok: $mdok, attrs: []}
       elif $e != null and $e.status == "modified" and $e.parsed == true and $e.outside == false and ($e.blocks | length) > 0
         and all($e.blocks[]; .status == "edited" and .structural == false and (.attributes | length) > 0
           and ((.kind == "resource" and (.address | test("^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\z")))
             or (.kind == "data" and (.address | test("^data\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\z"))))
           and all(.attributes[]; .plain.head == true and .plain.base == true))
       then {ok: true, attrs: [$e.blocks[] | .address as $a | .attributes[] | {address: $a, attribute: .name}]}
       else {ok: false, attrs: []} end)
    | {file: $f, dir: ($f | if test("/") then sub("/[^/]*$"; "") else "." end)} + .' "$W/changes.json" > "$W/class.json"
  if [ "$kind" = tf ] && jq -e '.ok | not' "$W/class.json" > /dev/null; then
    statement_class "$f" "$(jq -r .dir "$W/class.json")" > "$W/class2.json"
    [ ! -s "$W/class2.json" ] || mv -- "$W/class2.json" "$W/class.json"
  fi
  cat "$W/class.json" >> "$W/classes.jsonl"
done < "$W/files.jsonl"

# The data source types of each refused-host example directory (skip-coverage.md, Design skips):
# one {dir: [type]} line per directory, the report's types when it read every file there, none
# otherwise; the report lists no directory reached through a link.
: > "$W/types.jsonl"
if [ "$MODE" = runner ]; then
  jq -r '.unplanned[] | select(.reason == "environment (refused-host)") | .dir
    | select(type == "string" and test("^[A-Za-z0-9._/-]{1,300}$") and (split("/") | index("..") == null))' "$COV" | sort -u |
  while IFS= read -r d; do
    jq -c --arg d "$d" '{($d): (first(.data_sources[]? | select(.dir == $d and .complete == true) | .types) // [])}' \
      "$W/changes.json" >> "$W/types.jsonl"
  done
fi

# The base gate record, read from --base-gates
BASEGATES=
if [ -n "$BGATES" ] && [ -f "$BGATES" ] && [ ! -L "$BGATES" ] && [ "$(wc -c < "$BGATES")" -le 5242880 ]; then
  BASEGATES="$(cat "$BGATES")"
fi

jq -n -L "$HERE" --slurpfile cov "$COV" --slurpfile cls "$W/classes.jsonl" --slurpfile a "$W/addr.jsonl" --slurpfile types "$W/types.jsonl" \
  --rawfile rec "$PLANREC" --rawfile refs "$W/refs.txt" --arg hg "$HEADGATES" --arg bg "$BASEGATES" --arg mode "$MODE" \
  --arg head "$HEADSHA" --arg base "$BASESHA" --argjson headok "$HEADOK" --argjson nchanged "$NCHANGED" \
  --slurpfile files "$FILES" '
  include "skip-coverage";
  ($refs | split("\n") | map(select(length > 0))) as $r
  | if $mode == "runner" then skip_coverage_runner($cov[0]; $files[0]; $cls; ($a | add // {}); $rec; $hg; $bg; $head; $base; $headok; $nchanged; $r; ($types | add // {}))
  else skip_coverage($cov[0]; $files[0]; $cls; ($a | add // {}); $rec; $hg; $bg; $head; $base; $headok; $nchanged; $r) end
' || die "cannot evaluate"
exit 0
