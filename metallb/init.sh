#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

echo "Initializing MetalLB..."

sudo k3s kubectl apply -f kubernetes.yaml

sudo k3s kubectl wait \
    --for=condition=Established \
    crd/ipaddresspools.metallb.io \
    crd/l2advertisements.metallb.io \
    --timeout=180s

sudo k3s kubectl rollout status \
    deployment/controller \
    -n metallb-system \
    --timeout=300s

sudo k3s kubectl rollout status \
    daemonset/speaker \
    -n metallb-system \
    --timeout=300s

sudo k3s kubectl apply -f config.yaml

echo "MetalLB initialization complete."