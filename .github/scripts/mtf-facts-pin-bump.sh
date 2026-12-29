#!/bin/bash
# Raises the mtf-facts pin to a newer modulestf/facts release, for
# .github/workflows/mtf-facts-pin.yml. Run from the repository root; needs gh, git, jq, curl.
# GH_TOKEN reads modulestf/facts; open also writes this repository with it.
#   pin   verifies the newest release and rewrites the pin file. Prints "version=vX.Y.Z", or
#         nothing on stdout when no release is newer.
#   open  VERSION: commits the rewritten pin to the bump branch and opens or updates its
#         pull request. Prints "pr=N" and "sha=S", or nothing when it must leave things alone.
#   merge VERSION PR SHA: waits for CI on SHA, verifies the release again, then squash merges
#         that SHA and no other. GH_TOKEN reads workflow runs, MERGE_TOKEN merges.
# open and merge take GITHUB_REPOSITORY.
set -euo pipefail
PIN=.agents/skills/terraform-module-pr-review/references/mtf-facts-pin.json
FACTS=modulestf/facts
BRANCH=bot/mtf-facts-pin
BOT='github-actions[bot]'
BOT_EMAIL='github-actions[bot]@users.noreply.github.com'
PLATFORMS='darwin_amd64 darwin_arm64 linux_amd64 linux_arm64'
# The workflow runs a pin change starts, each of which must succeed. master requires no
# status check, so this list is the gate.
REQUIRED='[[".github/workflows/test.yml","pull_request"],
  [".github/workflows/ladder-live.yml","pull_request"],
  [".github/workflows/ladder-live.yml","push"],
  [".github/workflows/pr-title-lint.yml","pull_request"]]'
POLLS=90 # 30 seconds apart
die() { echo "::error::mtf-facts-pin-bump: $*" >&2; exit 1; }
sha() { if command -v sha256sum > /dev/null; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi; }
title() { printf 'fix(pr-review): Pin mtf-facts %s' "$1"; }
is_version() { [[ $1 =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/mtf-facts-pin.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

newer() { # A B: A is a higher version than B
  jq -en --arg a "$1" --arg b "$2" 'def v: ltrimstr("v") | split(".") | map(tonumber); ($a | v) > ($b | v)' > /dev/null
}
commit_of() { gh api "repos/$FACTS/commits/$1" --jq .sha || die "cannot resolve the tag $1"; }
contains() { # BASE HEAD WHY: HEAD is BASE or descends from it
  local status
  status="$(gh api "repos/$FACTS/compare/$1...$2" --jq .status)" || die "cannot compare $1 with $2"
  case "$status" in ahead | identical) ;; *) die "$3" ;; esac
}

# verify VERSION CURRENT_PIN OUT: every check of one release; writes its pin to OUT, or dies.
verify() {
  local version="$1" base="$2" out="$3" current pinned release commit tmp p name hash
  current="$(jq -r '.version | strings' "$base")"
  pinned="$(jq -r '.commit | strings' "$base")"
  is_version "$current" || die "the pinned version '$current' is not vX.Y.Z"
  [[ $pinned =~ ^[0-9a-f]{40}$ ]] || die "the pin records no source commit"
  newer "$version" "$current" || die "$version is not newer than the pinned $current"
  release="$(gh api "repos/$FACTS/releases/tags/$version")" || die "cannot read the release $version"
  jq -e '.draft == false and .prerelease == false' <<< "$release" > /dev/null || die "$version is a draft or a prerelease"

  commit="$(commit_of "$version")"
  [ "$(commit_of "$current")" = "$pinned" ] || die "the tag $current is no longer the pinned commit"
  contains "$commit" master "$version is not on the master branch of $FACTS"
  # A higher version built from an older source would roll the pin back.
  contains "$pinned" "$commit" "$version does not descend from the source of $current"

  tmp="$(mktemp -d "$TMPD/release.XXXXXX")"
  # The downloaded files are hashed and verified here and never run.
  for name in $(for p in $PLATFORMS; do echo "mtf-facts_${version}_$p"; done) SHA256SUMS; do
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --max-time 300 -o "$tmp/$name" \
      "https://github.com/$FACTS/releases/download/$version/$name" || die "download of $name failed"
  done
  for p in $PLATFORMS; do
    name="mtf-facts_${version}_$p"
    printf '%s  %s\n' "$(sha "$tmp/$name")" "$name"
  done | LC_ALL=C sort > "$tmp/computed"
  LC_ALL=C sort "$tmp/SHA256SUMS" | cmp -s - "$tmp/computed" ||
    die "$version: SHA256SUMS does not equal the hashes of the downloaded assets"
  while read -r hash name; do
    # gh matches an attestation by digest alone, so the file's own name must be in the
    # verified statement beside that digest: a renamed binary of another platform is not.
    gh attestation verify "$tmp/$name" --repo "$FACTS" \
      --signer-workflow "$FACTS/.github/workflows/release.yml" \
      --source-ref "refs/tags/$version" --source-digest "$commit" --deny-self-hosted-runners --format json |
      jq -e --arg n "$name" --arg d "$hash" \
        'any(.[].verificationResult.statement.subject[]; .name == $n and .digest.sha256 == $d)' > /dev/null ||
      die "$version: no valid provenance attestation for $name"
  done < "$tmp/computed"

  jq -Rn --arg v "$version" --arg c "$commit" --arg repo "$FACTS" '{schema_version: 1, version: $v, commit: $c, platforms:
    ([inputs | split("  ") | {key: (.[1] | ltrimstr("mtf-facts_\($v)_")), value:
      {url: "https://github.com/\($repo)/releases/download/\($v)/\(.[1])", sha256: .[0]}}]
     | sort_by(.key) | from_entries)}' < "$tmp/computed" > "$out"
}

