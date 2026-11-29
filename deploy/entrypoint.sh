#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

if [[ "$(id -u)" -eq 0 ]]; then
    mkdir -p /data
    chown -R whatsapp:whatsapp /data
    find /data -xdev -type d -exec chmod 0700 {} +
    find /data -xdev -type f -exec chmod 0600 {} +
    exec gosu whatsapp "$0" "$@"
fi

bridge_pid=""
mcp_pid=""
tunnel_pid=""
tailscaled_pid=""
tailscaled_log="/tmp/tailscaled.log"
backup_ready_file=""

shutdown() {
    local status="${1:-0}"
    local pid
    trap - INT TERM EXIT
    for pid in "$tunnel_pid" "$mcp_pid" "$bridge_pid" "$tailscaled_pid"; do
        if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
            kill -TERM "$pid" 2>/dev/null || true
        fi
    done
    for pid in "$tunnel_pid" "$mcp_pid" "$bridge_pid" "$tailscaled_pid"; do
        [[ -z "$pid" ]] || wait "$pid" 2>/dev/null || true
    done
    [[ -z "$backup_ready_file" ]] || rm -f -- "$backup_ready_file"
    exit "$status"
}

trap 'shutdown 143' INT TERM

if [[ "${WHATSAPP_MIGRATION_MODE:-false}" == "true" ]]; then
    echo "Migration mode is active; the worker is idle and /data is available for file transfer"
    exec sleep infinity
fi

tunnel_enabled="$(/app/whatsapp-mcp-server/.venv/bin/python /app/whatsapp-mcp-server/access_control.py --print-tunnel-enabled)"
if [[ "$tunnel_enabled" == "true" ]]; then
    if [[ -z "${CONTROL_PLANE_API_KEY:-}" ]]; then
        echo "CONTROL_PLANE_API_KEY is required" >&2
        exit 1
    fi

    CONTROL_PLANE_TUNNEL_ID="${CONTROL_PLANE_TUNNEL_ID:-${OPENAI_TUNNEL_ID:-}}"
    if [[ -z "$CONTROL_PLANE_TUNNEL_ID" ]]; then
        echo "OPENAI_TUNNEL_ID or CONTROL_PLANE_TUNNEL_ID is required" >&2
        exit 1
    fi
    export CONTROL_PLANE_TUNNEL_ID
fi

echo "Verifying private SQLite backups before starting the WhatsApp bridge"
backup_ready_file="$(mktemp /tmp/whatsapp-backup-ready.XXXXXX)"
backup_args=(--store-dir "${WHATSAPP_STORE_DIR:-/data}" --ready-file "$backup_ready_file")
if [[ "${WHATSAPP_ALLOW_FRESH_STORE:-false}" != "true" ]]; then
    backup_args+=(--require-existing-databases)
fi
/app/whatsapp-mcp-server/.venv/bin/python /app/bin/backup_store.py "${backup_args[@]}" \
    --bridge /app/bin/whatsapp-bridge &
bridge_pid=$!

backup_timeout="${WHATSAPP_BACKUP_START_TIMEOUT:-1500}"
backup_deadline=$((SECONDS + backup_timeout))
until [[ "$(cat "$backup_ready_file")" == "verified" ]]; do
    if ! kill -0 "$bridge_pid" 2>/dev/null; then
        wait "$bridge_pid" || true
        echo "SQLite backup gate failed; the bridge was not started" >&2
        shutdown 1
    fi
    if (( SECONDS >= backup_deadline )); then
        echo "SQLite backup gate exceeded its startup budget; operator review is required" >&2
        shutdown 1
    fi
    sleep 1
done
rm -f -- "$backup_ready_file"
backup_ready_file=""

bridge_url="${WHATSAPP_API_BASE_URL%/}/health"
start_timeout="${WHATSAPP_BRIDGE_START_TIMEOUT:-300}"
deadline=$((SECONDS + start_timeout))

until curl --fail --silent --max-time 2 "$bridge_url" >/dev/null; do
    if ! kill -0 "$bridge_pid" 2>/dev/null; then
        wait "$bridge_pid" || true
        echo "WhatsApp bridge exited before its API became ready" >&2
        exit 1
    fi
    if (( SECONDS >= deadline )); then
        echo "WhatsApp bridge API did not become ready within ${start_timeout}s" >&2
        shutdown 1
    fi
    sleep 1
done

echo "WhatsApp bridge API is ready; starting local Streamable HTTP MCP server"
export WHATSAPP_MCP_TRANSPORT="${WHATSAPP_MCP_TRANSPORT:-streamable-http}"
export WHATSAPP_MCP_HOST="${WHATSAPP_MCP_HOST:-127.0.0.1}"
export WHATSAPP_MCP_PORT="${WHATSAPP_MCP_PORT:-8000}"
TS_HOSTNAME="${TS_HOSTNAME:-whatsapp-mcp}"
TS_TAILNET="${TS_TAILNET:-example.ts.net}"
if [[ -z "${WHATSAPP_MCP_ALLOWED_HOSTS:-}" ]]; then
    export WHATSAPP_MCP_ALLOWED_HOSTS="${TS_HOSTNAME}.${TS_TAILNET},${TS_HOSTNAME}.${TS_TAILNET}:*"
fi
/app/whatsapp-mcp-server/.venv/bin/python /app/whatsapp-mcp-server/main.py &
mcp_pid=$!

mcp_url="http://127.0.0.1:${WHATSAPP_MCP_PORT}/mcp"
mcp_health_url="http://127.0.0.1:${WHATSAPP_MCP_PORT}/healthz"
mcp_start_timeout="${WHATSAPP_MCP_START_TIMEOUT:-60}"
mcp_deadline=$((SECONDS + mcp_start_timeout))

