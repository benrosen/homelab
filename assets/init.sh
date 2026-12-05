#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

sudo kubectl create configmap assets-content \
    --from-file=index.html \
    --from-file=theme.css \
    --dry-run=client \
    -o yaml | sudo kubectl apply -f -

sudo kubectl apply -f kubernetes.yaml

sudo kubectl rollout status deployment/assets