#!/bin/bash
# Follows a run of this repository's workflow to its end, then prints what
# matters: the check job's decision, the updater tests, the image checks, the
# content fingerprint and the annotations, and then the release, or the failed
# steps with the end of their log. Needs an authenticated gh.
#
#   scripts/watch-run.sh <run id>      (the id is in the URL gh workflow run prints)
set -u
id=${1:?usage: watch-run.sh <run id>}
cd "$(dirname "$0")/.." || exit 1
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner) || exit 1
deadline=$(( $(date +%s) + 12 * 3600 ))

while [ "$(gh run view "$id" --json status --jq .status 2>/dev/null)" != completed ]; do
	[ "$(date +%s)" -lt "$deadline" ] || { echo "=== run $id not finished after 12 h ==="; exit 1; }
	sleep 180
done

read -r concl event sha < <(gh run view "$id" --json conclusion,event,headSha \
	--jq '"\(.conclusion) \(.event) \(.headSha[0:7])"')
echo "=== run $id ($event, $sha): $concl ==="

# gh prints "job<TAB>step<TAB>time text"; keep "step<TAB>text".
lines=$(gh run view "$id" --log 2>/dev/null |
	awk -F'\t' '{ t = $3; sub(/^[^ ]+ /, "", t); print $2 "\t" t }')

echo "--- check decision ---"
printf '%s\n' "$lines" | awk -F'\t' '$2 ~ /-> build=/ && $2 !~ /echo / { print $2 }' | head -2
# gh names every step "UNKNOWN STEP" in these logs, so the updater tests are
# told apart by their summary line, which ends them: every ok/FAIL before it
# is theirs, every one after it is an image check.
end=$(printf '%s\n' "$lines" | awk -F'\t' '$2 ~ /^---- [0-9]+ passed, [0-9]+ failed/ { print NR; exit }')
echo "--- updater tests ---"
if [ -n "$end" ]; then
	printf '%s\n' "$lines" | awk -F'\t' -v end="$end" 'NR <= end && $2 ~ /^(FAIL |---- )/ { print $2 }'
else
	echo "no summary line: the test step did not run or did not finish"
fi
echo "--- image checks ---"
printf '%s\n' "$lines" | awk -F'\t' -v end="${end:-0}" 'NR > end && $2 ~ /^(ok   |FAIL )/ { print $2 }'
echo "--- fingerprint ---"
printf '%s\n' "$lines" |
	awk -F'\t' '$2 ~ /^(packages|luci|panel-luci|base-files|overlay|kernel|dtb|id) / { print $2 }' | head -8
echo "--- annotations ---"
for j in $(gh run view "$id" --json jobs --jq '.jobs[].databaseId'); do
	gh api "repos/$repo/check-runs/$j/annotations" \
		--jq '.[] | "[\(.annotation_level)] \(.title // ""): \(.message[0:200])"' 2>/dev/null
done

if [ "$concl" = success ]; then
	echo "--- release ---"
	tag=$(gh release list --limit 1 --json tagName --jq '.[0].tagName')
	echo "$tag"
	gh release view "$tag" --json assets --jq '[.assets[].name] | join(" ")'
else
	echo "--- failed steps ---"
	gh run view "$id" --json jobs --jq '.jobs[].steps[] | select(.conclusion == "failure") | .name'
	gh run view "$id" --log-failed 2>/dev/null |
		awk -F'\t' '{ t = $3; sub(/^[^ ]+ /, "", t); if (t !~ /^[[:space:]]*$/) print t }' | tail -40
fi
