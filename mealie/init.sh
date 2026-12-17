#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")"

echo "Initializing Mealie..."

sudo k3s kubectl rollout status \
    statefulset/postgres \
    --timeout=300s

if [[ -z "$(sudo k3s kubectl get secret mealie --ignore-not-found -o name)" ]]; then
    PASSWORD="$(openssl rand -hex 32)"

    sudo k3s kubectl create secret generic mealie \
        --from-literal=password="$PASSWORD"

    unset PASSWORD
fi

PASSWORD="$(sudo k3s kubectl get secret mealie \
    -o jsonpath='{.data.password}' | base64 -d)"

echo "Initializing Mealie database..."

sudo k3s kubectl exec -i postgres-0 -- \
    psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 <<EOF
SELECT format(
    'CREATE ROLE mealie LOGIN PASSWORD %L',
    '$PASSWORD'
)
WHERE NOT EXISTS (
    SELECT FROM pg_roles WHERE rolname = 'mealie'
)
\gexec

SELECT 'CREATE DATABASE mealie OWNER mealie'
WHERE NOT EXISTS (
    SELECT FROM pg_database WHERE datname = 'mealie'
)
\gexec
EOF

unset PASSWORD

sudo k3s kubectl apply -f kubernetes.yaml

sudo k3s kubectl rollout status \
    deployment/mealie \
    --timeout=300s

bash ../longhorn/set-replicas.sh mealie-data 2