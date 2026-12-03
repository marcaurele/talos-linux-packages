#!/usr/bin/env bash
# Builds deb/rpm packages of talosctl for a single upstream Talos release tag
# and uploads them as assets of the matching release in this repository.
#
# Idempotent: the release is created if missing and only missing assets are
# built and uploaded.
#
# Environment:
#   SKIP_RELEASE=1    build the packages but skip release creation/upload
#   UPSTREAM_BASE     override the download base URL (for testing)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TALOS_REPO="${TALOS_REPO:-siderolabs/talos}"

# shellcheck disable=SC2206  # intentionally word-split
ARCHES=(${ARCHES:-amd64 arm64})

TAG="${1:?usage: package-release.sh <tag>}"
UPSTREAM_BASE="${UPSTREAM_BASE:-https://github.com/${TALOS_REPO}/releases/download/${TAG}}"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

log() {
    printf '[%s] %s\n' "${TAG}" "$*"
}

# 1. Download the upstream release binaries and their checksums.
log "downloading upstream artifacts from ${UPSTREAM_BASE}"
curl -sfSL -o "${WORK}/sha256sum.txt" "${UPSTREAM_BASE}/sha256sum.txt"

for arch in "${ARCHES[@]}"; do
    curl -sfSL -o "${WORK}/talosctl-linux-${arch}" "${UPSTREAM_BASE}/talosctl-linux-${arch}"
done

# 2. Verify the binaries against the upstream checksums before packaging.
: > "${WORK}/verify.sha256"
for arch in "${ARCHES[@]}"; do
    grep "  talosctl-linux-${arch}\$" "${WORK}/sha256sum.txt" >> "${WORK}/verify.sha256"
done

if [[ ! -s "${WORK}/verify.sha256" ]]; then
    log "no matching entries found in upstream sha256sum.txt"
    exit 1
fi

(
    cd "${WORK}"
    sha256sum -c verify.sha256
)

# 3. Stage the filesystem tree for packaging.
mkdir -p "${WORK}/pkg/usr/bin" \
         "${WORK}/pkg/usr/share/bash-completion/completions" \
         "${WORK}/pkg/usr/share/zsh/site-functions" \
         "${WORK}/pkg/usr/share/fish/completions" \
         "${WORK}/pkg/usr/share/doc/talosctl"

# Shell completions are architecture-independent text; generate them once by
# executing the amd64 binary, which matches the runner architecture.
chmod +x "${WORK}/talosctl-linux-amd64"
"${WORK}/talosctl-linux-amd64" completion bash > "${WORK}/pkg/usr/share/bash-completion/completions/talosctl"
"${WORK}/talosctl-linux-amd64" completion zsh  > "${WORK}/pkg/usr/share/zsh/site-functions/_talosctl"
"${WORK}/talosctl-linux-amd64" completion fish > "${WORK}/pkg/usr/share/fish/completions/talosctl.fish"

cp "${ROOT}/LICENSE" "${WORK}/pkg/usr/share/doc/talosctl/copyright"

# 4. Build the packages. nfpm expands the NFPM_* variables into nfpm.yaml and
#    maps architectures per packager (deb: amd64/arm64, rpm: x86_64/aarch64).
VERSION="$(printf '%s' "${TAG}" | sed -e 's/^v//' -e 's/-/~/g')"

cd "${WORK}"
for arch in "${ARCHES[@]}"; do
    install -m 0755 "talosctl-linux-${arch}" pkg/usr/bin/talosctl
    NFPM_ARCH="${arch}" NFPM_VERSION="${VERSION}" \
        nfpm package -f "${ROOT}/nfpm.yaml" -p deb -t "talosctl-linux-${arch}.deb"
    NFPM_ARCH="${arch}" NFPM_VERSION="${VERSION}" \
        nfpm package -f "${ROOT}/nfpm.yaml" -p rpm -t "talosctl-linux-${arch}.rpm"
done

if [[ -n "${SKIP_RELEASE:-}" ]]; then
    trap - EXIT
    log "SKIP_RELEASE set, packages are in ${WORK}"
    exit 0
fi

# 5. Create the release if needed, then upload any missing assets.
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY (owner/repo) must be set}"

if ! gh release view "${TAG}" -R "${repo}" >/dev/null 2>&1; then
    default_branch="$(gh repo view "${repo}" --json defaultBranchRef --jq '.defaultBranchRef.name')"
    gh release create "${TAG}" -R "${repo}" \
        --target "${default_branch}" \
        --title "${TAG}" \
        --latest \
        --notes "talosctl deb/rpm packages for Talos ${TAG}.

Packaged from the unmodified release binaries of ${TALOS_REPO} ${TAG}:
https://github.com/${TALOS_REPO}/releases/tag/${TAG}

The binaries are verified against the upstream sha256sum.txt before packaging.

Install:

    sudo dpkg -i talosctl-linux-amd64.deb        # Debian/Ubuntu (x86_64)
    sudo dpkg -i talosctl-linux-arm64.deb        # Debian/Ubuntu (aarch64)
    sudo dnf install ./talosctl-linux-amd64.rpm  # Fedora/RHEL (x86_64)
    sudo dnf install ./talosctl-linux-arm64.rpm  # Fedora/RHEL (aarch64)"
fi

existing="$(gh release view "${TAG}" -R "${repo}" --json assets --jq '[.assets[].name] | join(" ")')"

upload=()
for arch in "${ARCHES[@]}"; do
    for ext in deb rpm; do
        asset="talosctl-linux-${arch}.${ext}"
        if [[ " ${existing} " != *" ${asset} "* ]]; then
            upload+=("${asset}")
        fi
    done
done

if ((${#upload[@]} > 0)); then
    log "uploading: ${upload[*]}"
    gh release upload "${TAG}" -R "${repo}" "${upload[@]}" --clobber
else
    log "all assets are already present"
fi

log "done"
