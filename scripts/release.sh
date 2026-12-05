#!/usr/bin/env bash
set -euo pipefail

# Usage: scripts/release.sh <new-version>
# Updates VERSION, Debian changelog, RPM spec, commits changes on current branch.

new_version="${1:-}"
if [[ -z "$new_version" ]]; then
  echo "Usage: scripts/release.sh <new-version>" >&2
  exit 1
fi

# Validate before using the value in sed expressions or file paths.
if [[ ! "$new_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][A-Za-z0-9.]+)*$ ]]; then
  echo "Invalid version '$new_version'. Expected semantic version like 0.3.0" >&2
  exit 1
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

# Portable in-place sed (GNU vs BSD/macOS).
sed_inplace() {
  local expr="$1" file="$2"
  if sed --version >/dev/null 2>&1; then
    sed -i "$expr" "$file"
  else
    sed -i '' "$expr" "$file"
  fi
}

# Ensure working tree clean
if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "Working tree not clean. Commit or stash changes before releasing." >&2
  exit 1
fi

# Write VERSION
printf "%s" "$new_version" > VERSION

# Update Debian changelog (prepend entry)
change_date="$(date -Ru | sed 's/UTC/+0000/')"
changelog_file="packaging/debian/changelog"
if [[ -f "$changelog_file" ]]; then
  tmp="$(mktemp)"
  {
    echo "kctl-env ($new_version) unstable; urgency=medium"
    echo
    echo "  * Release $new_version"
    echo
    echo " -- kctl-env Maintainers <kctl-env@example.com>  $change_date"
    echo
    cat "$changelog_file"
  } > "$tmp"
  mv "$tmp" "$changelog_file"
fi

# Update RPM spec Version field and the %changelog section (at the bottom,
# not line 1 — RPM %changelog must be the final section, newest entry first).
spec_file="packaging/rpm/kctl-env.spec"
if [[ -f "$spec_file" ]]; then
  sed_inplace "s/^Version:[[:space:]]*.*/Version:        $new_version/" "$spec_file"

  changelog_entry="* $(date +"%a %b %d %Y") kctl-env Maintainers <kctl-env@example.com> - $new_version-1
- Release $new_version"

  if grep -q '^%changelog' "$spec_file"; then
    tmp_spec="$(mktemp)"
    awk -v entry="$changelog_entry" '
      { print }
      /^%changelog([[:space:]]|$)/ && !done { print entry; done = 1 }
    ' "$spec_file" > "$tmp_spec"
    mv "$tmp_spec" "$spec_file"
  else
    echo "Warning: %changelog section not found in $spec_file" >&2
  fi
fi

# Commit changes
git add VERSION "$changelog_file" "$spec_file"
git commit -m "release: bump to v$new_version"

echo "Release files updated and committed. Open a PR if on a release branch."
echo
echo "After merging and creating the tag, remember to:"
echo "  1. Create a GitHub release for v$new_version"
echo "  2. Generate and attach checksum for the source tarball:"
echo "     # On Linux / systems with GNU coreutils:"
echo "     curl -fsSL https://github.com/senet/kctl-env/archive/refs/tags/v$new_version.tar.gz | sha256sum > v$new_version.tar.gz.sha256"
echo "     # On macOS (no sha256sum by default):"
echo "     curl -fsSL https://github.com/senet/kctl-env/archive/refs/tags/v$new_version.tar.gz | shasum -a 256 > v$new_version.tar.gz.sha256"
echo "  3. Create the release and attach the checksum asset (immutable releases):"
echo "     gh release create v$new_version --title \"v$new_version\" --notes \"Release v$new_version\" v$new_version.tar.gz.sha256"
echo "     This enables secure installation with: curl -fsSL https://raw.githubusercontent.com/senet/kctl-env/v$new_version/install.sh | bash -s -- v$new_version"

