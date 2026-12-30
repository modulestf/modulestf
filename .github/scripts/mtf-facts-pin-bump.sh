#!/bin/bash
# Keeps the one pull request that raises the mtf-facts pin to the newest modulestf/facts
# release, one step per run, for .github/workflows/mtf-facts-pin.yml. Run from a full checkout
# of master; needs gh, git, jq, curl. A run does one of these and ends, with a line that says
# which:
#   - opens the pull request for a newer verified release;
#   - rebuilds its branch when master moved or a newer release came;
#   - merges it, in a later run, when this run verified its release again, its head is one
#     commit on current master whose tree is master's with that pin, and its checks passed.
#     This checks the content, not who made the commit;
#   - leaves it alone.
# It never arms auto-merge, which GitHub does not bind to a commit, and turns it off when it
# finds it. A run that needs a person fails, so that its owner is told.
# GH_TOKEN reads modulestf/facts and the checks. WRITE_TOKEN lists, opens, edits and merges
# pull requests; git pushes with the checkout's credential.
set -euo pipefail
PIN=.agents/skills/terraform-module-pr-review/references/mtf-facts-pin.json
FACTS=modulestf/facts
BRANCH=bot/mtf-facts-pin
BOT='github-actions[bot]'
BOT_EMAIL='github-actions[bot]@users.noreply.github.com'
PLATFORMS='darwin_amd64 darwin_arm64 linux_amd64 linux_arm64'
die() { echo "::error::mtf-facts-pin-bump: $*" >&2; exit 1; }
done_with() { echo "mtf-facts-pin-bump: $*"; exit 0; }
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
  local version="$1" out="$2" pinned release commit tag tmp p name hash
  pinned="$(jq -r '.commit | strings' "$PIN")"
  [[ $pinned =~ ^[0-9a-f]{40}$ ]] || die "the pin records no source commit"
  release="$(gh api "repos/$FACTS/releases/tags/$version")" || die "cannot read the release $version"
  jq -e '.draft == false and .prerelease == false' <<< "$release" > /dev/null || die "$version is a draft or a prerelease"

  commit="$(commit_of "$version")"
  tag="$(commit_of "$current")"
  [ "$tag" = "$pinned" ] || die "the tag $current is no longer the pinned commit"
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
    hash="$(sha "$tmp/$name")" || die "cannot hash $name"
    [[ $hash =~ ^[0-9a-f]{64}$ ]] || die "cannot hash $name"
    printf '%s  %s\n' "$hash" "$name"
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

