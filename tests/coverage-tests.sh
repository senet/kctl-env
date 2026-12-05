#!/usr/bin/env bash
# Coverage-oriented regression cases for kctl-env.
# Sourced by tests/run-tests.sh after the core suite; shares its helpers,
# counters (pass/fail) and isolated tmp_root. No network access is used:
# `curl` and `uname` are replaced with local fakes where needed.

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# write_fake_curl <bindir> <payload> [mode]
# Modes: ok (default), bad (wrong checksum), malformed (short checksum),
#        bad-stable (invalid stable.txt), no-bin (binary download fails).
write_fake_curl() {
  local bindir="$1" payload="$2" mode="${3:-ok}" sha
  sha="$(sha256sum "$payload" | awk '{print $1}')"
  mkdir -p "$bindir"
  cat > "$bindir/curl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
logargs="\$*"
out=""
url=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -H) shift 2 ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done
if [[ -n "\${FAKE_CURL_LOG:-}" ]]; then printf '%s\n' "\$logargs" >> "\$FAKE_CURL_LOG"; fi
if [[ -n "\${FAKE_CURL_FAIL_PATTERN:-}" && "\$url" == *\${FAKE_CURL_FAIL_PATTERN}* ]]; then
  exit 22
fi
if [[ -n "\${FAKE_CURL_FAIL_ONCE_PATTERN:-}" && "\$url" == *\${FAKE_CURL_FAIL_ONCE_PATTERN}* ]]; then
  marker="\${FAKE_CURL_FAIL_ONCE_MARKER:-/tmp/kctl-env-fail-once}"
  if [[ ! -e "\$marker" ]]; then
    : > "\$marker"
    exit 22
  fi
fi
case "\$url" in
  *stable.txt)
    case "$mode" in
      bad-stable) printf 'not-a-version\n' ;;
      *) printf 'v1.30.0\n' ;;
    esac
    ;;
  *kubectl.sha256)
    case "$mode" in
      bad) printf '%064d  kubectl\n' 0 > "\$out" ;;
      malformed) printf 'deadbeef\n' > "\$out" ;;
      *) printf '%s  kubectl\n' "$sha" > "\$out" ;;
    esac
    ;;
  */kubectl)
    if [[ "$mode" == "no-bin" ]]; then exit 22; fi
    cp "$payload" "\$out"
    ;;
  *) exit 22 ;;
esac
EOF
  chmod +x "$bindir/curl"
}

# write_fake_uname <bindir> <os> <arch>
write_fake_uname() {
  local bindir="$1" os="$2" arch="$3"
  mkdir -p "$bindir"
  cat > "$bindir/uname" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  -s) printf '%s\n' "$os" ;;
  -m) printf '%s\n' "$arch" ;;
  *) printf 'unknown\n' ;;
esac
EOF
  chmod +x "$bindir/uname"
}

# ---------------------------------------------------------------------------
# Dispatcher (bin/kctl-env)
# ---------------------------------------------------------------------------
t="$tmp_root/dispatcher"; root="$(new_root "$t")"; home="$t/home"

out="$(kctl "$root" "$home" 2>&1)" || true
assert_contains "kctl-env install <version|latest|stable>" "$out" "dispatcher prints usage with no command"

out="$(kctl "$root" "$home" help 2>&1)" || true
assert_contains "kctl-env: kubectl version manager" "$out" "dispatcher handles help"

if kctl "$root" "$home" bogus >/dev/null 2>&1; then
  nok "dispatcher rejects unknown command"
else
  ok "dispatcher rejects unknown command"
fi

out="$(kctl "$root" "$home" use v1.33.0 2>&1)" || true
assert_contains "set global version" "$out" "dispatcher routes use"

out="$(kctl "$root" "$home" list 2>&1)" || true
assert_contains "v1.33.0" "$out" "dispatcher routes list"

