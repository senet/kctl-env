#!/usr/bin/env bash
# Offline regression tests for kctl-env.
# No network access required. Uses isolated KCTL_ENV_ROOT/HOME trees.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/kctl-env-tests.XXXXXX")"
trap 'rm -rf "$tmp_root"' EXIT

pass=0
fail=0

ok()  { pass=$((pass + 1)); printf 'ok   - %s\n' "$1"; }
nok() { fail=$((fail + 1)); printf 'FAIL - %s\n' "$1"; }

assert_eq() {
  if [[ "$1" == "$2" ]]; then ok "$3"; else nok "$3 (expected '$1', got '$2')"; fi
}
assert_contains() {
  if [[ "$2" == *"$1"* ]]; then ok "$3"; else nok "$3 (missing '$1' in '$2')"; fi
}
assert_not_exists() {
  if [[ ! -e "$1" ]]; then ok "$2"; else nok "$2 (found $1)"; fi
}

write_fake_kubectl() {
  local dir="$1"
  mkdir -p "$dir"
  cat > "$dir/kubectl" <<'FAKE'
#!/usr/bin/env bash
if [[ "$*" == *"-o json"* ]]; then
  echo '{"clientVersion":{"gitVersion":"v1.32.0"},"serverVersion":{"gitVersion":"v1.33.0"}}'
  exit 0
fi
if [[ "$*" == *"version"* ]]; then
  echo "Server Version: v1.33.0"
fi
echo "FAKE-KUBECTL $*"
FAKE
  chmod +x "$dir/kubectl"
}

# new_root <case-dir> -> prints the runtime root; also creates <case-dir>/home
new_root() {
  local root="$1/root" home="$1/home"
  mkdir -p "$root"/{bin,libexec,versions/v1.33.0,cache} "$home/.kube"
  if [[ "${KCTL_ENV_TEST_SYMLINK:-0}" == "1" ]]; then
    # Symlinked copies keep kcov's reported filenames repo-relative.
    ln -s "$repo_root"/bin/* "$root/bin/"
    ln -s "$repo_root"/libexec/* "$root/libexec/"
  else
    cp "$repo_root"/bin/* "$root/bin/"
    cp "$repo_root"/libexec/* "$root/libexec/"
  fi
  chmod +x "$root/bin/"*
  write_fake_kubectl "$root/versions/v1.33.0"
  printf 'current-context: ctx1\n' > "$home/.kube/config"
  printf '%s\n' "$root"
}

shim() {
  local root="$1" home="$2"; shift 2
  KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" "$@"
}
kctl() {
  local root="$1" home="$2"; shift 2
  KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kctl-env" "$@"
}

# ---------------------------------------------------------------------------
# Shim resolution
# ---------------------------------------------------------------------------
t="$tmp_root/shim"; root="$(new_root "$t")"; home="$t/home"

printf 'v1.33.0\n' > "$root/version"
out="$(shim "$root" "$home" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "shim resolves an explicit global version"

# stable keyword: use + shim must agree, with only versions/latest present.
ln -s "$root/versions/v1.33.0" "$root/versions/latest"
kctl "$root" "$home" use stable >/dev/null 2>&1
out="$(shim "$root" "$home" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "'use stable' produces a working pin"

out="$(KCTL_VERSION=stable KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "KCTL_VERSION=stable resolves"

# KCTL_VERSION=auto uses the cache.
printf 'ctx1 v1.33.0 %s\n' "$(date +%s)" > "$root/cache/cluster-map"
out="$(KCTL_VERSION=auto KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "KCTL_VERSION=auto resolves via cache"

# KCTL_VERSION=auto populates the cache on a miss (JSON query path).
rm -f "$root/cache/cluster-map"
out="$(KCTL_VERSION=auto KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "auto mode queries and runs on a cache miss"
assert_contains "ctx1 v1.33.0" "$(cat "$root/cache/cluster-map" 2>/dev/null || true)" "auto mode caches the resolved version"

# ---------------------------------------------------------------------------
# Auto mode: managed clusters, close versions, unresponsive clusters
# ---------------------------------------------------------------------------
# write_server_kubectl <dir> <server-version>: a kubectl that names itself.
write_server_kubectl() {
  mkdir -p "$1"
  cat > "$1/kubectl" <<FAKE
#!/usr/bin/env bash
if [[ "\$*" == *"-o json"* ]]; then
  echo '{"clientVersion":{"gitVersion":"v1.33.0"},"serverVersion":{"gitVersion":"$2"}}'
  exit 0
fi
echo "RAN ${1##*/}"
FAKE
  chmod +x "$1/kubectl"
}
# auto_case <server-version> <expected> <description> <installed>...
auto_case() {
  local server="$1" expected="$2" desc="$3" d r h o v; shift 3
  d="$(mktemp -d "$tmp_root/auto.XXXXXX")"; r="$(new_root "$d")"; h="$d/home"
  rm -rf "${r:?}/versions/v1.33.0"
  for v in "$@"; do write_server_kubectl "$r/versions/$v" "$server"; done
  printf 'auto\n' > "$r/version"
  o="$(shim "$r" "$h" get pods 2>&1)" || true
  assert_contains "$expected" "$o" "$desc"
}
auto_case v1.33.5-gke.1080000 "RAN v1.33.5" "auto mode maps a GKE version" v1.33.5
auto_case v1.33.4-eks-a1b2c3d "RAN v1.33.4" "auto mode maps an EKS version" v1.33.4
auto_case v1.33.2+k3s1        "RAN v1.33.2" "auto mode maps a k3s version" v1.33.2
auto_case v1.34.0-rc.1+k3s1   "RAN v1.34.0-rc.1" "auto mode keeps an upstream pre-release" v1.34.0-rc.1
auto_case v1.33.5 "RAN v1.33.5"  "auto mode prefers the exact version" v1.33.5 v1.33.9 v1.34.1
auto_case v1.33.5 "RAN v1.33.10" "auto mode takes the highest patch of the same minor" v1.33.9 v1.33.10 v1.34.1
auto_case v1.33.5 "RAN v1.34.1"  "auto mode prefers one minor newer over one older" v1.32.9 v1.34.1
auto_case v1.33.5 "RAN v1.32.9"  "auto mode accepts one minor older" v1.32.9
auto_case v1.33.5 "using installed v1.32.9" "auto mode warns when it uses another minor" v1.32.9
auto_case v1.33.5-gke.1080000 "Run: kctl-env install v1.33.5" "auto mode suggests an installable version" v1.30.0 v1.36.0

