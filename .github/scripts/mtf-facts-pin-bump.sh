#!/bin/bash
# Raises the mtf-facts pin to a newer modulestf/facts release, for
# .github/workflows/mtf-facts-pin.yml. Run from the repository root; needs gh, git, jq, curl.
#   pin   verifies the newest release and rewrites the pin file. Prints "version=vX.Y.Z", or
#         nothing on stdout when no release is newer. GH_TOKEN reads modulestf/facts.
#   open  VERSION: commits the rewritten pin to the bump branch and opens or updates its
#         pull request. Prints "pr=N" and "sha=S", or nothing when a person has commits there.
#   merge VERSION PR SHA: waits for CI on SHA, then squash merges that SHA and no other.
#         CHECKS_TOKEN reads this repository's check runs.
# open and merge take GH_TOKEN with write access, and GITHUB_REPOSITORY.
set -euo pipefail
PIN=.agents/skills/terraform-module-pr-review/references/mtf-facts-pin.json
FACTS=modulestf/facts
BRANCH=bot/mtf-facts-pin
BOT='github-actions[bot]'
BOT_EMAIL='github-actions[bot]@users.noreply.github.com'
PLATFORMS='darwin_amd64 darwin_arm64 linux_amd64 linux_arm64'
# The job names that must succeed: test.yml's gate and ladder-live.yml, which a pin change
# starts. master requires no status check, so this list is the gate.
REQUIRED='["test","linux"]'
POLLS=90 # 30 seconds apart

die() { echo "::error::mtf-facts-pin-bump: $*" >&2; exit 1; }
sha() { if command -v sha256sum > /dev/null; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi; }
title() { printf 'fix(pr-review): Pin mtf-facts %s' "$1"; }
is_version() { [[ $1 =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; }

cmd_pin() {
  local current releases newest release commit status tmp p name url want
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

  release="$(jq -c --arg t "$newest" '.[] | select(.tag_name == $t)' <<< "$releases")"
  want="$( (for p in $PLATFORMS; do echo "mtf-facts_${newest}_$p"; done; echo SHA256SUMS) | LC_ALL=C sort)"
  [ "$(jq -r '.assets[].name' <<< "$release" | LC_ALL=C sort)" = "$want" ] ||
    die "$newest does not have exactly the expected assets"

  commit="$(gh api "repos/$FACTS/commits/$newest" --jq .sha)" || die "cannot resolve the tag $newest"
  status="$(gh api "repos/$FACTS/compare/$commit...master" --jq .status)" || die "cannot compare $newest with master"
  case "$status" in ahead | identical) ;; *) die "$newest is not on the master branch of $FACTS" ;; esac

  tmp="$(mktemp -d "${TMPDIR:-/tmp}/mtf-facts-pin.XXXXXX")"
  PIN_TMP="$tmp"
  trap 'rm -rf "$PIN_TMP"' EXIT
  # The downloaded files are hashed and verified here and never run.
  for name in $want; do
    url="https://github.com/$FACTS/releases/download/$newest/$name"
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --max-time 300 -o "$tmp/$name" "$url" ||
      die "download of $url failed"
  done
  for p in $PLATFORMS; do
    name="mtf-facts_${newest}_$p"
    printf '%s  %s\n' "$(sha "$tmp/$name")" "$name"
  done | LC_ALL=C sort > "$tmp/computed"
  LC_ALL=C sort "$tmp/SHA256SUMS" | cmp -s - "$tmp/computed" ||
    die "$newest: SHA256SUMS does not equal the hashes of the downloaded assets"
  for p in $PLATFORMS; do
    gh attestation verify "$tmp/mtf-facts_${newest}_$p" --repo "$FACTS" \
      --signer-workflow "$FACTS/.github/workflows/release.yml" \
      --source-ref "refs/tags/$newest" --source-digest "$commit" --deny-self-hosted-runners >&2 ||
      die "$newest: no valid provenance attestation for $p"
  done

  jq -Rn --arg v "$newest" --arg repo "$FACTS" '{schema_version: 1, version: $v, platforms:
    ([inputs | split("  ") | {key: (.[1] | ltrimstr("mtf-facts_\($v)_")), value:
      {url: "https://github.com/\($repo)/releases/download/\($v)/\(.[1])", sha256: .[0]}}]
     | sort_by(.key) | from_entries)}' < "$tmp/computed" > "$tmp/pin.json"
  cp "$tmp/pin.json" "$PIN"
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
  pr="$(gh pr list --head "$BRANCH" --base master --state open --json number,isCrossRepository \
    --jq '[.[] | select(.isCrossRepository | not)][0].number // empty')"
  if [ -n "$pr" ] && [ -n "$old" ]; then
    # A commit a person added, such as a test fix for the new release, is never overwritten
    # and never merged by this job.
    foreign="$(gh api "repos/$GITHUB_REPOSITORY/compare/master...$old" |
      jq --arg e "$BOT_EMAIL" '[.commits[] | select(.commit.author.email != $e or .commit.committer.email != $e)] | length')" ||
      die "cannot read the commits of pull request #$pr"
    if [ "$foreign" != 0 ]; then
      echo "::warning::pull request #$pr has commits of a person; not updating or merging it." >&2
      return 0
    fi
  fi
  git checkout -q -B "$BRANCH"
  git add -- "$PIN"
  git -c "user.name=$BOT" -c "user.email=$BOT_EMAIL" commit -q -m "$(title "$version")"
  head="$(git rev-parse HEAD)"
  git push -q "--force-with-lease=refs/heads/$BRANCH:$old" origin "HEAD:refs/heads/$BRANCH"
  body="Pins mtf-facts $version. Each asset's SHA-256 was computed from the downloaded bytes, equals