lrbin="$t/lrbin"; mkdir -p "$lrbin"
cat > "$lrbin/curl" <<'FAKECURL'
#!/usr/bin/env bash
printf '[{"name":"v1.29.0"}]'
FAKECURL
chmod +x "$lrbin/curl"
out="$(PATH="$lrbin:$PATH" kctl "$root" "$home" list-remote 2>&1)" || true
assert_contains "v1.29.0" "$out" "dispatcher routes list-remote"

# ---------------------------------------------------------------------------
# Shim resolution extras
# ---------------------------------------------------------------------------
t="$tmp_root/shim-extra"; root="$(new_root "$t")"; home="$t/home"
ln -sfn "$root/versions/v1.33.0" "$root/versions/latest"

out="$(KCTL_VERSION=v1.33.0 KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "KCTL_VERSION explicit version resolves"

proj="$t/proj"; mkdir -p "$proj"; printf 'v1.33.0\n' > "$proj/.kubectl-version"
out="$(cd "$proj" && KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" ".kubectl-version resolves"

printf 'garbage\n' > "$root/version"
if shim "$root" "$home" version >/dev/null 2>&1; then
  nok "invalid global version is rejected"
else
  ok "invalid global version is rejected"
fi

out="$(KCTL_VERSION=v9.9.9 KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "not installed" "$out" "missing kubectl binary reports an error"

rm -f "$root/version"
out="$(shim "$root" "$home" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "falls back to latest when no pin exists"

printf 'auto\n' > "$root/version"; rm -f "$home/.kube/config"
out="$(shim "$root" "$home" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "auto without a context falls back to latest"

printf 'current-context: ctx1\n' > "$home/.kube/config"
printf 'auto\n' > "$root/version"
printf 'ctx1 v1.33.0 %s\n' "$(( $(date +%s) - 99999 ))" > "$root/cache/cluster-map"
out="$(shim "$root" "$home" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "expired cache falls through to a live query"

out="$(KCTL_ENV_DEBUG=1 shim "$root" "$home" version 2>&1)" || true
assert_contains "[debug]" "$out" "KCTL_ENV_DEBUG emits debug logs"

# ---------------------------------------------------------------------------
# 'kctl-env use' extras
# ---------------------------------------------------------------------------
t="$tmp_root/use"; root="$(new_root "$t")"; home="$t/home"

if KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-use" >/dev/null 2>&1; then
  nok "use without arguments fails"
else
  ok "use without arguments fails"
fi

out="$(KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-use" '  1.33.0  ' 2>&1)" || true
assert_eq "v1.33.0" "$(cat "$root/version")" "use normalises whitespace and prefixes v"

out="$(KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-use" stable 2>&1)" || true
assert_contains "stable is not installed" "$out" "use warns when a keyword is not installed"

out="$(KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-use" v9.9.9 2>&1)" || true
assert_contains "v9.9.9 is not installed" "$out" "use warns when a version is not installed"

if KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-use" nonsense >/dev/null 2>&1; then
  nok "use rejects an invalid version"
else
  ok "use rejects an invalid version"
fi

# ---------------------------------------------------------------------------
# 'kctl-env install' (offline fake curl)
# ---------------------------------------------------------------------------
t="$tmp_root/install-cov"; root="$(new_root "$t")"; home="$t/home"
bin="$t/curlbin"; payload="$t/payload-kubectl"
printf '#!/usr/bin/env bash\necho FAKE-INSTALLED-KUBECTL\n' > "$payload"
chmod +x "$payload"
write_fake_curl "$bin" "$payload" ok

run_install_with() {
  local cb="$1" r="$2"; shift 2
  PATH="$cb:$PATH" KCTL_ENV_ROOT="$r" "$r/libexec/kctl-env-install" "$@"
}
run_install() { run_install_with "$bin" "$@"; }

if run_install "$root" >/dev/null 2>&1; then
  nok "install without arguments fails"
else
  ok "install without arguments fails"
fi

out="$(run_install "$root" 1.30.0 2>&1)" || true
assert_contains "installing kubectl v1.30.0" "$out" "install downloads and verifies a version"
if [[ -x "$root/versions/v1.30.0/kubectl" ]]; then
  ok "install places an executable kubectl"
