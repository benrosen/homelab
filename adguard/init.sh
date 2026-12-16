#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

sudo kubectl apply -f kubernetes.yaml

sudo kubectl rollout status statefulset/adguard \
    --timeout=300s

bash ../longhorn/set-replicas.sh adguard-config 2