# An unresponsive cluster is asked once, with a timeout, then latest is used.
t="$tmp_root/auto-down"; root="$(new_root "$t")"; home="$t/home"
cat > "$root/versions/v1.33.0/kubectl" <<FAKE
#!/usr/bin/env bash
if [[ "\$1" == version ]]; then
  echo "\$*" >> "$t/calls"
  echo '{"clientVersion":{"gitVersion":"v1.33.0"}}'
  exit 1
fi
echo "RAN \$*"
FAKE
ln -s "$root/versions/v1.33.0" "$root/versions/latest"
printf 'auto\n' > "$root/version"
out="$(KCTL_CLUSTER_TIMEOUT=7 shim "$root" "$home" get pods 2>&1)" || true
assert_contains "RAN get pods" "$out" "auto mode falls back to latest when the cluster is down"
assert_eq "version -o json --request-timeout=7s" "$(cat "$t/calls")" "auto mode asks a down cluster once, with the timeout"
out="$(KCTL_CLUSTER_TIMEOUT='x' shim "$root" "$home" get pods 2>&1)" || true
assert_contains "invalid KCTL_CLUSTER_TIMEOUT" "$out" "an invalid timeout is reported"

# 'kctl-env list' marks the version the shim would run.
t="$tmp_root/auto-list"; root="$(new_root "$t")"; home="$t/home"
printf 'auto\n' > "$root/version"
printf 'ctx1 v1.33.7 %s\n' "$(date +%s)" > "$root/cache/cluster-map"
assert_contains "* v1.33.0" "$(kctl "$root" "$home" list 2>&1)" "list marks the close version auto mode uses"

# ---------------------------------------------------------------------------
# Version files: CRLF and parent traversal
# ---------------------------------------------------------------------------
t="$tmp_root/version-files"; root="$(new_root "$t")"; home="$t/home"
printf 'v1.33.0\r\n' > "$root/version"

proj="$t/crlf"; mkdir -p "$proj"
printf 'v1.33.0\r\n' > "$proj/.kubectl-version"
out="$(cd "$proj" && KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "CRLF .kubectl-version is accepted"

parent="$t/parent"; mkdir -p "$parent/sub"
printf 'v1.33.0\n' > "$parent/.kubectl-version"
printf 'garbage\n' > "$parent/sub/.kubectl-version"
out="$(cd "$parent/sub" && KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "invalid child pin does not mask a valid parent pin"

# ---------------------------------------------------------------------------
# KUBECONFIG support
# ---------------------------------------------------------------------------
t="$tmp_root/kubeconfig"; root="$(new_root "$t")"; home="$t/home"
custom="$t/custom"; mkdir -p "$custom"
printf 'current-context: ctx1\n' > "$custom/config"
rm -f "$home/.kube/config"
printf 'auto\n' > "$root/version"
printf 'ctx1 v1.33.0 %s\n' "$(date +%s)" > "$root/cache/cluster-map"
out="$(KUBECONFIG="$custom/config" KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "auto mode honors KUBECONFIG"

