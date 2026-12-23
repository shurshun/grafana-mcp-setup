# Source after creating the disposable integration kind cluster.
# Keep browser-facing URLs on their standard ports; only the host transport
# ports are random to avoid collisions with services on the runner.
integration_gateway_port() {
  local binding
  binding=$(docker port integration-control-plane "$1/tcp") || return 1
  if [[ "$binding" =~ ^127\.0\.0\.1:([1-9][0-9]{0,4})$ ]] &&
     (( BASH_REMATCH[1] <= 65535 )); then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    printf 'Unexpected loopback port mapping for %s/tcp\n' "$1" >&2
    return 1
  fi
}

INTEGRATION_HTTP_PORT=$(integration_gateway_port 30080) || return 1
INTEGRATION_HTTPS_PORT=$(integration_gateway_port 30443) || return 1
if [[ "$INTEGRATION_HTTP_PORT" == "$INTEGRATION_HTTPS_PORT" ]]; then
  echo 'Integration gateway ports must be distinct' >&2
  return 1
fi
export INTEGRATION_HTTP_PORT INTEGRATION_HTTPS_PORT