cmd_pin() {
  local current releases newest
  current="$(jq -r '.version | strings' "$PIN")"
  is_version "$current" || die "the pinned version '$current' is not vX.Y.Z"
  releases="$(gh api "repos/$FACTS/releases?per_page=100")" || die "cannot list the $FACTS releases"
  # The highest version that is published and strictly above the pin: never a downgrade.
  newest="$(jq -r --arg cur "$current" 'def v: ltrimstr("v") | split(".") | map(tonumber);
    [.[] | select(.draft == false and .prerelease == false)
         | select(.tag_name | test("^v(0|[1-9][0-9]*)(\\.(0|[1-9][0-9]*)){2}$"))
         | select((.tag_name | v) > ($cur | v))]
    | max_by(.tag_name | v) | .tag_name // empty' <<< "$releases")" || die "cannot read the release list"
  if [ -z "$newest" ]; then echo "no release newer than $current" >&2; return 0; fi
  verify "$newest" "$PIN" "$TMPD/pin.json"
  cp "$TMPD/pin.json" "$PIN"
  echo "version=$newest"
}

cmd_open() {
  local version="$1" closed old pr foreign head body
  is_version "$version" || die "'$version' is not vX.Y.Z"
  : "${GITHUB_REPOSITORY:?}"
  # A bump of this version that was closed, or merged and then reverted, stays that way.
  closed="$(T="$(title "$version")" gh pr list --head "$BRANCH" --base master --state closed --json title,isCrossRepository \
    --jq '[.[] | select((.isCrossRepository | not) and .title == env.T)] | length')" || die "cannot list the closed pull requests"
  if [ "$closed" != 0 ]; then
    echo "::warning::a pull request for $version was already closed or merged; not opening it again." >&2
    return 0
  fi
  old="$(git ls-remote origin "refs/heads/$BRANCH" | cut -f 1)"
  if [ -n "$old" ]; then
    # A commit a person added, such as a test fix for a new release, is never overwritten
    # and never merged by this job, with or without a pull request.
    foreign="$(gh api "repos/$GITHUB_REPOSITORY/compare/master...$old" |
      jq --arg e "$BOT_EMAIL" '[.commits[] | select(.commit.author.email != $e or .commit.committer.email != $e)] | length')" ||
      die "cannot read the commits of $BRANCH"
    if [ "$foreign" != 0 ]; then
      echo "::warning::$BRANCH has commits this job did not make; not touching it." >&2
      return 0
    fi
  fi
  pr="$(gh pr list --head "$BRANCH" --base master --state open --json number,isCrossRepository \
    --jq '[.[] | select(.isCrossRepository | not)][0].number // empty')"
  git checkout -q -B "$BRANCH"
  git add -- "$PIN"
  git -c "user.name=$BOT" -c "user.email=$BOT_EMAIL" commit -q -m "$(title "$version")"
  head="$(git rev-parse HEAD)"
  body="Pins mtf-facts $version. Each asset's SHA-256 was computed from the downloaded bytes, equals
