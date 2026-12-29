#!/bin/bash
# Keeps the mtf-facts pin at the newest modulestf/facts release, one step per run, for
# .github/workflows/mtf-facts-pin.yml. Run from a full checkout of master; needs gh, git, jq,
# curl. A run does one of these and ends, with a line that says which; it never waits:
#   - opens the one bump pull request for a newer verified release;
#   - rebuilds its branch when master moved or a newer release came, or opens the pull request
#     again for a branch that is current;
#   - merges it, when it is on current master, every workflow run of it succeeded and the
#     release verifies again.
# GH_TOKEN reads modulestf/facts and this repository's workflow runs. WRITE_TOKEN lists,
# opens, edits and merges pull requests; git pushes with the checkout's credential.
set -euo pipefail
PIN=.agents/skills/terraform-module-pr-review/references/mtf-facts-pin.json
FACTS=modulestf/facts
BRANCH=bot/mtf-facts-pin
BOT='github-actions[bot]'
BOT_EMAIL='github-actions[bot]@users.noreply.github.com'
PLATFORMS='darwin_amd64 darwin_arm64 linux_amd64 linux_arm64'
# The workflows whose pull_request run must succeed. master requires no status check, so this
# list is the gate. No push run is required: a rebuild with the same pin starts none.
REQUIRED='[[".github/workflows/test.yml","pull_request"],
  [".github/workflows/ladder-live.yml","pull_request"],
  [".github/workflows/pr-title-lint.yml","pull_request"]]'
die() { echo "::error::mtf-facts-pin-bump: $*" >&2; exit 1; }
done_with() { echo "mtf-facts-pin-bump: $*"; exit 0; }
needs_person() { echo "::warning::mtf-facts-pin-bump: $*"; exit 0; }
own() { GH_TOKEN="$WRITE_TOKEN" gh "$@"; }
sha() { if command -v sha256sum > /dev/null; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi; }
title() { printf 'fix(pr-review): Pin mtf-facts %s' "$1"; }
is_version() { [[ $1 =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; }
commit_of() { gh api "repos/$FACTS/commits/refs/tags/$1" --jq .sha || die "cannot resolve the tag $1"; }
contains() { # BASE HEAD WHY: HEAD is BASE or descends from it
  local status
  status="$(gh api "repos/$FACTS/compare/$1...$2" --jq .status)" || die "cannot compare $1 with $2"
  case "$status" in ahead | identical) ;; *) die "$3" ;; esac
}

# verify VERSION OUT: every check of one release above the pin; writes its pin to OUT, or dies.
verify() {
  local version="$1" out="$2" pinned release commit tmp p name hash
  pinned="$(jq -r '.commit | strings' "$PIN")"
  [[ $pinned =~ ^[0-9a-f]{40}$ ]] || die "the pin records no source commit"
  release="$(gh api "repos/$FACTS/releases/tags/$version")" || die "cannot read the release $version"
  jq -e '.draft == false and .prerelease == false' <<< "$release" > /dev/null || die "$version is a draft or a prerelease"

  commit="$(commit_of "$version")"
  [ "$(commit_of "$current")" = "$pinned" ] || die "the tag $current is no longer the pinned commit"
  contains "$commit" heads/master "$version is not on the master branch of $FACTS"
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

# green | wait | red, from the workflow runs of the bump commit. Only runs of this
# repository's bump branch count, and every one must be finished and good; a cancelled run is
# passed over only when a later one of its workflow and event replaced it. A required
# pull_request run must be of this pull request alone, against master at the current commit.
verdict() { # PR BASE, pages of runs on stdin
  jq -rs --argjson need "$REQUIRED" --arg branch "$BRANCH" --arg repo "$GITHUB_REPOSITORY" --argjson pr "$1" --arg base "$2" '
    [.[].workflow_runs[] | select(.head_branch == $branch and .head_repository.full_name == $repo)] as $all
    | [$all | group_by([.path, .event])[] | max_by(.id)] as $last
    | def bad: .status == "completed" and (.conclusion | IN("success", "skipped", "neutral") | not);
      def bound: .event != "pull_request" or [.pull_requests[] | [.number, .base.ref, .base.sha]] == [[$pr, "master", $base]];
      if any($last[]; bad) or any($all[]; bad and .conclusion != "cancelled") then "red"
      elif all($all[]; .status == "completed") and
           all($need[]; . as $n | any($last[]; [.path, .event] == $n and .conclusion == "success" and bound)) then "green"
      else "wait" end'
}

: "${GITHUB_REPOSITORY:?}" "${WRITE_TOKEN:?}"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/mtf-facts-pin.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT
base="$(git rev-parse HEAD)"
current="$(jq -r '.version | strings' "$PIN")"
is_version "$current" || die "the pinned version '$current' is not vX.Y.Z"
releases="$(gh api "repos/$FACTS/releases?per_page=100")" || die "cannot list the $FACTS releases"
# The highest version that is published and strictly above the pin: never a downgrade.
newest="$(jq -r --arg cur "$current" 'def v: ltrimstr("v") | split(".") | map(tonumber);
  [.[] | select(.draft == false and .prerelease == false)
       | select(.tag_name | test("^v(0|[1-9][0-9]*)(\\.(0|[1-9][0-9]*)){2}$"))
       | select((.tag_name | v) > ($cur | v))]
  | max_by(.tag_name | v) | .tag_name // empty' <<< "$releases")" || die "cannot read the release list"
[ -n "$newest" ] || done_with "waits: no release newer than $current"
subject="$(title "$newest")"

# This repository's own pull requests from the bump branch, in one list the server filtered.
pulls="$(own api "repos/$GITHUB_REPOSITORY/pulls?head=${GITHUB_REPOSITORY%/*}:$BRANCH&state=all&per_page=100")" ||
  die "cannot list the pull requests"
# A bump of this version that was closed, or merged and then reverted, stays that way.
closed="$(jq --arg t "$subject" '[.[] | select(.state == "closed" and .base.ref == "master" and .title == $t)] | length' <<< "$pulls")" ||
  die "cannot read the pull requests"
[ "$closed" = 0 ] || done_with "waits: a pull request for $newest was already closed or merged"

old="$(git ls-remote origin "refs/heads/$BRANCH" | cut -f 1)"
if [ -n "$old" ]; then
  # The branch is this job's only as one commit on master that changes the pin file alone,
  # under this job's subject. Anything else is never overwritten and never merged.
  git fetch -q origin "$BRANCH" || die "cannot fetch $BRANCH"
  read -r _ parent more <<< "$(git rev-list --parents -n 1 "$old")"
  [[ -n $parent && -z $more ]] && git merge-base --is-ancestor "$parent" "$base" &&
    [ "$(git diff --no-renames --name-only "$parent" "$old")" = "$PIN" ] &&
    [[ $(git log -1 --format=%s "$old") =~ ^fix\(pr-review\):\ Pin\ mtf-facts\ v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    needs_person "stops: $BRANCH is not one commit of this job changing only the pin file"
fi
pr="$(jq -r '[.[] | select(.state == "open" and .base.ref == "master")][0].number // empty' <<< "$pulls")"
body="Pins mtf-facts $newest. Each asset's SHA-256 was computed from the downloaded bytes, equals
the release's SHA256SUMS, and has a provenance attestation of the modulestf/facts release
workflow at the tag. A later run of the workflow that opened this merges it once CI succeeds."
open_pr() {
  pr="$(own pr create --base master --head "$BRANCH" --title "$subject" --body "$body")"
  pr="${pr##*/}"
}

