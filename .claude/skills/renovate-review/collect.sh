#!/usr/bin/env bash
# Usage: collect.sh <since: YYYY-MM-DD or ISO timestamp>
# Prints one line per package: name, first old version -> last new version, state, PR numbers.
# REST only: Claude cloud sessions block GitHub's GraphQL API, which `gh pr` and `gh issue` use.
set -euo pipefail

since=${1:?usage: collect.sh <since>}
repo=barnes-c/homelab
prs=$(mktemp)
trap 'rm -f "$prs"' EXIT

page=1
while :; do
  batch=$(gh api "repos/$repo/pulls?state=all&sort=updated&direction=desc&per_page=100&page=$page")
  jq -c '.[]' <<<"$batch" >>"$prs"
  # Sorted by last update, so once a page reaches past $since every later page does too.
  [[ $(jq --arg since "$since" 'length == 100 and (last.updated_at >= $since)' <<<"$batch") == true ]] || break
  page=$((page + 1))
done

jq -rs --arg since "$since" '
  [ .[]
    | select(.user.login == "renovate[bot]")
    | select(.state == "open" or (.merged_at // "") >= $since)
    | . as $pr
    | (.body // "") | split("\n### Release Notes")[0] | split("\n")[]
    | select(test("^\\|.*`[^`]+` → `[^`]+`"))
    | {
        name: (capture("^\\| *\\[?(?<n>[^\\]| ]+)").n),
        versions: capture("`(?<old>[^`]+)` → `(?<new>[^`]+)`"),
        state: (if $pr.state == "open" then "open" else "merged" end),
        at: ($pr.merged_at // $pr.created_at),
        number: $pr.number
      }
  ]
  | group_by([.name, .state])[]
  | sort_by(.at)
  | "\(.[0].name)\t\(.[0].versions.old) -> \(.[-1].versions.new)\t\(.[0].state)\t\(map("#\(.number)") | unique | join(" "))"
' "$prs"
