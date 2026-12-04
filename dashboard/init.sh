#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

sudo kubectl create configmap dashboard-content \
    --from-file=index.html \
    --dry-run=client -o yaml |
    sudo kubectl apply -f -

sudo kubectl apply -f kubernetes.yaml

sudo kubectl rollout status deployment/dashboard \
    --timeout=120s