
#!/usr/bin/env bash

set -euo pipefail

NETWORK_PREFIX="${NETWORK_PREFIX:-192.168.1}"
SSH_USER="${SSH_USER:-$(id -un)}"
HEALTH_INTERVAL="${HEALTH_INTERVAL:-5}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-300}"
API_TIMEOUT="${API_TIMEOUT:-10s}"
EXPECTED_NODES="${EXPECTED_NODES:-mini-0 mini-1 mini-2}"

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
    if is_server; then
        sudo k3s kubectl "$@"
    elif command -v kubectl >/dev/null 2>&1; then
        kubectl "$@"
    else
        echo "No Kubernetes client available." >&2
        return 2
    fi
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

# Health checks

health_k() {
    k --request-timeout="$API_TIMEOUT" "$@"
}

health_snapshot() (
    local tmp

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    echo "=== CLUSTER HEALTH ==="
    date '+%Y-%m-%d %H:%M:%S'
    echo

    if ! health_k get --raw='/readyz' >/dev/null 2>&1; then
        echo "[FAIL] Kubernetes API unavailable or not ready"
        echo
        echo "RESULT: CRITICAL"
        return 2
    fi

    echo "[ OK ] Kubernetes API ready"

    if ! health_k get nodes -o json > "$tmp/nodes.json" ||
       ! health_k get pods -A -o json > "$tmp/pods.json" ||
       ! health_k get pvc -A -o json > "$tmp/pvcs.json" ||
       ! health_k get deployments,statefulsets,daemonsets -A \
            -o json > "$tmp/workloads.json" ||
       ! health_k -n longhorn-system get volumes \
            -o json > "$tmp/volumes.json"; then

        echo "[FAIL] Unable to retrieve cluster state"
        echo
        echo "RESULT: UNVERIFIABLE"
        return 2
    fi

    python3 - "$tmp" "$EXPECTED_NODES" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
expected_nodes = set(sys.argv[2].split())
severity = 0


def load(name):
    return json.loads(
        (root / f"{name}.json").read_text()
    )["items"]


def ok(message):
    print(f"[ OK ] {message}")


def warn(message):
    global severity
    severity = max(severity, 1)
    print(f"[WARN] {message}")


def fail(message):
    global severity
    severity = 2
    print(f"[FAIL] {message}")


def name(obj):
    meta = obj["metadata"]
    namespace = meta.get("namespace")
    return (
        f"{namespace}/{meta['name']}"
        if namespace else meta["name"]
    )


def condition(obj, key):
    return next(
        (
            c.get("status")
            for c in obj.get("status", {}).get("conditions", [])
            if c.get("type") == key
        ),
        "Unknown",
    )


print("\n=== NODES ===")

nodes = load("nodes")
actual_nodes = {n["metadata"]["name"] for n in nodes}

for missing in sorted(expected_nodes - actual_nodes):
    fail(f"{missing}: missing from cluster")

if not nodes:
    fail("No Kubernetes nodes found")

for node in nodes:
    node_name = name(node)

    if condition(node, "Ready") == "True":
        ok(f"{node_name}: Ready")
    else:
        fail(f"{node_name}: NotReady")

    if node.get("spec", {}).get("unschedulable"):
        warn(f"{node_name}: cordoned")

    for key in ("MemoryPressure", "DiskPressure", "PIDPressure"):
        value = condition(node, key)

        if value == "True":
            fail(f"{node_name}: {key}")
        elif value == "Unknown":
            warn(f"{node_name}: {key} unknown")


print("\n=== LONGHORN ===")

volumes = load("volumes")
healthy_volumes = 0

if not volumes:
    warn("No Longhorn volumes found")

for volume in volumes:
    status = volume.get("status", {})
    pvc = (
        status.get("kubernetesStatus", {}).get("pvcName")
        or name(volume)
    )

    state = status.get("state", "unknown")
    robustness = status.get("robustness", "unknown")
    description = f"{pvc}: {state}, {robustness}"

    if robustness == "faulted":
        fail(description)
    elif state == "attached" and robustness == "healthy":
        healthy_volumes += 1
    elif state == "detached" and robustness in ("unknown", "healthy"):
        healthy_volumes += 1
    else:
        warn(description)

ok(f"{healthy_volumes}/{len(volumes)} volumes in acceptable state")


print("\n=== PERSISTENT STORAGE ===")

pvcs = load("pvcs")
bound = 0

for pvc in pvcs:
    phase = pvc.get("status", {}).get("phase", "Unknown")

    if phase == "Bound":
        bound += 1
    elif phase == "Lost":
        fail(f"{name(pvc)}: {phase}")
    else:
        warn(f"{name(pvc)}: {phase}")

ok(f"{bound}/{len(pvcs)} PVCs bound")


print("\n=== WORKLOADS ===")

workloads = load("workloads")
ready_workloads = 0

for workload in workloads:
    kind = workload["kind"]
    spec = workload.get("spec", {})
    status = workload.get("status", {})

    if kind == "DaemonSet":
        desired = status.get("desiredNumberScheduled", 0)
        ready = status.get("numberReady", 0)
        updated = status.get("updatedNumberScheduled", 0)
    else:
        desired = spec.get("replicas", 1)
        ready = status.get("readyReplicas", 0)
        updated = status.get("updatedReplicas", 0)

    generation = workload["metadata"].get("generation", 0)
    observed = status.get("observedGeneration", 0)

    description = (
        f"{kind} {name(workload)}: "
        f"{ready}/{desired} ready"
    )

    if observed < generation:
        warn(f"{description}; reconciliation pending")
    elif ready < desired:
        warn(description)
    elif updated < desired:
        warn(f"{description}; rollout incomplete")
    else:
        ready_workloads += 1

ok(f"{ready_workloads}/{len(workloads)} workloads ready")


print("\n=== PODS ===")

pods = load("pods")
ready_pods = 0
completed_pods = 0

critical_reasons = {
    "CrashLoopBackOff",
    "ImagePullBackOff",
    "ErrImagePull",
    "CreateContainerConfigError",
    "CreateContainerError",
    "RunContainerError",
}

for pod in pods:
    status = pod.get("status", {})
    phase = status.get("phase", "Unknown")

    if phase == "Succeeded":
        completed_pods += 1
        continue

    if pod["metadata"].get("deletionTimestamp"):
        warn(f"{name(pod)}: terminating")
        continue

    containers = (
        status.get("initContainerStatuses", [])
        + status.get("containerStatuses", [])
    )

    reasons = {
        c.get("state", {}).get("waiting", {}).get("reason")
        for c in containers
    } - {None}

    critical = reasons & critical_reasons

    if critical:
        fail(f"{name(pod)}: {', '.join(sorted(critical))}")
    elif phase in ("Failed", "Unknown"):
        fail(f"{name(pod)}: {phase}")
    elif phase == "Running" and condition(pod, "Ready") == "True":
        ready_pods += 1
    else:
        warn(f"{name(pod)}: {phase}, not ready")

ok(f"{ready_pods} ready, {completed_pods} completed, {len(pods)} total")

print()

if severity == 0:
    print("RESULT: HEALTHY")
elif severity == 1:
    print("RESULT: DEGRADED")
else:
    print("RESULT: CRITICAL")

sys.exit(severity)
PY
)