else
  nok "install places an executable kubectl"
fi

out="$(run_install "$root" v1.30.0 2>&1)" || true
assert_contains "already installed" "$out" "install is idempotent"

# latest keyword: resolves stable.txt and maintains both symlinks.
root_latest="$(new_root "$t/latest")"
out="$(run_install "$root_latest" latest 2>&1)" || true
assert_contains "installing kubectl v1.30.0" "$out" "install latest resolves stable.txt"
assert_eq "v1.30.0" "$(basename "$(readlink "$root_latest/versions/latest")")" "install latest links versions/latest"
assert_eq "v1.30.0" "$(basename "$(readlink "$root_latest/versions/stable")")" "install latest links versions/stable"

out="$(run_install "$root_latest" latest 2>&1)" || true
assert_contains "already installed" "$out" "install latest refreshes links when already present"

# Checksum failures.
bin_bad="$t/curlbin-bad"; write_fake_curl "$bin_bad" "$payload" bad
out="$(run_install_with "$bin_bad" "$(new_root "$t/bad")" 1.30.0 2>&1)" || true
assert_contains "checksum verification failed" "$out" "install rejects a checksum mismatch"

bin_malformed="$t/curlbin-malformed"; write_fake_curl "$bin_malformed" "$payload" malformed
out="$(run_install_with "$bin_malformed" "$(new_root "$t/malformed")" 1.30.0 2>&1)" || true
assert_contains "malformed SHA256" "$out" "install rejects a malformed checksum file"

# Rosetta fallback when KCTL_ARCH=amd64 and the first attempt fails.
once_marker="$t/fail-once"
out="$(KCTL_ARCH=amd64 FAKE_CURL_FAIL_ONCE_PATTERN='.sha256' FAKE_CURL_FAIL_ONCE_MARKER="$once_marker" \
  run_install_with "$bin" "$(new_root "$t/fallback")" 1.30.0 2>&1)" || true
assert_contains "installing kubectl v1.30.0" "$out" "install retries with amd64 after a sha download failure"

# No fallback available when KCTL_ARCH is unset.
out="$(FAKE_CURL_FAIL_PATTERN='.sha256' run_install_with "$bin" "$(new_root "$t/nofallback")" 1.30.0 2>&1)" || true
assert_contains "Set KCTL_ARCH=amd64" "$out" "install explains how to enable the Rosetta fallback"

bin_nobin="$t/curlbin-nobin"; write_fake_curl "$bin_nobin" "$payload" no-bin
if run_install_with "$bin_nobin" "$(new_root "$t/nobin")" 1.30.0 >/dev/null 2>&1; then
  nok "install fails when the binary download fails"
else
  ok "install fails when the binary download fails"
fi

# Invalid resolved version from stable.txt.
bin_badstable="$t/curlbin-badstable"; write_fake_curl "$bin_badstable" "$payload" bad-stable
out="$(run_install_with "$bin_badstable" "$(new_root "$t/badstable")" latest 2>&1)" || true
assert_contains "resolved invalid version" "$out" "install rejects an invalid stable.txt value"

# Unsupported OS / architecture via a fake uname.
fake_uname_os="$t/uname-os"; write_fake_uname "$fake_uname_os" SunOS x86_64
out="$(PATH="$fake_uname_os:$PATH" run_install "$(new_root "$t/os")" 1.30.0 2>&1)" || true
assert_contains "Unsupported OS" "$out" "install rejects an unsupported OS"

fake_uname_arch="$t/uname-arch"; write_fake_uname "$fake_uname_arch" Linux mips
out="$(PATH="$fake_uname_arch:$PATH" run_install "$(new_root "$t/arch")" 1.30.0 2>&1)" || true
assert_contains "Unsupported ARCH" "$out" "install rejects an unsupported architecture"

# Explicit architecture override is honoured.
out="$(KCTL_ARCH=arm64 run_install "$(new_root "$t/arm64")" 1.30.0 2>&1)" || true
assert_contains "(linux/arm64)" "$out" "install honours KCTL_ARCH"

