#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

sudo k3s kubectl apply -f kubernetes.yaml

sudo k3s kubectl rollout status \
    deployment/adminer \
    --timeout=180s