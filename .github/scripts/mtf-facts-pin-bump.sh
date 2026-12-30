#!/bin/bash
# Keeps the one pull request that raises the mtf-facts pin to the newest modulestf/facts
# release, one step per run, for .github/workflows/mtf-facts-pin.yml. Run from a full checkout
# of master; needs gh, git, jq, curl. A run does one of these and ends, with a line that says
# which:
#   - opens the pull request for a newer verified release;
#   - rebuilds its branch when master moved or a newer release came;
#   - leaves it alone.
# It turns on GitHub's auto-merge only for a head this run verified, and only while master's
# rules require the checks below on an up-to-date branch; otherwise a person merges. A later
# push by a person leaves auto-merge on, so the required title check (pr-title-lint.yml) fails
# on any head the pull request text does not name. A run that needs a person fails, so that
# its owner is told.
# GH_TOKEN reads modulestf/facts and the rules. WRITE_TOKEN lists, opens, edits and arms pull
# requests; git pushes with the checkout's credential.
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
# The one open pull request of the branch, and whether it is a draft or has auto-merge on.
pr="$(jq -r '[.[] | select(.state == "open" and .base.ref == "master")][0].number // empty' <<< "$pulls")"
open_is() { jq -e --arg n "$pr" "any(.[]; (.number | tostring) == \$n and $1)" <<< "$pulls" > /dev/null; }
draft=false auto=false
if [ -n "$pr" ]; then
  ! open_is '.draft == true' || draft=true
  ! open_is '.auto_merge != null' || auto=true
fi
auto_off() {
  [ "$auto" != true ] || own pr merge "$pr" --disable-auto ||
    die "cannot turn auto-merge off for #$pr; turn it off by hand"
}
stop() { auto_off; die "$*"; } # a person has to look, and nothing merges meanwhile
# The checks master must require, each from GitHub Actions (app 15368). Both run on every
# pull request; a check that does not would block merges for ever.
required() {
  gh api "repos/$GITHUB_REPOSITORY/rules/branches/master" | jq -e 'any(.[]; .type == "required_status_checks"
    and .parameters.strict_required_status_checks_policy == true
    and (["test", "title"] - [.parameters.required_status_checks[] | select(.integration_id == 15368) | .context]) == [])' > /dev/null
}
auto_on() { # COMMIT: the head this run verified
  [ "$draft" != true ] || { echo "mtf-facts-pin-bump: #$pr is a draft; auto-merge stays off"; return 0; }
  required || { echo "mtf-facts-pin-bump: master does not require test and title on an up-to-date branch, or its rules cannot be read; a person merges #$pr"; return 0; }
  # Right after a push GitHub may not know yet whether it can merge, so retry.
  local wait
  for wait in 5 10 15 0; do
    ! own pr merge "$pr" --auto --squash --match-head-commit "$1" || return 0
    sleep "$wait"
  done
  die "cannot enable auto-merge for #$pr; merge it yourself once CI is green on current master"
}
# A bump of this version that was closed, or merged and then reverted, stays that way.
closed="$(jq --arg t "$subject" '[.[] | select(.state == "closed" and .base.ref == "master" and .title == $t)] | length' <<< "$pulls")" ||
  die "cannot read the pull requests"
[ "$closed" = 0 ] || done_with "waits: a pull request for $newest was already closed or merged"