# ---------------------------------------------------------------------------
# 'kctl-env list'
# ---------------------------------------------------------------------------
t="$tmp_root/list-cov"; root="$(new_root "$t")"; home="$t/home"
mkdir -p "$root/versions/v1.32.0" "$root/versions/v1.30.0"
write_fake_kubectl "$root/versions/v1.32.0"
write_fake_kubectl "$root/versions/v1.30.0"

out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "v1.32.0" "$out" "list shows installed versions"
assert_contains "v1.30.0" "$out" "list shows all installed versions"

out="$(KCTL_VERSION=v1.32.0 KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "* v1.32.0 (set by KCTL_VERSION environment variable)" "$out" "list marks the KCTL_VERSION pin"

proj="$t/proj"; mkdir -p "$proj"; printf 'v1.30.0\n' > "$proj/.kubectl-version"
out="$(cd "$proj" && KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "* v1.30.0 (set by $proj/.kubectl-version)" "$out" "list marks a .kubectl-version pin"

printf 'garbage\n' > "$root/version"
out="$(KCTL_ENV_DEBUG=1 KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "ignoring invalid version" "$out" "list ignores an invalid global version"

ln -sfn "$root/versions/v1.32.0" "$root/versions/latest"
printf 'latest\n' > "$root/version"
out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "* v1.32.0 (set by $root/version → latest)" "$out" "list resolves the latest keyword"

printf 'stable\n' > "$root/version"
out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "* v1.32.0 (set by $root/version → stable)" "$out" "list falls back to latest for stable"

printf 'auto\n' > "$root/version"
printf 'current-context: ctx1\n' > "$home/.kube/config"
printf 'ctx1 v1.32.0 %s\n' "$(date +%s)" > "$root/cache/cluster-map"
out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "* v1.32.0 (set by $root/version → auto (context: ctx1))" "$out" "list resolves auto via the cache"

rm -f "$root/cache/cluster-map"
out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "active: auto (context: ctx1, no cached version" "$out" "list notes an empty auto cache"

rm -f "$home/.kube/config"
out="$(KCTL_ENV_ROOT="$root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "active: auto (no kube context found" "$out" "list notes auto without a context"

empty_root="$t/empty-root"; mkdir -p "$empty_root"
out="$(KCTL_ENV_ROOT="$empty_root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "No versions installed" "$out" "list reports a missing versions directory"

mkdir -p "$empty_root/versions"
out="$(KCTL_ENV_ROOT="$empty_root" HOME="$home" "$root/libexec/kctl-env-list" 2>&1)" || true
assert_contains "No versions installed" "$out" "list reports an empty versions directory"

# ---------------------------------------------------------------------------
# 'kctl-env list-remote'
# ---------------------------------------------------------------------------
t="$tmp_root/remote"; root="$(new_root "$t")"; home="$t/home"
lbin="$t/curlbin"; mkdir -p "$lbin"
cat > "$lbin/curl" <<'FAKECURL'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${FAKE_CURL_LOG:-/dev/null}"
if [[ "${FAKE_CURL_FAIL:-0}" == "1" ]]; then exit 7; fi
page=1
for a in "$@"; do case "$a" in *page=*) page="${a##*page=}" ;; esac; done
if [[ "$page" == "2" ]]; then printf '%s' "${FAKE_PAGE2:-}"; else printf '%s' "${FAKE_PAGE1:-}"; fi
FAKECURL
chmod +x "$lbin/curl"

page1='[{"name":"v1.28.0"},{"name":"v1.30.0"},{"name":"v1.29.0"},{"name":"v1.30.0-rc.1"},{"name":"not-a-version"}]'
page2='[{"name":"v1.27.0"}]'
out="$(PATH="$lbin:$PATH" FAKE_PAGE1="$page1" FAKE_PAGE2="$page2" KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-list-remote" 2>&1)" || true
assert_contains "v1.30.0" "$out" "list-remote prints available versions"
assert_contains "v1.27.0" "$out" "list-remote follows additional pages"
if [[ "$out" == *"rc.1"* || "$out" == *"not-a-version"* ]]; then
  nok "list-remote filters non-stable tags"
