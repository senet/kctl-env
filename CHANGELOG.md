# Changelog

All notable changes to this project will be documented in this file. This project adheres to Semantic Versioning.

## [Unreleased]

## [v0.3.0] - 2026-12-26

### Added
- `tests/run-tests.sh` — offline regression suite (no network) covering version
  resolution, keyword handling, auto mode, version files, cache security, and
  symlinked installs
- `KCTL_ENV_LOCAL_SRC` (development only) lets `install.sh` install a local
  working tree instead of fetching a GitHub archive
- `KUBECONFIG` support in auto mode (colon-separated list, first
  `current-context` wins)
- `KCTL_CLUSTER_TIMEOUT` (default 3 seconds) limits how long auto mode waits for
  a cluster to report its version

### Changed
- System-package entrypoints resolve symlinks and keep the code root
  (`/usr/lib/kctl-env`) separate from the runtime root (`~/.kctl-env`)
- `stable` and `latest` both resolve through `versions/latest`; the installer
  maintains both symlinks and refreshes them when the version is already
  installed
- `scripts/smoke-wsl.sh` now tests the local working tree by default
  (`SMOKE_REF=local`); `SMOKE_REF=main` installs from GitHub
- SHA-256 verification uses `sha256sum`, `shasum`, or `openssl` (macOS support)

### Fixed
- Auto mode works on GKE, EKS, k3s and other clusters whose version has a vendor
  suffix, by mapping it to the upstream kubectl release
- Auto mode uses a close installed version (same minor, or one minor newer or
  older) instead of failing when the exact one is not installed
- Auto mode no longer hangs when the cluster does not answer
- System installs (`make install PREFIX=...`, Debian, RPM) no longer fail to
  source `libexec/kctl-env-common` when invoked through `/usr/bin` symlinks
- `kctl-env use stable` now produces a working pin
- `scripts/release.sh` is executable and updates the RPM `%changelog` section
  (previously it corrupted the spec header and left `%changelog` stale)
- Auto mode parses `kubectl version -o json` instead of the removed `--short`
  flag
- `.kubectl-version` and the global pin tolerate CRLF/whitespace, and an invalid
  file no longer aborts the upward search
- `kctl-env install` validates the requested and resolved version, rejecting
  path traversal and malformed strings
- `KCTL_VERSION=auto` performs auto resolution instead of being treated as a
  literal version
- `kctl-env list` exits 0 after printing
- `kctl-env use` writes the pin atomically and creates `KCTL_ENV_ROOT`

### Security
- Cache timestamps and `KCTL_CLUSTER_TTL` are validated before shell arithmetic
  (prevents command execution via a poisoned `cache/cluster-map`)
- The installer shell-quotes the `PATH` entry it writes to shell rc files and
  rejects non-absolute/`/`/multiline `KCTL_ENV_ROOT` values


## [v0.2.0] - 2026-04-11
### Added
- `kctl-env list` command — show locally installed versions with active version marker
- `libexec/kctl-env-common` shared library — DRY extraction of logging, validation, version resolution, cache management, and portable sorting
- Input validation (`is_valid_version()`) in `kctl-env use` and the kubectl shim to reject path traversal and malformed version strings
- Debug logging via `KCTL_ENV_DEBUG=1` environment variable across all scripts
- Already-installed check in `kctl-env install` — skips download with informational message
- ARCHITECTURE.md with embedded SVG system diagram
- Architecture SVG diagram (`kctl_env_architecture.svg`)
- Shell completion scripts for kctl-env (Bash and Zsh)
- WSL-friendly PATH auto-setup in `install.sh` (prompt + idempotent rc update)
- WSL smoke test (`scripts/smoke-wsl.sh`)
- `grep` added to installer dependency checks
- `install.sh` bootstrap installer (installs kctl-env into `~/.kctl-env` or `$KCTL_ENV_ROOT`)
- README "Quick install" section, Environment Variables table, Troubleshooting section

### Changed
- All `libexec/` modules and the kubectl shim now source `kctl-env-common` instead of duplicating functions
- Cache updates use `awk` string comparison instead of `grep -E` to prevent regex injection
- Cache auto-prunes entries older than 10× TTL on write
- README Architecture section replaced inline ASCII diagram with SVG and link to ARCHITECTURE.md
- Portable `sort_versions_desc()` with GNU `sort -V` preferred and awk POSIX fallback

### Fixed
- `kctl-env list` handles `auto` keyword via cluster-map cache lookup
- Empty `raw_versions` guard prevents blank line in list output

## [v0.1.0] - 2026-01-07
### Added
- Initial scaffold: bin/kubectl shim with env/.kubectl-version/global/auto resolution and TTL cache
- Dispatcher: bin/kctl-env with install/use/list-remote commands
- Installer: OS/arch detection, SHA256 verification, Apple Silicon amd64 fallback via KCTL_ARCH
- Packaging scaffolds: Debian, RPM, Makefile install/uninstall/dist
- README with setup, usage, auto mode notes
- CONTRIBUTING, release script, PR template

### Changed
- Git repository initialized, branch protections configured (squash/rebase, linear history, delete branch on merge)

[v0.1.0]: https://github.com/senet/kctl-env/releases/tag/v0.1.0
[v0.2.0]: https://github.com/senet/kctl-env/releases/tag/v0.2.0
[v0.3.0]: https://github.com/senet/kctl-env/releases/tag/v0.3.0

[Unreleased]: https://github.com/senet/kctl-env/compare/v0.3.0...HEAD
