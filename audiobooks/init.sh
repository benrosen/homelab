#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f audiobooks/kubernetes.yaml
bash longhorn/set-replicas.sh audiobooks 2