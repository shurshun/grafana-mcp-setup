#!/usr/bin/env bash
set -euo pipefail

# Build the official, checksum-verified Cosign module with the patched Go
# toolchain, rather than executing the upstream pre-built Go 1.27.3 binary
# or the installer bootstrap. Never change production signing settings.
readonly COSIGN_MODULE=github.com/sigstore/cosign/v3
readonly COSIGN_VERSION=v3.1.7
readonly COSIGN_COMMIT=b885999ed48e497e2d8992e9bb89a3b69eedf687
readonly COSIGN_SUM='h1:8ADJ2fMMD4cDu3rpy6jHtVEJ8aRIazfD636ySBTU5kc='
readonly COSIGN_MOD_SUM='h1:vQQFVLT0k6J5yzPBmrQ5hn7r10jMpRwMUeKhTUkdGCg='
readonly VULN_MODULE=golang.org/x/vuln
readonly VULN_VERSION=v1.11.0
readonly VULN_SUM='h1:iRXbH7VKDQgmgSut6EX60AYCaBK9i5DWWe7jpwj7QWw='
readonly VULN_MOD_SUM='h1:deI1+msYNevCuipdZeBMI1N1btUfe3d0Oj4pxrdkSQ8='

: "${RUNNER_TEMP:?GitHub Actions runner temp directory is required}"
: "${GITHUB_PATH:?GitHub Actions path file is required}"
tool_dir=$(mktemp -d "$RUNNER_TEMP/release-cosign.XXXXXX")
work="$tool_dir/work"
mkdir -p "$work" "$tool_dir/bin"
cleanup() {
  local status=$?
  trap - EXIT
  # Go normally makes module-cache directories read-only. Preserve the
  # original build/scan result while safely removing our own temp directory.
  if ! chmod -R u+w -- "$work" || ! rm -rf -- "$work"; then
    echo 'Failed to remove the temporary release-tool build directory' >&2
    if [[ "$status" == 0 ]]; then status=1; fi
  fi
  exit "$status"
}
trap cleanup EXIT
cd "$work"

# Authenticate public module downloads against the official Go transparency
# log. Do not use repository-specific Go config or auto-download a toolchain.
export GOENV=off GOWORK=off GOFLAGS=-modcacherw GO111MODULE=on GOTOOLCHAIN=local CGO_ENABLED=0
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
export GOPRIVATE='' GONOPROXY='' GONOSUMDB='' GOINSECURE=''
export GOBIN="$tool_dir/bin"
export GOMODCACHE="$work/modcache" GOCACHE="$work/cache"

go_version=$(go env GOVERSION)
[[ "$go_version" =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]]
test "$(printf '%s\n' go1.27.5 "$go_version" | sort -V | head -n 1)" = go1.27.5

verify_module() {
  local module="$1" version="$2" sum="$3" modsum="$4"
  go mod download -json "$module@$version" |
    jq -e --arg m "$module" --arg v "$version" --arg s "$sum" --arg ms "$modsum" \
      '.Path == $m and .Version == $v and .Sum == $s and .GoModSum == $ms and .Error == null' >/dev/null
}

verify_module "$COSIGN_MODULE" "$COSIGN_VERSION" "$COSIGN_SUM" "$COSIGN_MOD_SUM"
verify_module "$VULN_MODULE" "$VULN_VERSION" "$VULN_SUM" "$VULN_MOD_SUM"

# Dependency download output can be large; keep CI errors readable without
# losing the actual command exit code.
run_build() {
  local log="$work/build.log" status
  if "$@" > "$log" 2>&1; then
    tail -n 20 "$log"
  else
    status=$?
    tail -n 120 "$log" >&2
    return "$status"
  fi
}

echo 'Building verified Cosign module'
run_build go install -trimpath \
  -ldflags "-X sigs.k8s.io/release-utils/version.gitVersion=$COSIGN_VERSION -X sigs.k8s.io/release-utils/version.gitCommit=$COSIGN_COMMIT -X sigs.k8s.io/release-utils/version.gitTreeState=clean" \
  "$COSIGN_MODULE/cmd/cosign@$COSIGN_VERSION"
echo 'Building verified govulncheck module'
run_build go install -trimpath "$VULN_MODULE/cmd/govulncheck@$VULN_VERSION"

# Check the actual built binary, not just the installer/checkout version.
build_info=$(go version -m "$GOBIN/cosign")
printf '%s\n' "$build_info"
test "$(awk 'NR==1 {print $NF}' <<< "$build_info")" = "$go_version"
awk -v m="$COSIGN_MODULE" -v v="$COSIGN_VERSION" -v s="$COSIGN_SUM" \
  '$1 == "mod" && $2 == m && $3 == v && $4 == s {found=1} END {exit !found}' <<< "$build_info"
echo 'Scanning release Cosign binary'
"$GOBIN/govulncheck" -mode=binary "$GOBIN/cosign"
"$GOBIN/cosign" version
printf '%s\n' "$GOBIN" >> "$GITHUB_PATH"
