#!/usr/bin/env bash
set -euo pipefail

: "${KUBECONFIG:?Point KUBECONFIG at a disposable test API server with the Agent and Workflow CRDs installed}"
workflow=examples/coordinated-review.yaml
kubectl create --dry-run=server -f "$workflow"
kubectl create --dry-run=server -f examples/first-review.yaml
for patch in \
  '{"spec":{"agent":"implicit"}}' \
  '{"spec":{"github":{"on":{"pullRequest":{"actions":["opened"]}}}}}' \
  '{"spec":{"github":{"repository":"example/*"}}}' \
  '{"spec":{"github":{"review":null}}}'; do
  candidate=$(kubectl patch --local --type=merge -f "$workflow" -p "$patch" -o json)
  if output=$(kubectl create --dry-run=server -f - <<<"$candidate" 2>&1); then
    echo "Unexpectedly accepted $patch" >&2
    exit 1
  fi
  grep -q 'is invalid' <<<"$output" || { echo "$output" >&2; exit 1; }
done
