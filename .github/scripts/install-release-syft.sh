#!/usr/bin/env bash
set -euo pipefail

# Build the official Syft source with only the two security module updates
# needed for the upstream x/net vulnerability. Authenticate all downloads
# and require the exact reviewed post-update module graph.
readonly SYFT_MODULE=github.com/anchore/syft
readonly SYFT_VERSION=v1.58.0
readonly SYFT_COMMIT=0849d9ac0695f61ecbfa508ae7371db90d35ddea
readonly SYFT_SUM='h1:5kkSfVrbJLKl0KjjgPnGNVFN7JLdXM//ACTHuzucBjk='
readonly SYFT_MOD_SUM='h1:Bi5FpE6I8lK0y9cGumURI/VHKlPM20pDrh2YuEmG9nA='
readonly PATCHED_MOD_SHA=57632edbb82e7f0979537d524e7717e0b4836b5efb8e759befdef6ab1a3646c4
readonly PATCHED_SUM_SHA=063d481c4f6207e1788c6f11f2f4f22244c0f8db7b7461e7a8c246dda57f5e15
readonly VULN_SUM='h1:iRXbH7VKDQgmgSut6EX60AYCaBK9i5DWWe7jpwj7QWw='

: "${RUNNER_TEMP:?GitHub Actions runner temp directory is required}"
: "${GITHUB_PATH:?GitHub Actions path file is required}"
tool_dir=$(mktemp -d "$RUNNER_TEMP/release-syft.XXXXXX")
work="$tool_dir/work"
mkdir -p "$work" "$tool_dir/bin"
cleanup() {
  local status=$?
  trap - EXIT
  if ! chmod -R u+w -- "$work" || ! rm -rf -- "$work"; then
    echo 'Failed to remove the temporary Syft build directory' >&2
    if [[ "$status" == 0 ]]; then status=1; fi
  fi
  exit "$status"
}
trap cleanup EXIT
cd "$work"

export GOENV=off GOWORK=off GOFLAGS='-buildvcs=false -modcacherw' GO111MODULE=on
export GOTOOLCHAIN=local CGO_ENABLED=0 GOOS=linux GOARCH=amd64
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
export GOPRIVATE='' GONOPROXY='' GONOSUMDB='' GOINSECURE=''
export GOBIN="$tool_dir/bin"
export GOMODCACHE="$work/modcache" GOCACHE="$work/cache"
test "$(go env GOVERSION)" = go1.27.5 # exact toolchain used for reviewed graph

download=$(go mod download -json "$SYFT_MODULE@$SYFT_VERSION")
jq -e --arg m "$SYFT_MODULE" --arg v "$SYFT_VERSION" --arg s "$SYFT_SUM" \
  --arg ms "$SYFT_MOD_SUM" --arg sha "$SYFT_COMMIT" \
  '.Path == $m and .Version == $v and .Sum == $s and .GoModSum == $ms and .Origin.Hash == $sha and .Error == null' \
  <<< "$download" >/dev/null
upstream_dir=$(jq -er '.Dir' <<< "$download")
mkdir source
cp -a -- "$upstream_dir/." source/
chmod -R u+w -- source
cd source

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
verify_graph() {
  printf '%s  go.mod\n%s  go.sum\n' "$PATCHED_MOD_SHA" "$PATCHED_SUM_SHA" |
    sha256sum -c -
}

echo 'Applying reviewed Syft security module update'
run_build go get golang.org/x/net@v0.64.0 golang.org/x/crypto@v0.60.0
verify_graph
go mod verify

echo 'Building authenticated Syft source'
run_build go build -mod=readonly -trimpath \
  -tags 'containers_image_openpgp,exclude_graphdriver_btrfs' \
  -ldflags="-s -w -extldflags '-static' -X main.version=1.58.0+go1.27.5.backport.1 -X main.gitCommit=$SYFT_COMMIT -X main.gitDescription=v1.58.0-security-backport" \
  -o "$GOBIN/syft" ./cmd/syft
verify_graph
build_info=$(go version -m "$GOBIN/syft")
printf '%s\n' "$build_info"
test "$(awk 'NR==1 {print $NF}' <<< "$build_info")" = go1.27.5
awk '$1=="dep" && $2=="golang.org/x/net" && $3=="v0.64.0" {found=1} END {exit !found}' <<< "$build_info"
awk '$1=="dep" && $2=="golang.org/x/crypto" && $3=="v0.60.0" {found=1} END {exit !found}' <<< "$build_info"

# Reuse the exact pinned scanner built by install-release-cosign.sh in this job.
scanner=$(command -v govulncheck)
scanner_info=$(go version -m "$scanner")
awk -v sum="$VULN_SUM" '$1=="mod" && $2=="golang.org/x/vuln" && $3=="v1.11.0" && $4==sum {found=1} END {exit !found}' <<< "$scanner_info"
"$scanner" -mode=binary "$GOBIN/syft"
SYFT_CHECK_FOR_APP_UPDATE=false "$GOBIN/syft" version
printf '%s\n' "$GOBIN" >> "$GITHUB_PATH"
