#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

sudo k3s kubectl apply -k .

sudo k3s kubectl rollout status daemonset/alloy-node \
    --timeout=300s

sudo k3s kubectl rollout status deployment/alloy-cluster \
    --timeout=300s

# Remove legacy Alloy resources after replacement
# workloads are ready.

sudo k3s kubectl delete deployment alloy \
    --ignore-not-found

sudo k3s kubectl delete daemonset alloy-host \
    --ignore-not-found

sudo k3s kubectl delete clusterrolebinding alloy \
    --ignore-not-found

sudo k3s kubectl delete clusterrole alloy \
    --ignore-not-found

sudo k3s kubectl delete serviceaccount alloy \
    --ignore-not-found