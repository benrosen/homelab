#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

sudo k3s kubectl apply -k .

sudo k3s kubectl rollout status deployment/prometheus \
    --timeout=300s

bash ../longhorn/set-replicas.sh prometheus-data 2