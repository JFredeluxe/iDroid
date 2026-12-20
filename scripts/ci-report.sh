#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Writes the console output of a CI run and a short summary to the branch ci-results, so that a run
# on a fork can be read without the Actions page (.github/workflows/standard-mode.yml, job report).
# Run it in a checkout, with the jobs' results as JSON in NEEDS and their logs under logs/<artifact>/.
# Only console output goes there, never ikernel's own log: it names the guest's files.
set -eu

short="${GITHUB_SHA::7}"
slug="$(printf '%s' "$GITHUB_WORKFLOW" | tr 'A-Z ' 'a-z-' | tr -cd 'a-z0-9-')"
dir="$slug-$short"
out="$RUNNER_TEMP/out/$dir"
mkdir -p "$out"
{
  echo "# $GITHUB_WORKFLOW, run $GITHUB_RUN_ID, $GITHUB_SHA"
  echo
  echo "${NEEDS:-{\}}" | jq -r 'to_entries[] | "- \(.key): \(.value.result)"'
  echo
  echo "Run: $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
} > "$out/summary.md"
if [ -d logs ]; then
  find logs -name '*.log' | sort | while read -r f; do
    name="$(basename "$f")"
    tail -n 400 "$f" > "$out/$name"
    {
      echo; echo "## $name: first problems"
      grep -aEn 'error:|Error:|FAIL|FAILED|panic|undefined reference|cannot find symbol|Exception|ok:' "$f" | head -40 || true
    } >> "$out/summary.md"
  done
fi

git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
for attempt in 1 2 3 4; do
  if git ls-remote --exit-code --heads origin ci-results >/dev/null 2>&1; then
    git fetch -q --depth=1 origin ci-results
    git checkout -q -f -B ci-results FETCH_HEAD
  else
    git checkout -q --orphan ci-results
    git rm -rfq . || true
  fi
  mkdir -p runs
  rm -rf "runs/$dir"
  cp -r "$out" "runs/$dir"
  cp "$out/summary.md" latest.md
  cp "$out/summary.md" "latest-$slug.md"
  git add runs latest.md "latest-$slug.md"
  git commit -q -s -m "Results of $GITHUB_WORKFLOW at $short (run $GITHUB_RUN_ID)"
  if git push -q origin ci-results; then exit 0; fi
  echo "push refused (attempt $attempt), trying again"
  sleep $((attempt * 5))
done
exit 1
