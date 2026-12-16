#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f books/kubernetes.yaml
bash longhorn/set-replicas.sh books 2