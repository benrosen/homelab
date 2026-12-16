#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f shows/kubernetes.yaml
bash longhorn/set-replicas.sh shows 2