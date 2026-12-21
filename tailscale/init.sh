#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

sudo kubectl apply -f kubernetes.yaml

sudo kubectl -n tailscale rollout status \
    deployment/operator --timeout=300s

sudo kubectl apply -f connector.yaml