: "${GITHUB_REPOSITORY:?}" "${WRITE_TOKEN:?}"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/mtf-facts-pin.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT
base="$(git rev-parse HEAD)"
# This repository's own pull requests from the bump branch, in one list the server filtered.
pulls="$(own api "repos/$GITHUB_REPOSITORY/pulls?head=${GITHUB_REPOSITORY%/*}:$BRANCH&state=all&per_page=100")" ||
  die "cannot list the pull requests"
# Before anything can refuse: an auto-merge request would merge without the checks below.
armed="$(jq -r '.[] | select(.state == "open" and .auto_merge != null) | .number' <<< "$pulls")" ||
  die "cannot read the pull requests"
for n in $armed; do
  own pr merge "$n" --disable-auto || die "cannot turn auto-merge off for #$n; turn it off by hand"
done
# jq 1.6 ends a -e filter over an empty input with status 0, so a failed read would pass.
! jq -e . < /dev/null > /dev/null 2>&1 || die "this jq takes an empty reply as a success; use jq 1.7 or newer"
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

# A bump of this version that was closed, or merged and then reverted, stays that way.
closed="$(jq --arg t "$subject" '[.[] | select(.state == "closed" and .base.ref == "master" and .title == $t)] | length' <<< "$pulls")" ||
  die "cannot read the pull requests"
[ "$closed" = 0 ] || done_with "waits: a pull request for $newest was already closed or merged"

old="$(git ls-remote origin "refs/heads/$BRANCH" | cut -f 1)"
if [ -n "$old" ]; then
  # The branch is this job's only as one commit on master that changes the pin file alone,
  # under this job's subject. Anything else is never overwritten.
  git fetch -q origin "$BRANCH" || die "cannot fetch $BRANCH"
  # Each read is assigned on its own: inside a test the status of a command is lost.
  parents="$(git rev-list --parents -n 1 "$old")" || die "cannot read the parents of $old"
  read -r _ parent more <<< "$parents"
  was="$(git log -1 --format=%s "$old")" || die "cannot read the subject of $old"
  changed=
  [ -z "$parent" ] || changed="$(git diff --no-renames --name-only "$parent" "$old")" || die "cannot read the files $old changes"
  [[ -n $parent && -z $more ]] && git merge-base --is-ancestor "$parent" "$base" &&
    [ "$changed" = "$PIN" ] &&
    [[ $was =~ ^fix\(pr-review\):\ Pin\ mtf-facts\ v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "stops: $BRANCH is not one commit of this job changing only the pin file. To resume, merge its pull request, or save what you need from it and delete the branch"
fi
pr="$(jq -r '[.[] | select(.state == "open" and .base.ref == "master")][0].number // empty' <<< "$pulls")"
draft="$(jq -r --arg n "$pr" '.[] | select((.number | tostring) == $n) | .draft' <<< "$pulls")" || die "cannot read the pull requests"
# A person may amend the job's commit and keep its shape. With a pull request open, only the
# head its text names as verified is rebuilt or left to be merged.
if [ -n "$old" ] && [ -n "$pr" ]; then
  named="$(jq -r --argjson n "$pr" '.[] | select(.number == $n) | .body // ""' <<< "$pulls" |
    sed -n 's/^Verified for commit \([0-9a-f]\{40\}\):.*/\1/p')" || die "cannot read the text of pull request #$pr"
  [ "$named" = "$old" ] ||
    die "stops: the head of $BRANCH is not the commit pull request #$pr names as verified: a person pushed to it, or editing the text after a push failed. To resume, check that commit and restore the line 'Verified for commit $old:' in the text, or delete the branch, which closes #$pr and rejects its version"
fi
open_pr() { # COMMIT: opens or retitles the pull request; the body names the verified commit
  local body
  body="Pins mtf-facts $newest.

Verified for commit $1: the release is published, its source is on the facts master branch and
descends from the pinned one, each asset's SHA-256 was computed from the downloaded bytes and
equals the release's SHA256SUMS, and each asset has a provenance attestation of the
modulestf/facts release workflow at the tag that names the file with that hash.

The pin job merges this by itself in a later run: it verifies the release again and squash
merges that commit while it is on current master and its test, title and Ladder live checks
passed. To reject this version, close the pull request. To hold it, convert it to a draft."
  if [ -z "$pr" ]; then
    pr="$(own pr create --base master --head "$BRANCH" --title "$subject" --body "$body")"
    pr="${pr##*/}"
  else
    own pr edit "$pr" --title "$subject" --body "$body" > /dev/null
  fi
}
is_current() { # the branch is this version on current master
  [ -n "$old" ] && [ "$parent" = "$base" ] && [ "$was" = "$subject" ]
}

# The tree the head must have: master's, with the pin just verified under its mode on master.
expected_tree() {
  local mode blob
  mode="$(git ls-tree "$base" -- "$PIN" | cut -d ' ' -f 1)" &&
    blob="$(git hash-object -w --no-filters "$TMPD/pin.json")" &&
    GIT_INDEX_FILE="$TMPD/index" git read-tree "$base" &&
    GIT_INDEX_FILE="$TMPD/index" git update-index --cacheinfo "$mode,$blob,$PIN" &&
    GIT_INDEX_FILE="$TMPD/index" git write-tree
}
# Succeeds when SHA passed: the latest attempt of each of its checks succeeded (another check
# than test, title and Ladder live's linux may be neutral or skipped), those three ran in GitHub
# Actions (app 15368), and no status failed or is pending. An earlier failed attempt that a
# person reran does not hold it; a failed run of the same name from another workflow run does.
# A cancelled run counts only when a newer one of its name succeeded: editing the pull request
# text cancels the title run of the push before it.
green() { # SHA
  gh api "repos/$GITHUB_REPOSITORY/commits/$1/check-runs?filter=latest&per_page=100" > "$TMPD/checks.json" || die "cannot read the checks of $1"
  gh api "repos/$GITHUB_REPOSITORY/commits/$1/status" > "$TMPD/status.json" || die "cannot read the checks of $1"
  jq -e --arg sha "$1" '["test", "title", "linux"] as $need | .check_runs as $r |
    def passed: .head_sha == $sha and .status == "completed" and (.conclusion == "success" or
      ((.name | IN($need[]) | not) and (.conclusion == "neutral" or .conclusion == "skipped")));
    def superseded: . as $c | .head_sha == $sha and .conclusion == "cancelled" and any($r[];
      .name == $c.name and .app.id == $c.app.id and .id > $c.id and .conclusion == "success");
    .total_count == ($r | length) and all($r[]; passed or superseded) and
    all($need[]; . as $n | any($r[]; .name == $n and .app.id == 15368 and .conclusion == "success"))' \
    "$TMPD/checks.json" > /dev/null &&
    jq -e '.total_count == 0 or .state == "success"' "$TMPD/status.json" > /dev/null
}
merge_green() { # COMMIT: the head this run verified, on current master; ends the run
  [ "$draft" = false ] || done_with "waits: pull request #$pr is a draft, or that cannot be read; it is not merged"
  green "$1" || done_with "waits: the checks of pull request #$pr are not all green; a failed one needs a person"
  local head
  head="$(git ls-remote --exit-code origin refs/heads/master)" || die "cannot read master before the merge of #$pr"
  [ "${head%%[[:space:]]*}" = "$base" ] || done_with "waits: master moved during this run"
  # The squash subject and body are given here, so an edited title cannot change the release.
  own api -X PUT "repos/$GITHUB_REPOSITORY/pulls/$pr/merge" -f sha="$1" -f merge_method=squash -f commit_title="$subject (#$pr)" -f commit_message="Pins mtf-facts $newest." > /dev/null ||
    die "the merge of #$pr was refused or failed and is not retried; look at the pull request"
  done_with "merged pull request #$pr"
}

# Every run verifies the release as if the bump were new.
verify "$newest" "$TMPD/pin.json"
same=false
if is_current; then
  # Each tree id is read on its own: two failed reads must not compare as equal.
  have="$(git rev-parse --verify "$old^{tree}")" || die "cannot read the tree of $old"
  want="$(expected_tree)" || die "cannot read the tree the head must have"
  [[ -n $have && -n $want ]] || die "cannot read the tree of $old or the one it must have"
  [ "$have" != "$want" ] || same=true
fi
if [ "$same" = true ]; then
  if [ -n "$pr" ]; then merge_green "$old"; fi
  # A current branch with no pull request keeps its commit.
  open_pr "$old"
  done_with "opened pull request #$pr for the current $BRANCH"
fi
! is_current || [ -z "$pr" ] ||
  die "stops: the commit on $BRANCH is not master with the pin verified now for $newest. To resume, find out why it differs, then delete the branch"
# With no pull request open, a closed one that names this head says the job wrote it: closing
# keeps the branch, and the next release is built over it. Any other head is not overwritten.
[ -z "$old" ] || [ -n "$pr" ] ||
  jq -e --arg h "$old" 'any(.[]; .state == "closed" and .base.ref == "master" and
    (.body // "" | test("(^|\n)Verified for commit " + $h + ":")))' <<< "$pulls" > /dev/null ||
  die "stops: no open or closed pull request says the head of $BRANCH was verified. To resume, delete the branch"
git checkout -q -B "$BRANCH"
cp "$TMPD/pin.json" "$PIN"
git add -- "$PIN"
git -c "user.name=$BOT" -c "user.email=$BOT_EMAIL" commit -q -m "$subject"
git push -q "--force-with-lease=refs/heads/$BRANCH:$old" origin "HEAD:refs/heads/$BRANCH"
open_pr "$(git rev-parse HEAD)"
done_with "pushed $newest to pull request #$pr"
