#!/usr/bin/env bash
set -euo pipefail

sudo k3s kubectl apply -f audiobooks/kubernetes.yaml