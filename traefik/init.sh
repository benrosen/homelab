#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

echo "Configuring Traefik..."

sudo k3s kubectl apply -f kubernetes.yaml

echo "Traefik configuration submitted."