until curl --fail --silent --output /dev/null --max-time 2 "$mcp_health_url"; do
    if ! kill -0 "$mcp_pid" 2>/dev/null; then
        wait "$mcp_pid" || true
        echo "WhatsApp MCP server exited before becoming ready" >&2
        shutdown 1
    fi
    if (( SECONDS >= mcp_deadline )); then
        echo "WhatsApp MCP server did not become ready within ${mcp_start_timeout}s" >&2
        shutdown 1
    fi
    sleep 1
done

if [[ -n "${TS_AUTHKEY:-}" || -s "/data/tailscale/tailscaled.state" ]]; then
    echo "Starting Tailscale userspace node for tailnet-only MCP access"
    mkdir -p /data/tailscale
    chmod 0700 /data/tailscale
    tailscaled \
        --tun=userspace-networking \
        --statedir=/data/tailscale \
        --socket=/tmp/tailscaled.sock \
        --port=41641 \
        >"$tailscaled_log" 2>&1 &
    tailscaled_pid=$!
    for _ in $(seq 1 30); do
        if [[ -S /tmp/tailscaled.sock ]]; then
            break
        fi
        sleep 0.2
    done
    ts_state=""
    ts_has_requested_tags="false"
    for _ in $(seq 1 15); do
        ts_info="$(
            tailscale --socket=/tmp/tailscaled.sock status --json 2>/dev/null \
                | TS_WANT_TAGS="${TS_ADVERTISE_TAGS:-}" /app/whatsapp-mcp-server/.venv/bin/python -c "import json,os,sys; d=json.load(sys.stdin); want={t.strip() for t in os.environ.get('TS_WANT_TAGS','').split(',') if t.strip()}; have=set((d.get('Self') or {}).get('Tags') or []); print(d.get('BackendState',''), 'true' if want and want.issubset(have) else 'false')" 2>/dev/null \
                || true
        )"
        ts_state="${ts_info%% *}"
        ts_has_requested_tags="${ts_info##* }"
        if [[ -n "$ts_state" && "$ts_state" != "Starting" ]]; then
            break
        fi
        sleep 0.2
    done
    ts_up_args=(
        --hostname="${TS_HOSTNAME:-whatsapp-mcp}"
        --accept-dns=false
        --accept-routes=false
        --ssh=false
        --advertise-exit-node=false
    )
    if [[ -n "${TS_ADVERTISE_TAGS:-}" ]]; then
        ts_up_args+=(--advertise-tags="${TS_ADVERTISE_TAGS}")
    fi
    ts_needs_login="false"
    if [[ "$ts_state" != "Running" && "$ts_state" != "Stopped" ]]; then
        ts_needs_login="true"
    elif [[ -n "${TS_ADVERTISE_TAGS:-}" && "$ts_has_requested_tags" != "true" && "${TS_AUTHKEY:-}" == tskey-client-* ]]; then
        ts_needs_login="true"
        ts_up_args+=(--force-reauth)
    fi
    # Avoid re-submitting an auth key when persisted node state is already authenticated with the expected tags.
    if [[ "$ts_needs_login" == "true" && -n "${TS_AUTHKEY:-}" ]]; then
        ts_effective_authkey="${TS_AUTHKEY}"
        if [[ "$ts_effective_authkey" == tskey-client-* && "$ts_effective_authkey" != *"?"* ]]; then
            ts_effective_authkey="${ts_effective_authkey}?ephemeral=false&preauthorized=true"
        fi
        # Do not print TS_AUTHKEY.
        ts_up_args+=(--auth-key="${ts_effective_authkey}")
    fi
    if ! tailscale --socket=/tmp/tailscaled.sock up "${ts_up_args[@]}"; then
        echo "tailscale up failed (BackendState=${ts_state:-unknown}); recent tailscaled log:" >&2
        tail -n 40 "$tailscaled_log" >&2 || true
        shutdown 1
    fi
    tailscale --socket=/tmp/tailscaled.sock serve --bg "http://127.0.0.1:${WHATSAPP_MCP_PORT}"
    echo "Tailscale serve is up for hostname ${TS_HOSTNAME:-whatsapp-mcp} (tailnet only, not Funnel)"
else
    echo "TS_AUTHKEY is unset and no saved Tailscale state exists; skipping Tailscale"
fi

if [[ "$tunnel_enabled" == "true" ]]; then
    echo "WhatsApp MCP server is ready; starting OpenAI Secure MCP Tunnel"
    export MCP_SERVER_URL="${MCP_SERVER_URL:-$mcp_url}"
    unset MCP_COMMAND
    tunnel-client run \
        --mcp.extra-headers "X-WhatsApp-MCP-Key: env:WHATSAPP_MCP_TUNNEL_KEY" \
        --mcp.discovery-extra-headers "X-WhatsApp-MCP-Key: env:WHATSAPP_MCP_TUNNEL_KEY" &
    tunnel_pid=$!
else
    echo "WhatsApp MCP server is ready; OpenAI tunnel is disabled"
fi

worker_pids=("$bridge_pid" "$mcp_pid")
if [[ -n "$tunnel_pid" ]]; then
    worker_pids+=("$tunnel_pid")
fi
if [[ -n "$tailscaled_pid" ]]; then
    worker_pids+=("$tailscaled_pid")
fi
set +e
wait -n "${worker_pids[@]}"
status=$?
set -e

if [[ -n "$tailscaled_pid" ]] && ! kill -0 "$tailscaled_pid" 2>/dev/null; then
    echo "tailscaled exited unexpectedly; recent tailscaled log:" >&2
    tail -n 40 "$tailscaled_log" >&2 || true
fi

if [[ "$status" -eq 0 ]]; then
    status=1
fi
echo "A critical worker process exited; stopping the remaining process" >&2
shutdown "$status"