else
  ok "list-remote filters non-stable tags"
fi

log="$t/curl.log"
: > "$log"
out="$(PATH="$lbin:$PATH" FAKE_CURL_LOG="$log" GITHUB_TOKEN=secret-token KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-list-remote" 2>&1)" || true
assert_contains "Authorization: Bearer secret-token" "$(cat "$log")" "list-remote sends GITHUB_TOKEN"

if PATH="$lbin:$PATH" FAKE_CURL_FAIL=1 KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-list-remote" >/dev/null 2>&1; then
  nok "list-remote fails when the API is unreachable"
else
  ok "list-remote fails when the API is unreachable"
fi

out="$(PATH="$lbin:$PATH" FAKE_CURL_FAIL=1 KCTL_ENV_ROOT="$root" "$root/libexec/kctl-env-list-remote" 2>&1)" || true
assert_contains "failed to query GitHub tags API" "$out" "list-remote explains API failures"

# ---------------------------------------------------------------------------
# Shared library (libexec/kctl-env-common)
# ---------------------------------------------------------------------------
croot="$tmp_root/common"; mkdir -p "$croot" "$croot/cache" "$croot/versions" "$croot/.kube"
cc() {
  local cr="${CR_ROOT:-$croot}"
  env KCTL_ENV_ROOT="$cr" HOME="$croot" /bin/bash -c 'source "$1/libexec/kctl-env-common"; shift; "$@"' _ "$repo_root" "$@"
}
cc_env() {
  local name="$1" value="$2"; shift 2
  env "$name=$value" KCTL_ENV_ROOT="${CR_ROOT:-$croot}" HOME="$croot" /bin/bash -c 'source "$1/libexec/kctl-env-common"; shift; "$@"' _ "$repo_root" "$@"
}

for v in auto latest stable v1.2.3 v1.2.3-rc.1 v1.2.3+build; do
  if cc is_valid_version "$v"; then ok "is_valid_version accepts $v"; else nok "is_valid_version accepts $v"; fi
done
for v in "" v1 "" garbage v1.2 v1.2.3.4; do
  if cc is_valid_version "$v"; then nok "is_valid_version rejects '$v'"; else ok "is_valid_version rejects '$v'"; fi
done

assert_eq "v1.2.3" "$(cc normalize_version_string '  v1.2.3  ')" "normalize_version_string trims whitespace"
assert_eq "v1.2.3" "$(cc normalize_version_string $'v1.2.3\r')" "normalize_version_string trims CR"

vf="$croot/version-file"; printf 'v1.2.3\r\n' > "$vf"
assert_eq "v1.2.3" "$(cc read_version_file "$vf")" "read_version_file normalises CRLF"
if cc read_version_file "$croot/does-not-exist" >/dev/null 2>&1; then
  nok "read_version_file fails for an unreadable file"
else
  ok "read_version_file fails for an unreadable file"
fi

pin_root="$croot/pin-tree"; mkdir -p "$pin_root/sub"
printf 'v1.2.3\n' > "$pin_root/.kubectl-version"
printf 'bad\n' > "$pin_root/sub/.kubectl-version"
out="$(cd "$pin_root/sub" && cc find_kubectl_version_file 2>&1)" || true
assert_contains "v1.2.3" "$out" "find_kubectl_version_file skips invalid child pins"
assert_contains "ignoring invalid version" "$out" "find_kubectl_version_file warns about invalid pins"
if ( cd "$croot" && cc find_kubectl_version_file >/dev/null 2>&1 ); then
  nok "find_kubectl_version_file returns 1 when nothing is found"
else
  ok "find_kubectl_version_file returns 1 when nothing is found"
fi

printf 'current-context: ctx-basic\n' > "$croot/.kube/config"
assert_eq "ctx-basic" "$(cc get_current_context)" "get_current_context reads the default kubeconfig"

