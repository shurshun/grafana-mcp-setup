#!/usr/bin/env bash
set -euo pipefail

# chart-testing-action v2.9.0 installs CT 3.15.0 via Cosign 3.0.6,
# which is affected by GHSA-fx35-mq7g-6g98. The upstream CT binary was
# built with Go 1.27.1 and has reachable toolchain vulnerabilities.
# Build the exact official module, authenticated by sum.golang.org and
# pinned checksums. Its config files match the signed release archive.
readonly CT_MODULE=github.com/helm/chart-testing/v3
readonly CT_VERSION=v3.15.0
readonly CT_COMMIT=c65afcebd6649d48179fc8b30db34fa9b1459cce
readonly CT_SUM='h1:AtBqogFafcUWPiL99SrVHTJL51WfR+T1h848c7BPZF8='
readonly CT_MOD_SUM='h1:bVT1hKpClVqEkQ2lUrmEmNjqMyYITb1DKFnYBvqmQSU='
readonly VULN_MODULE=golang.org/x/vuln
readonly VULN_VERSION=v1.11.0
readonly VULN_SUM='h1:iRXbH7VKDQgmgSut6EX60AYCaBK9i5DWWe7jpwj7QWw='
readonly VULN_MOD_SUM='h1:deI1+msYNevCuipdZeBMI1N1btUfe3d0Oj4pxrdkSQ8='
readonly REQUIREMENTS="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/chart-testing-requirements.txt"

: "${RUNNER_TEMP:?GitHub Actions runner temp directory is required}"
: "${GITHUB_PATH:?GitHub Actions path file is required}"
: "${GITHUB_ENV:?GitHub Actions environment file is required}"
tool_dir=$(mktemp -d "$RUNNER_TEMP/chart-testing.XXXXXX")
work="$tool_dir/work"
mkdir -p "$work" "$tool_dir/bin" "$tool_dir/etc"
cleanup() {
  local status=$?
  trap - EXIT
  # Go module cache directories may be read-only. Clean the private cache
  # on every exit and do not publish an incomplete installation.
  if ! chmod -R u+w -- "$work" || ! rm -rf -- "$work"; then
    echo 'Failed to remove chart-testing build directory' >&2
    if [[ "$status" == 0 ]]; then status=1; fi
  fi
  if [[ "$status" != 0 ]]; then rm -rf -- "$tool_dir"; fi
  exit "$status"
}
trap cleanup EXIT
cd "$work"

export GOENV=off GOWORK=off GOFLAGS=-modcacherw GO111MODULE=on GOTOOLCHAIN=local CGO_ENABLED=0
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
export GOPRIVATE='' GONOPROXY='' GONOSUMDB='' GOINSECURE=''
export GOBIN="$tool_dir/bin" GOMODCACHE="$work/modcache" GOCACHE="$work/cache"
go_version=$(go env GOVERSION)
[[ "$go_version" =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]]
test "$(printf '%s\n' go1.27.5 "$go_version" | sort -V | head -n 1)" = go1.27.5

verify_module() {
  local module="$1" version="$2" sum="$3" modsum="$4"
  go mod download -json "$module@$version" |
    jq -e --arg m "$module" --arg v "$version" --arg s "$sum" --arg ms "$modsum" \
      'select(.Path == $m and .Version == $v and .Sum == $s and .GoModSum == $ms and .Error == null)'
}
verify_module "$CT_MODULE" "$CT_VERSION" "$CT_SUM" "$CT_MOD_SUM" > ct-module.json
jq -e --arg commit "$CT_COMMIT" --arg version "$CT_VERSION" \
  '.Origin.VCS == "git" and .Origin.URL == "https://github.com/helm/chart-testing" and .Origin.Hash == $commit and .Origin.Ref == ("refs/tags/"+$version)' \
  ct-module.json >/dev/null
module_dir=$(jq -er .Dir ct-module.json)
verify_module "$VULN_MODULE" "$VULN_VERSION" "$VULN_SUM" "$VULN_MOD_SUM" >/dev/null

go install -trimpath \
  -ldflags "-X $CT_MODULE/ct/cmd.Version=$CT_VERSION -X $CT_MODULE/ct/cmd.GitCommit=$CT_COMMIT" \
  "$CT_MODULE/ct@$CT_VERSION"
go install -trimpath "$VULN_MODULE/cmd/govulncheck@$VULN_VERSION"
build_info=$(go version -m "$GOBIN/ct")
printf '%s\n' "$build_info"
test "$(awk 'NR==1 {print $NF}' <<< "$build_info")" = "$go_version"
awk -v m="$CT_MODULE" -v v="$CT_VERSION" -v s="$CT_SUM" \
  '$1 == "mod" && $2 == m && $3 == v && $4 == s {found=1} END {exit !found}' <<< "$build_info"
"$GOBIN/govulncheck" -mode=binary "$GOBIN/ct"
install -m 0644 "$module_dir/etc/chart_schema.yaml" "$module_dir/etc/lintconf.yaml" "$tool_dir/etc/"
# Check the same config bytes previously distributed in the authenticated
# upstream release, not just their filenames.
printf '%s  %s\n' \
  a554cca0ea6454b6359f88f505146d79fbad7077bdc0572dcf698c0f3e033c53 "$tool_dir/etc/chart_schema.yaml" \
  8dee081250acc0e2619674392c67f2801051b5de37289591a54e4b38aa77802e "$tool_dir/etc/lintconf.yaml" |
  sha256sum --check

# Same Python validators and versions used by the upstream action, including
# exact transitive dependencies from the passing CI. No shared runner cache.
python3 -m venv "$tool_dir/venv"
PIP_CONFIG_FILE=/dev/null "$tool_dir/venv/bin/python" -m pip --isolated \
  --disable-pip-version-check --no-input --no-cache-dir install \
  --index-url https://pypi.org/simple --only-binary=:all: --require-hashes \
  -r "$REQUIREMENTS"
"$tool_dir/venv/bin/python" -m pip check
"$GOBIN/ct" version
printf '%s\n' "$GOBIN" "$tool_dir/venv/bin" >> "$GITHUB_PATH"
printf 'CT_CONFIG_DIR=%s\nVIRTUAL_ENV=%s\n' "$tool_dir/etc" "$tool_dir/venv" >> "$GITHUB_ENV"