# ---------------------------------------------------------------------------
# Security: arithmetic injection through the cache / TTL
# ---------------------------------------------------------------------------
t="$tmp_root/injection"; root="$(new_root "$t")"; home="$t/home"
printf 'auto\n' > "$root/version"
marker="$t/cache-pwn"

# shellcheck disable=SC2016 # intentional literal injection payload
printf 'ctx1 v1.33.0 PATH[$(touch %s)]\n' "$marker" > "$root/cache/cluster-map"
out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_not_exists "$marker" "poisoned cache timestamp cannot execute commands"
assert_contains "FAKE-KUBECTL" "$out" "shim still runs after a poisoned cache line"

marker="$t/ttl-pwn"
rm -f "$root/cache/cluster-map"
# shellcheck disable=SC2016 # intentional literal injection payload
ttl_inject='PATH[$(touch '"$marker"')]'
out="$(KCTL_CLUSTER_TTL="$ttl_inject" KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_not_exists "$marker" "poisoned KCTL_CLUSTER_TTL cannot execute commands"
assert_contains "FAKE-KUBECTL" "$out" "shim still runs with an invalid TTL"

# ---------------------------------------------------------------------------
# Install input validation (offline: validation happens before any download)
# ---------------------------------------------------------------------------
t="$tmp_root/install-validate"; root="$(new_root "$t")"; home="$t/home"
before="$(ls -A "$root/versions")"
if KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-install" 'v/../../../tmp/kctl-env-escape' >/dev/null 2>&1; then
  nok "install rejects path traversal"
else
  ok "install rejects path traversal"
fi
if KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-install" 'not a version!!' >/dev/null 2>&1; then
  nok "install rejects malformed version"
else
  ok "install rejects malformed version"
fi
if KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-install" 'auto' >/dev/null 2>&1; then
  nok "install rejects 'auto'"
else
  ok "install rejects 'auto'"
fi
assert_eq "$before" "$(ls -A "$root/versions")" "invalid installs create no version directories"

# ---------------------------------------------------------------------------
# System-style symlinked install (H1)
# ---------------------------------------------------------------------------
t="$tmp_root/symlink-install"; pfx="$t/prefix"; syshome="$t/home"
mkdir -p "$pfx/lib/kctl-env" "$pfx/bin"
cp -r "$repo_root/bin" "$repo_root/libexec" "$pfx/lib/kctl-env/"
ln -s "$pfx/lib/kctl-env/bin/kubectl" "$pfx/bin/kubectl"
ln -s "$pfx/lib/kctl-env/bin/kctl-env" "$pfx/bin/kctl-env"
mkdir -p "$syshome/.kctl-env/versions/v1.33.0" "$syshome/.kube"
write_fake_kubectl "$syshome/.kctl-env/versions/v1.33.0"
printf 'v1.33.0\n' > "$syshome/.kctl-env/version"
printf 'current-context: ctx1\n' > "$syshome/.kube/config"

out="$(env -u KCTL_ENV_ROOT HOME="$syshome" "$pfx/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "symlinked shim finds libexec and the home runtime root"

out="$(env -u KCTL_ENV_ROOT HOME="$syshome" "$pfx/bin/kctl-env" list 2>&1)" || true
assert_contains "v1.33.0" "$out" "symlinked dispatcher finds its libexec modules"

# ---------------------------------------------------------------------------
# 'kctl-env list' exit status
# ---------------------------------------------------------------------------
t="$tmp_root/list-status"; root="$(new_root "$t")"; home="$t/home"
printf 'v1.33.0\n' > "$root/version"
if kctl "$root" "$home" list >/dev/null 2>&1; then
  ok "'kctl-env list' exits 0 after printing"
else
  nok "'kctl-env list' exits 0 after printing"
fi

# ---------------------------------------------------------------------------
# Portable SHA256 helper
# ---------------------------------------------------------------------------
t="$tmp_root/sha"; mkdir -p "$t"; printf 'hello\n' > "$t/file"
expected="$(sha256sum "$t/file" | awk '{print $1}')"
actual="$(bash -c 'source "$0/libexec/kctl-env-common"; compute_sha256 "$1"' "$repo_root" "$t/file")"
assert_eq "$expected" "$actual" "compute_sha256 matches sha256sum"

# ---------------------------------------------------------------------------
# Coverage-oriented cases (install/list/list-remote/common/extras)
# ---------------------------------------------------------------------------
# shellcheck source=coverage-tests.sh
source "$repo_root/tests/coverage-tests.sh"

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