printf 'current-context: "ctx-quoted"\n' > "$croot/.kube/config"
assert_eq "ctx-quoted" "$(cc get_current_context)" "get_current_context strips quotes"

cfg1="$croot/cfg1"; cfg2="$croot/cfg2"
printf 'current-context: ctx-two\n' > "$cfg2"
assert_eq "ctx-two" "$(cc_env KUBECONFIG "$croot/missing:$cfg2" get_current_context)" "get_current_context honours KUBECONFIG lists"

printf 'other: value\n' > "$croot/.kube/config"
if cc get_current_context >/dev/null 2>&1; then
  nok "get_current_context fails without a current-context"
else
  ok "get_current_context fails without a current-context"
fi

cache_map="$croot/cache/cluster-map"
if cc get_cached_version_for_context ctx1 >/dev/null 2>&1; then
  nok "cache lookup fails when the map is missing"
else
  ok "cache lookup fails when the map is missing"
fi

printf 'ctx1 v1.33.0 %s\n' "$(date +%s)" > "$cache_map"
assert_eq "v1.33.0" "$(cc get_cached_version_for_context ctx1)" "cache lookup returns a fresh entry"

printf 'ctx1 v1.33.0 %s\n' "$(( $(date +%s) - 99999 ))" > "$cache_map"
if cc get_cached_version_for_context ctx1 >/dev/null 2>&1; then
  nok "cache lookup rejects an expired entry"
else
  ok "cache lookup rejects an expired entry"
fi

marker="$croot/cache-pwn"
printf 'ctx1 v1.33.0 PATH[$(touch %s)]\n' "$marker" > "$cache_map"
if cc get_cached_version_for_context ctx1 >/dev/null 2>&1; then
  nok "cache lookup rejects a malformed timestamp"
else
  ok "cache lookup rejects a malformed timestamp"
fi
assert_not_exists "$marker" "cache lookup never evaluates a poisoned timestamp"

printf 'ctx1 v1.30.0 %s\nctx2 v1.31.0 %s\n' "$(date +%s)" "$(date +%s)" > "$cache_map"
assert_eq "v1.31.0" "$(cc get_cached_version_for_context ctx2)" "cache lookup matches the right context"

rm -f "$cache_map"
cc update_cluster_map_cache ctx1 v1.33.0
assert_contains "ctx1 v1.33.0" "$(cat "$cache_map")" "update_cluster_map_cache creates the map"
cc update_cluster_map_cache ctx1 v1.34.0
assert_eq "1" "$(grep -c '^ctx1 ' "$cache_map")" "update_cluster_map_cache replaces an existing entry"
printf 'stale v1.0.0 %s\n' "$(( $(date +%s) - 99999 ))" >> "$cache_map"
cc update_cluster_map_cache ctx1 v1.35.0
if grep -q '^stale ' "$cache_map"; then
  nok "update_cluster_map_cache prunes stale entries"
else
  ok "update_cluster_map_cache prunes stale entries"
fi

froot="$croot/resolver-root"; mkdir -p "$froot/versions/v1.30.0"
write_fake_kubectl "$froot/versions/v1.30.0"
ln -sfn "$froot/versions/v1.30.0" "$froot/versions/latest"
assert_eq "$froot/versions/latest/kubectl" "$(CR_ROOT="$froot" cc find_resolver_kubectl 2>/dev/null || true)" "find_resolver_kubectl prefers versions/latest"

rm -rf "$froot/versions/latest"
assert_contains "v1.30.0/kubectl" "$(CR_ROOT="$froot" cc find_resolver_kubectl)" "find_resolver_kubectl falls back to a concrete version"

empty_rroot="$croot/empty-resolver"; mkdir -p "$empty_rroot/versions"
if CR_ROOT="$empty_rroot" cc find_resolver_kubectl >/dev/null 2>&1; then
  nok "find_resolver_kubectl returns 1 when none is installed"
else
  ok "find_resolver_kubectl returns 1 when none is installed"
fi

