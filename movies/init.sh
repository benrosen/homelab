#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f movies/kubernetes.yaml
bash longhorn/set-replicas.sh movies 2