# Step one or two: no branch yet, or one behind master or the releases. A branch that is
# current keeps its commit and its CI results.
if [ -z "$old" ] || [ "$parent" != "$base" ] || [ "$(git log -1 --format=%s "$old")" != "$subject" ]; then
  verify "$newest" "$TMPD/pin.json"
  git checkout -q -B "$BRANCH"
  cp "$TMPD/pin.json" "$PIN"
  git add -- "$PIN"
  git -c "user.name=$BOT" -c "user.email=$BOT_EMAIL" commit -q -m "$subject"
  git push -q "--force-with-lease=refs/heads/$BRANCH:$old" origin "HEAD:refs/heads/$BRANCH"
  if [ -z "$pr" ]; then open_pr; else own pr edit "$pr" --title "$subject" --body "$body" > /dev/null; fi
  done_with "pushed $newest to pull request #$pr; waits for CI"
fi
if [ -z "$pr" ]; then
  open_pr
  done_with "opened pull request #$pr for the current $BRANCH; waits for CI"
fi

# Step three. A second pull request with this commit as its head would own some of its runs.
heads="$(jq -r --arg h "$old" '[.[] | select(.head.sha == $h) | .number] | join(" ")' <<< "$pulls")" ||
  die "cannot read the pull requests of $old"
[ "$heads" = "$pr" ] || needs_person "stops: the pull requests of $old are '$heads', not only #$pr"
runs="$(gh api --paginate "repos/$GITHUB_REPOSITORY/actions/runs?head_sha=$old&per_page=100")" ||
  die "cannot read the workflow runs of $old"
state="$(verdict "$pr" "$base" <<< "$runs")" || die "cannot read the workflow runs of $old"
case "$state" in
  green) ;;
  red) needs_person "stops: a workflow failed on pull request #$pr" ;;
  *) done_with "waits: CI of pull request #$pr has not succeeded yet" ;;
esac
# The release may have been withdrawn or replaced since the pull request was built.
verify "$newest" "$TMPD/pin.json"
git show "$old:$PIN" | cmp -s - "$TMPD/pin.json" || die "$newest no longer matches the pin of pull request #$pr"
[ "$(git ls-remote origin refs/heads/master | cut -f 1)" = "$base" ] || done_with "waits: master moved; the next run rebuilds"
# No --auto: with no required check it merges at once, whatever CI says.
own pr merge "$pr" --squash --match-head-commit "$old" --subject "$subject (#$pr)" || die "could not merge pull request #$pr"
done_with "merged pull request #$pr"
