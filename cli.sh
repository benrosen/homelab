#!/usr/bin/env bash

set -euo pipefail

NETWORK_PREFIX="${NETWORK_PREFIX:-192.168.1}"
SSH_USER="${SSH_USER:-$(id -un)}"

is_server() {
    systemctl cat k3s.service >/dev/null 2>&1
}

require_server() {
    if ! is_server; then
        echo "This command requires a control-plane node." >&2
        exit 1
    fi
}

k() {
    require_server
    sudo k3s kubectl "$@"
}

nodes() {
    k get nodes -o wide "$@"
}

pods() {
    k get pods -A -o wide "$@"
}

volumes() {
    k -n longhorn-system get volumes \
        -o custom-columns='PVC:.status.kubernetesStatus.pvcName,STATE:.status.state,HEALTH:.status.robustness,REPLICAS:.spec.numberOfReplicas' \
        "$@"
}

replicas() {
    k -n longhorn-system get replicas \
        -o custom-columns='VOLUME:.spec.volumeName,NODE:.spec.nodeID,STATE:.status.currentState' \
        "$@"
}

disks() {
    k -n longhorn-system get nodes.longhorn.io -o yaml "$@"
}

settings() {
    k -n longhorn-system get settings "$@"
}

events() {
    k get events -A --sort-by=.lastTimestamp "$@"
}

fetch_metrics() {
    curl -fsS \
        --noproxy '*' \
        --connect-timeout 1 \
        --max-time 3 \
        "http://${1}:9100/metrics"
}

scan_nodes() {
    local i ip metrics node

    for i in {100..199}; do
        (
            ip="${NETWORK_PREFIX}.${i}"

            if metrics=$(fetch_metrics "$ip" 2>/dev/null); then
                node=$(awk -F'nodename="' \
                    '/^node_uname_info\{/ && NF > 1 {
                        split($2, a, "\"")
                        print a[1]
                        exit
                    }' <<< "$metrics")

                if [[ -n "$node" ]]; then
                    printf '%s\t%s\tOnline\n' "$ip" "$node"
                else
                    printf '%s\t-\tUnknown\n' "$ip"
                fi
            else
                printf '%s\t-\tNo response\n' "$ip"
            fi
        ) &
    done

    wait
}

discover() {
    printf '%-16s %-20s %s\n' "IP" "NODE" "STATUS"

    scan_nodes | sort -V | \
        awk -F '\t' '{
            printf "%-16s %-20s %s\n", $1, $2, $3
        }'
}

pressure() {
    local ip node status

    while IFS=$'\t' read -r ip node status; do
        [[ "$status" == "Online" ]] || continue

        echo "=== $node ($ip) ==="

        fetch_metrics "$ip" |
            grep -E '^(node_pressure_io_|node_memory_MemAvailable_bytes|node_memory_MemTotal_bytes|node_filesystem_avail_bytes\{.*mountpoint="/"|node_filesystem_size_bytes\{.*mountpoint="/")' \
            || echo "Unable to retrieve metrics"

        echo
    done < <(scan_nodes | sort -V)
}

health() {
    require_server

    echo "=== NODES ==="
    nodes

    echo
    echo "=== VOLUMES ==="
    volumes

    echo
    echo "=== PODS ==="
    pods
}

check_health() {
    echo "Checking Kubernetes nodes..."

    k wait \
        --for=condition=Ready \
        nodes --all \
        --timeout=300s

    echo "Checking Longhorn volumes..."

    local unhealthy

    unhealthy=$(k -n longhorn-system get volumes \
        --no-headers \
        -o custom-columns='NAME:.metadata.name,STATE:.status.state,HEALTH:.status.robustness' |
        awk '
            $3 != "healthy" &&
            !($2 == "detached" && $3 == "unknown") {
                print
            }
        ')

    if [[ -n "$unhealthy" ]]; then
        echo "Unhealthy Longhorn volumes:" >&2
        echo "$unhealthy" >&2
        echo "Upgrade aborted." >&2
        return 1
    fi
}

upgrade() {
    require_server

    sudo -v

    cd "$(dirname "$(realpath "$0")")"

    local local_node
    local node ip
    local inventory
    local revision

    local_node=$(hostname -s)

    check_health

    echo
    echo "=== DISCOVERING WORKERS ==="

    inventory=$(k get nodes --no-headers \
        -o custom-columns='NAME:.metadata.name,IP:.status.addresses[?(@.type=="InternalIP")].address')

    local -a worker_names=()
    local -a worker_ips=()

    while read -r node ip; do
        ip="${ip%%,*}"
        
        [[ -n "$node" ]] || continue
        [[ "$node" != "$local_node" ]] || continue

        if [[ -z "$ip" || "$ip" == "<none>" ]]; then
            echo "No internal IP for $node." >&2
            return 1
        fi

        if ! fetch_metrics "$ip" >/dev/null 2>&1; then
            echo "Node exporter unreachable on $node ($ip)." >&2
            return 1
        fi

        worker_names+=("$node")
        worker_ips+=("$ip")

        echo "$node ($ip)"
    done <<< "$inventory"

    echo
    echo "=== UPDATING REPOSITORY ==="

    git pull --ff-only

    revision=$(git rev-parse HEAD)

    echo "Target revision: $revision"

    local i

    for i in "${!worker_names[@]}"; do
        node="${worker_names[$i]}"
        ip="${worker_ips[$i]}"

        echo
        echo "=== UPGRADING $node ($ip) ==="

        ssh -t \
            -o ConnectTimeout=10 \
            "${SSH_USER}@${ip}" \
            "cd ~/homelab &&
             git pull --ff-only &&
             test \"\$(git rev-parse HEAD)\" = '$revision' &&
             bash init.sh"

        echo
        echo "=== VERIFYING $node ==="

        check_health
    done

    echo
    echo "=== UPGRADING $local_node ==="

    bash init.sh

    echo
    echo "=== FINAL HEALTH CHECK ==="

    check_health
    health

    echo
    echo "Cluster upgrade complete."
}

usage() {
    cat <<'EOF'
Usage: homelab <command> [args]

Commands:
    upgrade     Upgrade all cluster nodes
    discover    Discover physical nodes
    pressure    Physical node resource metrics
    nodes       Kubernetes nodes
    pods        Kubernetes pods
    volumes     Longhorn volume health
    replicas    Longhorn replica placement
    disks       Longhorn disk information
    settings    Longhorn settings
    events      Kubernetes events
    health      Combined cluster health
    kubectl     Raw kubectl passthrough
    help        Show this message
EOF
}

command="${1:-help}"

if (( $# > 0 )); then
    shift
fi

case "$command" in
    upgrade)  upgrade ;;
    discover) discover ;;
    pressure) pressure ;;
    nodes)    nodes "$@" ;;
    pods)     pods "$@" ;;
    volumes)  volumes "$@" ;;
    replicas) replicas "$@" ;;
    disks)    disks "$@" ;;
    settings) settings "$@" ;;
    events)   events "$@" ;;
    health)   health ;;
    kubectl)  k "$@" ;;
    help|-h|--help) usage ;;
    *)
        echo "Unknown command: $command" >&2
        usage
        exit 1
        ;;
esac