the release's SHA256SUMS, and has a provenance attestation of the modulestf/facts release
workflow at the tag. The workflow that opened this merges it once CI succeeds on this commit."
  # An edit starts a title check that the push's one cancels. Editing first keeps that cancelled
  # run off the new head.
  [ -z "$pr" ] || gh pr edit "$pr" --title "$(title "$version")" --body "$body" > /dev/null
  git push -q "--force-with-lease=refs/heads/$BRANCH:$old" origin "HEAD:refs/heads/$BRANCH"
  if [ -z "$pr" ]; then
    pr="$(gh pr create --base master --head "$BRANCH" --title "$(title "$version")" --body "$body")"
    pr="${pr##*/}"
  fi
  echo "pr=$pr"
  echo "sha=$head"
}

# green | wait | red, from the workflow runs of one commit. Every run must be finished and good.
# A cancelled run is passed over only when a later one of its workflow and event replaced it.
verdict() {
  jq -rs --argjson need "$REQUIRED" '[.[].workflow_runs[]] as $all
    | [$all | group_by([.path, .event])[] | max_by(.id)] as $last
    | def bad: .status == "completed" and (.conclusion | IN("success", "skipped", "neutral") | not);
      if any($last[]; bad) or any($all[]; bad and .conclusion != "cancelled") then "red"
      elif all($all[]; .status == "completed") and
           all($need[]; . as $n | any($last[]; [.path, .event] == $n and .conclusion == "success")) then "green"
      else "wait" end'
}

wait_green() { # SHA PR
  local i=0 runs state
  while :; do
    state="wait"
    if runs="$(gh api --paginate "repos/$GITHUB_REPOSITORY/actions/runs?head_sha=$1&per_page=100")"; then
      state="$(verdict <<< "$runs")" || die "cannot read the workflow runs of $1"
    fi
    case "$state" in
      green) return 0 ;;
      red) die "a workflow failed on $1; pull request #$2 stays open" ;;
    esac
    i=$((i + 1))
    [ "$i" -lt "$POLLS" ] || die "CI did not finish on $1; pull request #$2 stays open"
    sleep 30
  done
}

cmd_merge() {
  local version="$1" pr="$2" head="$3"
  is_version "$version" || die "'$version' is not vX.Y.Z"
  [[ $pr =~ ^[0-9]+$ && $head =~ ^[0-9a-f]{40}$ ]] || die "bad pull request '$pr' or commit '$head'"
  : "${GITHUB_REPOSITORY:?}" "${MERGE_TOKEN:?}"
  git show "$head:$PIN" > "$TMPD/head.json" || die "cannot read the pin of $head"
  wait_green "$head" "$pr"
  # The release may have been withdrawn or replaced, and master's pin raised, while CI ran.
  git fetch -q origin master || die "cannot fetch master"
  git show "FETCH_HEAD:$PIN" > "$TMPD/base.json" || die "cannot read the pin of master"
  verify "$version" "$TMPD/base.json" "$TMPD/again.json"
  cmp -s "$TMPD/again.json" "$TMPD/head.json" || die "$version no longer matches the pin of pull request #$pr"
  wait_green "$head" "$pr"
  # No --auto: with no required check it merges at once, whatever CI says. A merge GitHub
  # refuses is tried again by the next run.
  GH_TOKEN="$MERGE_TOKEN" gh pr merge "$pr" --squash --match-head-commit "$head" --subject "$(title "$version") (#$pr)" ||
    die "could not merge pull request #$pr"
}

case "${1-}" in
  pin) cmd_pin ;;
  open) cmd_open "${2-}" ;;
  merge) cmd_merge "${2-}" "${3-}" "${4-}" ;;
  *) echo "usage: mtf-facts-pin-bump.sh pin | open VERSION | merge VERSION PR SHA" >&2; exit 2 ;;
esac
