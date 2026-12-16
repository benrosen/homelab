#!/usr/bin/env bash
set -euo pipefail

claim="${1:?PVC name required}"
count="${2:?Replica count required}"

sudo k3s kubectl wait \
    --for=jsonpath='{.status.phase}'=Bound \
    "pvc/$claim" \
    --timeout=300s

volume=$(sudo k3s kubectl get pvc "$claim" \
    -o jsonpath='{.spec.volumeName}')

echo "Setting $claim to $count replica(s)..."

sudo k3s kubectl -n longhorn-system patch \
    volumes.longhorn.io "$volume" \
    --type=merge \
    -p "{\"spec\":{\"numberOfReplicas\":$count}}"