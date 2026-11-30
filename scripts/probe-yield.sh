#!/usr/bin/env bash
# Probe only (not for merge): how many jobs main's App and Real unfold push runs have waiting for a Mac. Prints the count.
set -u
queued=0
for wf in app.yml real-unfold.yml; do
  for id in $(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/$wf/runs?branch=main&event=push&per_page=20" \
      --jq '.workflow_runs[] | select(.status != "completed") | .id' 2>/dev/null); do
    n=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$id/jobs?filter=latest&per_page=100" --paginate \
      --jq '[.jobs[] | select(.status == "queued" or .status == "waiting" or .status == "pending")] | length' 2>/dev/null | paste -sd+ - | bc)
    queued=$((queued + ${n:-0}))
  done
done
echo "$queued"
