#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f music/kubernetes.yaml
bash longhorn/set-replicas.sh music 2