qroot="$croot/query-root"; mkdir -p "$qroot/versions/latest"
write_fake_kubectl "$qroot/versions/latest"
assert_eq "v1.33.0" "$(CR_ROOT="$qroot" cc query_server_version)" "query_server_version parses JSON output"

fallback_kubectl="$qroot/versions/latest/kubectl"
printf '#!/usr/bin/env bash\nprintf "Server Version: v1.31.0\\n"\n' > "$fallback_kubectl"
chmod +x "$fallback_kubectl"
assert_eq "v1.31.0" "$(CR_ROOT="$qroot" cc query_server_version)" "query_server_version falls back to text output"

printf '#!/usr/bin/env bash\nprintf "Server Version: nonsense\\n"\n' > "$fallback_kubectl"
if CR_ROOT="$qroot" cc query_server_version >/dev/null 2>&1; then
  nok "query_server_version rejects invalid output"
else
  ok "query_server_version rejects invalid output"
fi

if CR_ROOT="$empty_rroot" cc query_server_version >/dev/null 2>&1; then
  nok "query_server_version fails without a resolver"
else
  ok "query_server_version fails without a resolver"
fi

sorted="$(printf 'v1.29.0\nv1.30.0\nv1.28.0\n' | cc sort_versions_desc)"
assert_eq "v1.30.0 v1.29.0 v1.28.0" "$(printf '%s\n' "$sorted" | tr '\n' ' ' | sed 's/ $//')" "sort_versions_desc orders versions"

# Force the POSIX fallback by shadowing `sort` for the version probe.
fallback_bin="$croot/sort-bin"; mkdir -p "$fallback_bin"
cat > "$fallback_bin/sort" <<'FAKESORT'
#!/usr/bin/env bash
if [[ "${1:-}" == "-V" ]]; then exit 1; fi
exec /usr/bin/sort "$@"
FAKESORT
chmod +x "$fallback_bin/sort"
sorted="$(printf 'v1.30.0\nv1.30.0-rc.10\nv1.30.0-rc.2\nv1.29.1\n' | PATH="$fallback_bin:$PATH" cc sort_versions_desc)"
assert_eq "v1.30.0 v1.30.0-rc.10 v1.30.0-rc.2 v1.29.1" "$(printf '%s\n' "$sorted" | tr '\n' ' ' | sed 's/ $//')" "sort_versions_desc has a portable fallback"

# Logging helpers.
assert_contains "kctl-env: hello" "$(cc kctl_info hello)" "kctl_info prefixes messages"
assert_contains "warning: hi" "$(cc kctl_warn hi 2>&1)" "kctl_warn prefixes warnings"
assert_contains "kctl-env: bad" "$(cc kctl_error bad 2>&1)" "kctl_error prefixes errors"
assert_contains "[debug] dbg" "$(cc_env KCTL_ENV_DEBUG 1 kctl_debug dbg 2>&1)" "kctl_debug logs when enabled"
assert_eq "" "$(cc kctl_debug dbg 2>&1)" "kctl_debug is silent by default"

# compute_sha256 alternate tool paths.
sha_file="$croot/sha-file"; printf 'hello\n' > "$sha_file"
sha_expected="$(sha256sum "$sha_file" | awk '{print $1}')"

shasum_bin="$croot/shasum-bin"; mkdir -p "$shasum_bin"
ln -s "$(command -v awk)" "$shasum_bin/awk"
cat > "$shasum_bin/shasum" <<EOF
#!/bin/bash
printf '%s  %s\n' "$sha_expected" "\$3"
EOF
chmod +x "$shasum_bin/shasum"
got="$(env PATH="$shasum_bin" /bin/bash -c 'source "$1/libexec/kctl-env-common"; compute_sha256 "$2"' _ "$repo_root" "$sha_file")"
assert_eq "$sha_expected" "$got" "compute_sha256 falls back to shasum"

