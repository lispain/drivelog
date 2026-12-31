set -euo pipefail
channel=$1
[[ $channel == main || $channel == test ]]
repo="repos/lispain/drivelog"
branch="source-$channel"
file="$repo/contents/source.json"
args=()
if gh api "$file?ref=$branch" > previous.json 2>/dev/null; then
  args=(-f "sha=$(jq -r .sha previous.json)")
  jq -r .content previous.json | base64 -d > old.json
else
  echo '{}' > old.json
fi
# Only use trusted branch builds, never PR artifacts.
gh api "$repo/actions/workflows/build-ipa.yml/runs?branch=$channel&status=success&per_page=30" |
  jq -e --arg c "$channel" '[.workflow_runs[] | select(.head_branch==$c and .head_repository.full_name=="lispain/drivelog" and (.event=="push" or .event=="workflow_dispatch"))] | max_by(.run_number)' > run.json
id=$(jq -r .id run.json)
sha=$(jq -r .head_sha run.json)
tag="store-$channel-$id"
ipa=DriveLog-unsigned.ipa
if jq -e --arg tag "/$tag/" '.apps[0].versions[0].downloadURL // "" | contains($tag)' old.json >/dev/null; then
  cp old.json source.json
else
  gh run download "$id" -n DriveLog-unsigned-ipa
  # Read notes from the immutable source commit that produced this IPA.
  # A failed metadata request must not prevent publishing a verified IPA.
  if ! gh api "$repo/commits/$sha" > build-commit.json; then
    echo '{}' > build-commit.json
  fi
  echo '{}' > compare.json
  previous_sha=$(jq -r '.apps[0].iconURL // "" | split("/") | .[5] // ""' old.json)
  if [[ $previous_sha =~ ^[0-9a-f]{40}$ && $previous_sha != "$sha" ]]; then
    if ! gh api "$repo/compare/$previous_sha...$sha" > compare.json; then
      echo '{}' > compare.json
    fi
  fi
  python3 scripts/store_source.py "$channel" "$sha" "$tag" "$ipa" \
    --commit-json build-commit.json --compare-json compare.json --previous-source old.json > source.json
  flags=(--latest=false)
  if [[ $channel == test ]]; then flags+=(--prerelease); fi
  if ! gh release view "$tag" >/dev/null 2>&1; then
    gh release create "$tag" "$ipa" --target "$sha" "${flags[@]}" --title "DriveLog $channel $(jq -r '.apps[0].versions[0].version' source.json)" --notes "Unsigned IPA · $sha"
  fi
fi
if [[ $channel == main ]]; then
  gh api repos/lispain/waypoint/releases/latest > waypoint.json
  tag=$(jq -r .tag_name waypoint.json)
  url=$(jq -er '.assets[]|select(.name=="Waypoint-unsigned.ipa").browser_download_url' waypoint.json)
  if [[ $(jq -r '.apps[1].versions[0].downloadURL' old.json) == "$url" ]]; then
    cp old.json wp.json
    jq '.apps=[.apps[1]]' wp.json > waypoint-app.json
  else
    gh release download "$tag" -R lispain/waypoint -p Waypoint-unsigned.ipa
    python3 scripts/store_source.py waypoint "$tag" "$tag" Waypoint-unsigned.ipa > waypoint-app.json
  fi
  jq --slurpfile wp waypoint-app.json '.apps[1]=$wp[0].apps[0]' source.json > merged.json
  mv merged.json source.json
fi
if diff -q <(jq -S . old.json) <(jq -S . source.json); then exit 0; fi
if ! gh api "$repo/git/ref/heads/$branch" --silent 2>/dev/null; then
  gh api "$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$sha" --silent
fi
gh api -X PUT "$file" -f branch="$branch" -f message="Update $channel source" -f content="$(base64 -w0 source.json)" "${args[@]}" --silent