old="$(git ls-remote origin "refs/heads/$BRANCH" | cut -f 1)"
if [ -n "$old" ]; then
  # The branch is this job's only as one commit on master that changes the pin file alone,
  # under this job's subject. Anything else is never overwritten.
  git fetch -q origin "$BRANCH" || die "cannot fetch $BRANCH"
  read -r _ parent more <<< "$(git rev-list --parents -n 1 "$old")"
  [[ -n $parent && -z $more ]] && git merge-base --is-ancestor "$parent" "$base" &&
    [ "$(git diff --no-renames --name-only "$parent" "$old")" = "$PIN" ] &&
    [[ $(git log -1 --format=%s "$old") =~ ^fix\(pr-review\):\ Pin\ mtf-facts\ v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    stop "stops: $BRANCH is not one commit of this job changing only the pin file. To resume, merge its pull request, or save what you need from it and delete the branch"
fi
# A person may amend the job's commit and keep its shape. With a pull request open, only the
# head its text names as verified is rebuilt or left to be merged.
if [ -n "$old" ] && [ -n "$pr" ]; then
  named="$(jq -r --argjson n "$pr" '.[] | select(.number == $n) | .body // ""' <<< "$pulls" |
    sed -n 's/^Verified for commit \([0-9a-f]\{40\}\):.*/\1/p')" || die "cannot read the text of pull request #$pr"
  [ "$named" = "$old" ] ||
    stop "stops: the head of $BRANCH is not the commit pull request #$pr names as verified: a person pushed to it, or editing the text after a push failed. To resume, check that commit and restore the line 'Verified for commit $old:' in the text, or delete the branch, which closes #$pr and rejects its version"
fi
open_pr() { # COMMIT: opens or retitles the pull request; the body names the verified commit
  local body
  body="Pins mtf-facts $newest.

Verified for commit $1: the release is published, its source is on the facts master branch and
descends from the pinned one, each asset's SHA-256 was computed from the downloaded bytes and
equals the release's SHA256SUMS, and each asset has a provenance attestation of the
modulestf/facts release workflow at the tag that names the file with that hash.

When master requires the test and title checks on an up-to-date branch, this pull request
merges by itself once they pass on that commit; otherwise a person merges it. The title check
fails on any other head. To reject this version, close the pull request. To hold it, convert it
to a draft."
  if [ -z "$pr" ]; then
    pr="$(own pr create --base master --head "$BRANCH" --title "$subject" --body "$body")"
    pr="${pr##*/}"
  else
    own pr edit "$pr" --title "$subject" --body "$body" > /dev/null
  fi
}
is_current() { # the branch is this version on current master
  [ -n "$old" ] && [ "$parent" = "$base" ] && [ "$(git log -1 --format=%s "$old")" = "$subject" ]
}

# An open pull request of a current branch keeps its commit and its CI results.
# This run has not verified that commit, so it only ever turns auto-merge off here.
if [ -n "$pr" ] && is_current; then
  if required; then
    [ "$auto" != true ] || done_with "waits: pull request #$pr is current and merges by itself once its checks pass"
  else
    auto_off
  fi
  done_with "waits: pull request #$pr is current; a person merges it"
fi
verify "$newest" "$TMPD/pin.json"
# A current branch with no pull request keeps its commit when it holds the pin just verified.
if is_current && git show "$old:$PIN" | cmp -s - "$TMPD/pin.json"; then
  open_pr "$old"
  auto_on "$old"
  done_with "opened pull request #$pr for the current $BRANCH"
fi
# With no pull request open, a closed one that names this head says the job wrote it: closing
# keeps the branch, and the next release is built over it. Any other head is not overwritten.
[ -z "$old" ] || [ -n "$pr" ] ||
  jq -e --arg h "$old" 'any(.[]; .state == "closed" and .base.ref == "master" and
    (.body // "" | test("(^|\n)Verified for commit " + $h + ":")))' <<< "$pulls" > /dev/null ||
  die "stops: no open or closed pull request says the head of $BRANCH was verified. To resume, delete the branch"
# Off over the push: it comes back on only for the new commit, under the rules as they are now.
auto_off
git checkout -q -B "$BRANCH"
cp "$TMPD/pin.json" "$PIN"
git add -- "$PIN"
git -c "user.name=$BOT" -c "user.email=$BOT_EMAIL" commit -q -m "$subject"
git push -q "--force-with-lease=refs/heads/$BRANCH:$old" origin "HEAD:refs/heads/$BRANCH"
open_pr "$(git rev-parse HEAD)"
auto_on "$(git rev-parse HEAD)"
done_with "pushed $newest to pull request #$pr"