openssl_bin="$croot/openssl-bin"; mkdir -p "$openssl_bin"
ln -s "$(command -v awk)" "$openssl_bin/awk"
cat > "$openssl_bin/openssl" <<EOF
#!/bin/bash
printf 'SHA256(file)= %s\n' "$sha_expected"
EOF
chmod +x "$openssl_bin/openssl"
got="$(env PATH="$openssl_bin" /bin/bash -c 'source "$1/libexec/kctl-env-common"; compute_sha256 "$2"' _ "$repo_root" "$sha_file")"
assert_eq "$sha_expected" "$got" "compute_sha256 falls back to openssl"

none_bin="$croot/none-bin"; mkdir -p "$none_bin"
if env PATH="$none_bin" /bin/bash -c 'source "$1/libexec/kctl-env-common"; compute_sha256 "$2"' _ "$repo_root" "$sha_file" >/dev/null 2>&1; then
  nok "compute_sha256 fails when no tool exists"
else
  ok "compute_sha256 fails when no tool exists"
fi

# ---------------------------------------------------------------------------
# Additional install/platform and dispatcher paths
# ---------------------------------------------------------------------------
t="$tmp_root/install-extra"; root="$(new_root "$t")"
bin="$t/curlbin"; payload="$t/payload-kubectl"
printf '#!/usr/bin/env bash\necho FAKE-INSTALLED-KUBECTL\n' > "$payload"
chmod +x "$payload"
write_fake_curl "$bin" "$payload" ok
run_install_with() {
  local cb="$1" r="$2"; shift 2
  PATH="$cb:$PATH" KCTL_ENV_ROOT="$r" "$r/libexec/kctl-env-install" "$@"
}
run_install() { run_install_with "$bin" "$@"; }

fake_uname_darwin="$t/uname-darwin"; write_fake_uname "$fake_uname_darwin" Darwin x86_64
out="$(PATH="$fake_uname_darwin:$PATH" run_install "$(new_root "$t/darwin")" 1.30.0 2>&1)" || true
assert_contains "(darwin/amd64)" "$out" "install supports Darwin"

fake_uname_aarch64="$t/uname-aarch64"; write_fake_uname "$fake_uname_aarch64" Linux aarch64
out="$(PATH="$fake_uname_aarch64:$PATH" run_install "$(new_root "$t/aarch64")" 1.30.0 2>&1)" || true
assert_contains "(linux/arm64)" "$out" "install detects aarch64 as arm64"

out="$(FAKE_CURL_FAIL_PATTERN='stable.txt' run_install "$(new_root "$t/stablefail")" latest 2>&1)" || true
assert_contains "failed to resolve latest" "$out" "install reports stable.txt resolution failures"

out="$(PATH="$bin:$PATH" kctl "$root" "$(dirname "$root")/home" install 1.30.0 2>&1)" || true
assert_contains "installing kubectl v1.30.0" "$out" "dispatcher routes install"

# ---------------------------------------------------------------------------
# Shim bootstrap and symlink-guard paths
# ---------------------------------------------------------------------------
t="$tmp_root/shim-bootstrap"; root="$(new_root "$t")"; home="$t/home"
printf 'v1.33.0\n' > "$root/version"

# Self-contained install: no KCTL_ENV_ROOT, code root holds versions/.
sc="$t/selfcontained"; mkdir -p "$sc"
cp -r "$repo_root/bin" "$repo_root/libexec" "$sc/"
mkdir -p "$sc/versions/v1.33.0"
write_fake_kubectl "$sc/versions/v1.33.0"
printf 'v1.33.0\n' > "$sc/version"
out="$(env -u KCTL_ENV_ROOT HOME="$home" "$sc/bin/kubectl" version 2>&1)" || true
assert_contains "FAKE-KUBECTL" "$out" "shim detects a self-contained code root"

# Auto mode with no context/cache reports debug output and fails cleanly.
rm -f "$home/.kube/config" "$root/version" "$root/versions/latest"
out="$(KCTL_VERSION=auto KCTL_ENV_DEBUG=1 KCTL_ENV_ROOT="$root" HOME="$home" "$root/bin/kubectl" version 2>&1)" || true
assert_contains "auto mode: no context found" "$out" "auto mode logs when no context is available"
