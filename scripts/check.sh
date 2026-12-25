#!/usr/bin/env bash
# The checks CI runs, before a push (Git Bash on Windows, or Linux):
#
#   scripts/check.sh          everything below
#   scripts/check.sh go       gofmt, vet, tests, Linux builds, golangci-lint
#   scripts/check.sh edge     the Lua driver: tests, syntax, luacheck
#
# .githooks/pre-push runs it; `git config core.hooksPath .githooks` turns
# that on for a clone. The linter's version is read from ci.yml. The image
# is not built here (no Docker on the dev machine); CI does.
set -uo pipefail
cd "$(dirname "$0")/.."
export CGO_ENABLED=0
# A checkout owned by another user makes git refuse, and VCS stamping with it.
export GOFLAGS="${GOFLAGS:-} -buildvcs=false"
what=${1:-all}
failed=()

step() { # step <name> <command...>: runs all steps, reports at the end
  local name=$1 out
  shift
  printf '%-28s' "$name"
  if out=$("$@" 2>&1); then
    echo ok
  else
    echo FAILED
    printf '%s\n' "$out" | grep -vE '^ok |no test files' | tail -n 60
    failed+=("$name")
  fi
}

fmt_clean() {
  local bad
  bad=$(gofmt -l .) || return 1
  [ -z "$bad" ] || { echo "run gofmt -w on:"; echo "$bad"; return 1; }
}

linux_builds() {
  GOOS=linux GOARCH=amd64 go build -o /dev/null ./cmd/ps5ctl &&
    GOOS=linux GOARCH=arm64 go build -o /dev/null ./cmd/ps5ctl
}

# CI lints on Linux, where the raw-socket code is visible: GOOS=linux here
# too. `go run` would build the linter itself for Linux then, so it is built
# once for this machine and kept as GOPATH/bin/golangci-lint-<version>.
lint() {
  local version=$1 bin tool
  bin="$(go env GOPATH)/bin"
  tool="$bin/golangci-lint-$version$(go env GOEXE)"
  if [ ! -x "$tool" ]; then
    local tmp
    tmp=$(mktemp -d) || return 1
    GOBIN="$(cd "$tmp" && { pwd -W 2>/dev/null || pwd; })" \
      go install "github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$version" || return 1
    mkdir -p "$bin" && mv "$tmp/golangci-lint$(go env GOEXE)" "$tool" || return 1
    rm -rf "$tmp"
  fi
  GOOS=linux "$tool" run ./...
}

if [ "$what" = all ] || [ "$what" = go ]; then
  ci=.github/workflows/ci.yml
  lint_version=$(sed -n 's/^ *version: \(v2\.[0-9.]*\) *$/\1/p' "$ci")
  if [ -z "$lint_version" ]; then
    echo "check.sh: cannot read the linter version from $ci" >&2
    exit 1
  fi
  step gofmt fmt_clean
  step "go vet" go vet ./...
  step "go vet (linux)" env GOOS=linux go vet ./...
  step "go test" go test ./...
  step "go build (linux)" linux_builds
  step "golangci-lint $lint_version" lint "$lint_version"
fi

if [ "$what" = all ] || [ "$what" = edge ]; then
  if ! command -v node >/dev/null; then
    echo "edge: skipped (no node); CI runs it"
  else
    cd edge || exit 1
    [ -d node_modules/fengari ] || step "npm install" npm install --no-audit --no-fund
    step "edge tests" node tools/lua.js tests/run.lua
    step "edge syntax" node tools/lua.js tests/syntax.lua
    if command -v luacheck >/dev/null; then
      step luacheck luacheck --codes src tests
    else
      echo "luacheck                    skipped (not installed); CI runs it"
    fi
    cd ..
  fi
fi

if [ ${#failed[@]} -gt 0 ]; then
  echo "failed: ${failed[*]}"
  exit 1
fi