the release's SHA256SUMS, and has a provenance attestation of the modulestf/facts release
workflow at the tag. The workflow that opened this merges it once CI succeeds on this commit."
  if [ -z "$pr" ]; then
    pr="$(gh pr create --base master --head "$BRANCH" --title "$(title "$version")" --body "$body")"
    pr="${pr##*/}"
  else
    gh pr edit "$pr" --title "$(title "$version")" --body "$body" > /dev/null
  fi
  echo "pr=$pr"
  echo "sha=$head"
}

# green | wait | red, from the check runs of one commit
verdict() {
  jq -rs --argjson need "$REQUIRED" '[.[].check_runs[]] as $r
    | if any($r[]; .status == "completed" and (.conclusion | IN("success", "skipped", "neutral") | not)) then "red"
      elif all($r[]; .status == "completed") and
           all($need[]; . as $n | any($r[]; .name == $n and .conclusion == "success")) then "green"
      else "wait" end'
}

cmd_merge() {
  local version="$1" pr="$2" head="$3" i=0 runs state attempt
  is_version "$version" || die "'$version' is not vX.Y.Z"
  [[ $pr =~ ^[0-9]+$ && $head =~ ^[0-9a-f]{40}$ ]] || die "bad pull request '$pr' or commit '$head'"
  : "${GITHUB_REPOSITORY:?}" "${CHECKS_TOKEN:?}"
  while :; do
    state="wait"
    if runs="$(GH_TOKEN="$CHECKS_TOKEN" gh api --paginate "repos/$GITHUB_REPOSITORY/commits/$head/check-runs?per_page=100")"; then
      state="$(verdict <<< "$runs")" || die "cannot read the check runs of $head"
    fi
    case "$state" in
      green) break ;;
      red) die "a check failed on $head; pull request #$pr stays open" ;;
    esac
    i=$((i + 1))
    [ "$i" -lt "$POLLS" ] || die "CI did not finish on $head; pull request #$pr stays open"
    sleep 30
  done
  # GitHub may not know yet whether it can merge, so retry. No --auto: with no required
  # check it merges at once, whatever CI says.
  for attempt in 1 2 3 4 5; do
    if gh pr merge "$pr" --squash --match-head-commit "$head" --subject "$(title "$version") (#$pr)"; then
      return 0
    fi
    sleep $((attempt * 5))
  done
  die "could not merge pull request #$pr"
}

case "${1-}" in
  pin) cmd_pin ;;
  open) cmd_open "${2-}" ;;
  merge) cmd_merge "${2-}" "${3-}" "${4-}" ;;
  *) echo "usage: mtf-facts-pin-bump.sh pin | open VERSION | merge VERSION PR SHA" >&2; exit 2 ;;
esac