health() {
    local watch=false
    local verbose=false
    local result=0

    while (( $# > 0 )); do
        case "$1" in
            --watch|-w)   watch=true ;;
            --verbose|-v) verbose=true ;;
            *)
                echo "Unknown health option: $1" >&2
                return 2
                ;;
        esac
        shift
    done

    if ! command -v python3 >/dev/null 2>&1; then
        echo "Health checks require python3." >&2
        return 2
    fi

    if is_server; then
        sudo -v || return 2
    fi

    while true; do
        if [[ "$watch" == true && -t 1 ]]; then
            printf '\033[2J\033[H'
        fi

        result=0
        health_snapshot || result=$?

        if [[ "$verbose" == true ]]; then
            echo
            echo "=== NODE DETAILS ==="
            nodes --request-timeout="$API_TIMEOUT" || true

            echo
            echo "=== VOLUME DETAILS ==="
            volumes --request-timeout="$API_TIMEOUT" || true

            echo
            echo "=== REPLICA DETAILS ==="
            replicas --request-timeout="$API_TIMEOUT" || true

            echo
            echo "=== PVC DETAILS ==="
            health_k get pvc -A || true

            echo
            echo "=== POD DETAILS ==="
            pods --request-timeout="$API_TIMEOUT" || true
        fi

        if [[ "$watch" == false ]]; then
            return "$result"
        fi

        echo
        echo "Refreshing in ${HEALTH_INTERVAL}s. Ctrl-C to stop."
        sleep "$HEALTH_INTERVAL"
    done
}

check_health() {
    local deadline=$((SECONDS + HEALTH_TIMEOUT))

    while true; do
        if health_snapshot; then
            return 0
        fi

        if (( SECONDS >= deadline )); then
            echo "Cluster did not become healthy within ${HEALTH_TIMEOUT}s." >&2
            return 1
        fi

        echo
        echo "Waiting for cluster recovery..."
        sleep "$HEALTH_INTERVAL"
    done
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
    upgrade          Upgrade all cluster nodes
    discover         Discover physical nodes
    pressure         Physical node resource metrics
    nodes            Kubernetes nodes
    pods             Kubernetes pods
    volumes          Longhorn volume health
    replicas         Longhorn replica placement
    disks            Longhorn disk information
    settings         Longhorn settings
    events           Kubernetes events
    health           Evaluate cluster health
    health --watch   Continuously monitor cluster health
    health --verbose Include detailed resource listings
    kubectl          Raw kubectl passthrough
    help             Show this message

Health exit codes:
    0  Healthy
    1  Degraded
    2  Critical or unverifiable

Environment variables:
    NETWORK_PREFIX    Default: 192.168.1
    SSH_USER          Default: current user
    HEALTH_INTERVAL   Default: 5 seconds
    HEALTH_TIMEOUT    Default: 300 seconds
    API_TIMEOUT       Default: 10s
    EXPECTED_NODES    Default: mini-0 mini-1 mini-2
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
    health)   health "$@" ;;
    kubectl)  k "$@" ;;
    help|-h|--help) usage ;;
    *)
        echo "Unknown command: $command" >&2
        usage
        exit 1
        ;;
esac
