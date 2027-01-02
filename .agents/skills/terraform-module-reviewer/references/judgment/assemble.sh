#!/bin/bash
# Assembles prefix.md, the judgment variant's static prefix, from the reviewer's own files:
#   bash assemble.sh > prefix.md
# It reads only files in this skill, writes only to stdout and makes no network call, so the
# same sources give the same bytes. tests/skills-test.sh runs it again and compares the
# result with the committed prefix.md.
#
# Only workflow.md is written for the prefix. Every other part is copied, never retyped.
# Each copy drops its file's front matter and top blockquote, shifts its headings one level
# down and prefixes them with its file's label so no two slugs collide, and rewrites its
# relative links to resolve from this directory. Anchor-only links point back at the source
# file. A heading or line the assembly drops must be there: a source that changed shape
# stops the run instead of leaking through.
set -euo pipefail
export LC_ALL=C

J="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
R="$(dirname "$J")"   # references/
S="$(dirname "$R")"   # the skill root

# copy FILE PREFIX LABEL DROPS: FILE with its links rewritten (PREFIX is the path from this
# directory to FILE's directory), its headings shifted and labelled with LABEL, and each
# entry of DROPS applied. LABEL "-" copies FILE as written. DROPS is a list of "kind:value"
# separated by "|":
#   h:<heading text>  drop the heading and its section, down to the next heading of its level or higher
#   u:<heading text>  drop the heading line only and keep its section, as text of the heading above
#   k:<heading start> keep only the sections whose heading starts so, under a level-2 section
#                     whose Engine line is `candidate`, their level unshifted
#   l:<ERE>           drop every line that matches, outside fenced code; it must match once at least
copy() {
  awk -v src="$1" -v pre="$2" -v label="$3" -v drops="$4" '
    function norm(p,   q) {   # drop each "dir/../" pair
      while (match(p, /(^|\/)[^\/.][^\/]*\/\.\.\//)) {
        q = substr(p, RSTART, RLENGTH)
        p = substr(p, 1, RSTART - 1) (substr(q, 1, 1) == "/" ? "/" : "") substr(p, RSTART + RLENGTH)
      }
      return p
    }
    function relink(s,   o, t, i, j) {   # rewrite every ](target)
      o = ""
      while ((i = index(s, "](")) > 0) {
        j = index(substr(s, i + 2), ")"); if (j == 0) break
        t = substr(s, i + 2, j - 1)
        if (t ~ /^#/) t = self t
        else if (t !~ /^[a-z]+:/) { t = norm(pre t); sub(/^\.\.\/\.\.\/references\//, "../", t) }
        o = o substr(s, 1, i + 1) t ")"; s = substr(s, i + 2 + j)
      }
      return o s
    }
    function out(s) {   # blank runs squeezed to one, none leading or trailing
      if (s == "") { pend = printed; return }
      if (pend) print ""
      pend = 0; printed = 1; print s
    }
    BEGIN {
      n = split(src, a, "/"); self = norm(pre a[n]); shift = 1
      if (label == "-") { label = ""; shift = 0; self = "" }
      k = split(drops, d, "|")
      for (i = 1; i <= k; i++) {
        if (d[i] ~ /^h:/) dh[substr(d[i], 3)] = 0
        else if (d[i] ~ /^u:/) du[substr(d[i], 3)] = 0
        else if (d[i] ~ /^k:/) keep = substr(d[i], 3)
        else if (d[i] ~ /^l:/) dl[substr(d[i], 3)] = 0
      }
    }
    NR == 1 && /^---$/ { front = 1; next }
    front { if (/^---$/) front = 0; next }
    {
      isfence = ($0 ~ /^ ? ? ?(```|~~~)/)
      if (!fence && /^#+ /) {
        lvl = index($0, " ") - 1; text = substr($0, lvl + 2)
        if (keep != "") {
          if (lvl == 2) eng = ""
          if (index(text, keep) == 1 && eng == "candidate") { on = lvl; out(relink($0)); next }
          if (on && lvl <= on) on = 0
          next
        }
        if (skip && lvl <= skip) skip = 0
        if (!skip && (text in dh)) { dh[text]++; skip = lvl }
        if (skip) next
        if (text in du) { du[text]++; next }
        if (label != "" && index(text, label) != 1) text = label ": " text
        out(substr("#######", 1, lvl + shift) " " relink(text)); next
      }
      if (keep != "" && /^Engine: `[a-z]+`$/) eng = substr($0, 10, length($0) - 10)
      if ((keep != "" && !on) || skip) { if (isfence) fence = !fence; next }
      if (isfence) { fence = !fence; out($0); next }
      if (fence) { out($0); next }
      if (!seen && /^>/) next
      if ($0 != "") seen = 1
      for (p in dl) if ($0 ~ p) { dl[p]++; next }
      out(relink($0))
    }
    END {
      for (p in dh) if (!dh[p]) { print "assemble: " src ": no heading " p > "/dev/stderr"; bad = 1 }
      for (p in du) if (!du[p]) { print "assemble: " src ": no heading " p > "/dev/stderr"; bad = 1 }
      for (p in dl) if (!dl[p]) { print "assemble: " src ": no line matches " p > "/dev/stderr"; bad = 1 }
      if (bad) exit 1
    }
  ' "$1"
}

# Each check keeps its Reads, Fails when and Severity text. Its other sections are the
# on-demand reads workflow.md names, and so is Check A's Reverts paragraph with its list;
# Check B's Fails when sits in its Rules section. The
# heading that opens that text is an anchor for the run summaries, so it is unwrapped.
# Check A's Host Vendored Policy Evidence is left out for the size cap, as Check E's Host README
# Evidence is. The pull request review's handover states no Vendored policy line when the host
# selects the judgment variant, so its Confirm when line rejects the claim with no host reference.
# Check E's Host Wrapper Evidence is left out for the size cap; its pointer line, kept, carries
# the rule a judgment run needs: a derived or copied wrapper has no finding.
# Its new-module owner identifier bullet and MEDIUM band are the A new module on-demand read, and
# the name and exact fix lines of the provider_meta rule are read when a versions.tf changes.
# Check B's paragraph on what a page gives is read before judging a block, with Which blocks.
# The conditions of two LOW bands, Check B's conditional rule and Check C's branch value, are
# read before a finding of that rule takes LOW, and so is Check C's flat single block. Check C's
# new blocks beside their siblings is read before judging a block the change adds.
drops_of() {
  case "$1" in
    a-compatibility) echo "u:Reads, Fails When and Severity|h:Suggested Fixes|h:No base|h:Host Vendored Policy Evidence|l:^[*][*]Reverts:[*][*] |l:^1[.] A commit in the change carries git.s own revert line|l:^2[.] .git merge-base --is-ancestor|l:^3[.] .git describe --tags|l:^4[.] Each line the finding would rest on|l:^Condition 3 reads tags|l:^If any of the four cannot be established" ;;
    b-coverage) echo "u:Reads|h:Which blocks|h:Documented omissions|h:Suggested Fixes|l:^In this file the schema is what Rule 2|h:Conflicting pairs and conditional rules|h:Service restrictions" ;;
    c-structure) echo "u:Reads, Fails When and Severity|h:Branch values a provider checks|h:Flat single block|l:^- LOW for a flattened provider block only as|h:New blocks beside their siblings|l:^- A .depends_on. entry a new block omits|l:^- A comment that only restates a restriction|h:Embedded Code|h:Suggested Fixes" ;;
    e-profile) echo "u:Reads, Fails When and Severity|h:Host Wrapper Evidence|h:Suggested Fixes|l:^- In a new-module review, the task shape|l:^  - a .user_agent. entry of a .provider_meta. block in any|l:^  - the .source. of a .module. block inside a fenced code block|l:^  - a value in a .tags. map in an .examples.|l:^  - a .--module-repo-org=|l:^  One finding per file, .line. the first occurrence, the .summary. naming every line|l:^- MEDIUM when a new module names an owner other than the family.s organization|l:^  - .<name>. is the repository name after .terraform-aws-.|l:^  - The .suggested_fix. is exact" ;;
    d-examples) echo "u:Reads, Fails When and Severity|h:Suggested Fixes|h:Plan evidence" ;;
    f-scope) echo "u:Reads, Fails When and Severity|h:The suggested fix|h:Suggested Fixes|h:The base revision|h:A new module|h:Renamed files|h:Not evaluated|h:Where Check F yields|h:Decisions|h:Worked Cases" ;;
  esac
}
# Check E's Host README Evidence and its pointer line are left out: the prefix is at its size cap,
# so a judgment run keeps the generated content rules as they were.
host_drops_of() {
  case "$1" in
    e-profile) echo "|h:Host README Evidence|l:^Evidence that clears a region: a terraform-docs region" ;;
  esac
}

CHECKS="a-compatibility b-coverage c-structure d-examples e-profile f-scope"
copy "$J/workflow.md" "" "-" ""
echo
# The router sections, the section helper and the host's task lines serve the full variant,
# which reads by run summary; the host's schema trust terms bind the host step, not a judgment
# run. A judgment run runs no mtf-facts and takes no profile snapshot: the host does both, and
# the profile text it needs is in workflow.md. The text SKILL.md routes to is copied from the files it moved to, in its old order of
# headings, minus the parts a judgment run reads on demand or never.
# shortcut: the fetch-before-gap paragraph of Rule 4 is left out to keep the prefix under its cap; copy it when the cap allows.
copy "$S/SKILL.md" "../../" "Skill" \
  "h:When to Use This Skill|h:Run Order per Depth|h:Reading by Depth|h:Read When|h:Moved Sections|l:^- With it, the diff file the caller.s own task text names|l:^- A fourth addition: this skill.s own .findings-check|l:^- With it too, the files the caller.s own task text names on an .Output:. line|l:^- A third addition: this skill.s own|l:^Trust anchors [(]provider source allowlist|l:^[*][*]See:[*][*] .Schema Validation Guide.|l:^- A second addition: the .mtf-facts. binary|l:^A provider fact on a page entry the .Budget"
echo
copy "$R/inputs.md" "../" "Skill" "u:Review Inputs|h:Responsibility Boundaries|l:^- The task may select the profile|l:^- The task may ask for a triage"
echo
copy "$R/output.md" "../" "Skill" "u:Severity and Output|h:Output"
echo
copy "$R/workflow.md" "../" "Skill" \
  "u:Review Steps|h:Check A: Backwards Compatibility|h:Check B: Coverage Gaps Against the Provider Schema|h:Check C: Module Structure|h:Check D: Examples|h:Check E: Profile Conventions|h:Check F: Scope|h:Check G: Behaviour Changes and Claims|h:Check H: Code Outside Terraform|l:^7[.] Select the profile and take its snapshot|l:^8[.] If .mtf-facts. is installed|l:^Classify the changed paths, order the areas|l:^Each check.s full [*][*]Reads|l:^6[.] Run .findings-check|l:^An input whose effect depends on another input|l:^The .rule_id. values named in the checks above"
for c in $CHECKS; do
  echo
  # Pointer lines to the engine files and the rule id lists say nothing a judgment run needs.
  copy "$R/check-$c.md" "../" "Check $(printf '%s' "${c%%-*}" | tr a-f A-F)" "l:moved to .*engine/|l:^.rule_id. prefix|$(drops_of "$c")$(host_drops_of "$c")"
done
echo
echo "## Candidate Criteria"
echo
echo "The Confirm when part of each \`candidate\` rule's section in \`references/engine/\`, in file order. The rest of a section is injected only when its rule is \`not_evaluated\`."
for c in $CHECKS; do
  echo
  copy "$R/engine/check-$c.md" "../engine/" "" "k:Confirm when: "
done
echo
copy "$R/findings-schema.md" "../" "Findings Schema" \
  "h:Length Targets|h:Suggested Fix Contract|h:\`rule_id\` Format|h:Recorded Exceptions|h:Ordering|h:Checking the Findings|h:Incremental Task Lines|h:Earlier Review Task Line|h:Seen, Not Filed|h:Shape|h:Optional Fields"
