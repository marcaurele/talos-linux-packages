#!/usr/bin/env bash
# Detects stable Talos releases that have no complete release in this
# repository and builds deb/rpm packages for them, one tag at a time.
#
# The run is fully idempotent: a release is only touched if at least one of
# its expected assets is missing, so re-running (scheduled or manual) only
# ever does the remaining work.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TALOS_REPO="${TALOS_REPO:-siderolabs/talos}"
MIN_VERSION="${MIN_VERSION:-1.14.0}"              # oldest Talos version to package
SOFT_TIME_LIMIT="${SOFT_TIME_LIMIT:-14400}"       # seconds; stop starting new releases after this
MAX_RELEASES="${INPUT_MAX_RELEASES:-0}"            # stop after this many releases (0 = unlimited)
SINGLE_TAG="${INPUT_TAG:-}"                       # build exactly this tag and exit
PACKAGE_SCRIPT="${PACKAGE_SCRIPT:-${ROOT}/scripts/package-release.sh}"
NFPM_VERSION="2.49.0"                             # pinned; renovate-style manual bump

# shellcheck disable=SC2206  # intentionally word-split
ARCHES=(${ARCHES:-amd64 arm64})

start="$(date +%s)"

log() {
    printf '[sync] %s\n' "$*"
}

# expected_assets prints the asset names a complete release must have.
expected_assets() {
    local arch
    for arch in "${ARCHES[@]}"; do
        printf 'talosctl-linux-%s.deb\n' "${arch}"
        printf 'talosctl-linux-%s.rpm\n' "${arch}"
    done
}

# release_complete succeeds when the release for the given tag exists in this
# repository and has every expected asset.
release_complete() {
    local tag="$1" assets want
    local repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY (owner/repo) must be set}"

    if ! assets="$(gh api "repos/${repo}/releases/tags/${tag}" --jq '[.assets[].name] | join(" ")' 2>/dev/null)"; then
        return 1
    fi

    for want in $(expected_assets); do
        if [[ " ${assets} " != *" ${want} "* ]]; then
            return 1
        fi
    done

    return 0
}

# upstream_stable_tags prints the stable v1.* upstream release tags, oldest
# first, that are >= v${MIN_VERSION}.
upstream_stable_tags() {
    local min="v${MIN_VERSION}"
    local tags tag first

    if ! tags="$(
        gh api --paginate "repos/${TALOS_REPO}/releases?per_page=100" \
            --jq '.[] | select((.draft | not) and (.prerelease | not)) | .tag_name' \
        | grep -E '^v1\.[0-9]+\.[0-9]+$' \
        | sort -uV \
        || true
    )"; then
        log "failed to list upstream releases"
        return 1
    fi

    if [[ -z "${tags}" ]]; then
        log "no stable upstream v1.* releases found"
        return 1
    fi

    while IFS= read -r tag; do
        [[ -n "${tag}" ]] || continue
        first="$(printf '%s\n%s\n' "${min}" "${tag}" | sort -V | head -n1)"
        if [[ "${first}" == "${min}" ]]; then
            printf '%s\n' "${tag}"
        fi
    done <<< "${tags}"
}

# install_nfpm downloads the pinned nfpm static binary and installs it into
# ~/.local/bin (already on PATH on GitHub runners).
install_nfpm() {
    local dir name
    dir="$(mktemp -d)"
    name="nfpm_${NFPM_VERSION}_Linux_x86_64.tar.gz"

    curl -sfSL -o "${dir}/${name}" \
        "https://github.com/goreleaser/nfpm/releases/download/v${NFPM_VERSION}/${name}"
    curl -sfSL -o "${dir}/checksums.txt" \
        "https://github.com/goreleaser/nfpm/releases/download/v${NFPM_VERSION}/checksums.txt"

    (
        cd "${dir}"
        grep " ${name}\$" checksums.txt | sha256sum -c -
    )

    tar -xzf "${dir}/${name}" -C "${dir}" nfpm
    mkdir -p "${HOME}/.local/bin"
    install -m 0755 "${dir}/nfpm" "${HOME}/.local/bin/nfpm"
    rm -rf "${dir}"
}

main() {
    local -a todo=()
    local upstream_list tag count=0 failed=0 elapsed

    if [[ -n "${SINGLE_TAG}" ]]; then
        install_nfpm
        "${PACKAGE_SCRIPT}" "${SINGLE_TAG}"
        return
    fi

    upstream_list="$(upstream_stable_tags)"

    while IFS= read -r tag; do
        [[ -n "${tag}" ]] || continue
        if ! release_complete "${tag}"; then
            todo+=("${tag}")
        fi
    done <<< "${upstream_list}"

    if ((${#todo[@]} == 0)); then
        log "nothing to do: all stable Talos releases >= v${MIN_VERSION} are already packaged"
        return 0
    fi

    log "releases to package (${#todo[@]}): ${todo[*]}"

    install_nfpm

    for tag in "${todo[@]}"; do
        elapsed=$(( $(date +%s) - start ))
        if (( elapsed > SOFT_TIME_LIMIT )); then
            log "soft time limit (${SOFT_TIME_LIMIT}s) reached, deferring the rest to the next run"
            break
        fi
        if (( MAX_RELEASES > 0 )) && (( count >= MAX_RELEASES )); then
            log "max-releases limit (${MAX_RELEASES}) reached, deferring the rest to the next run"
            break
        fi

        if "${PACKAGE_SCRIPT}" "${tag}"; then
            count=$((count + 1))
            log "packaged ${tag}"
        else
            log "WARNING: failed to package ${tag}, will retry on the next run"
            failed=1
        fi
    done

    log "done: ${count} release(s) packaged this run"

    return "${failed}"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
