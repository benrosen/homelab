#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

sudo k3s kubectl apply -k .

sudo k3s kubectl rollout status deployment/downloader \
    --timeout=300s