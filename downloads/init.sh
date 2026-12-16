#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f downloads/kubernetes.yaml
bash longhorn/set-replicas.sh downloads 1