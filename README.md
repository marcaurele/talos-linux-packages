# talos-linux-packages

Automatically packaged [talosctl](https://talos.dev) deb and rpm packages for
[stable Talos releases](https://github.com/siderolabs/talos/releases).

The packages wrap the **unmodified official release binaries**: no compilation
happens here, the `talosctl-linux-<arch>` assets of an upstream release are
downloaded, verified against the upstream `sha256sum.txt`, and packaged with
[nfpm](https://github.com/goreleaser/nfpm).

## Install

```sh
# Debian/Ubuntu (x86_64)
sudo dpkg -i talosctl-linux-amd64.deb

# Debian/Ubuntu (aarch64)
sudo dpkg -i talosctl-linux-arm64.deb

# Fedora/RHEL (x86_64)
sudo dnf install ./talosctl-linux-amd64.rpm

# Fedora/RHEL (aarch64)
sudo dnf install ./talosctl-linux-arm64.rpm
```

The packages depend on `ca-certificates` and place completions in the
standard locations (`/usr/share/bash-completion/completions`,
`/usr/share/zsh/site-functions`, `/usr/share/fish/completions`), so they work
automatically in an interactive shell.

## Verification

Every release here links back to the upstream Talos release it was built
from. To verify a package against upstream yourself:

```sh
# compare the binary inside the package with the upstream asset
dpkg-deb -x talosctl-linux-amd64.deb pkgroot
curl -sO https://github.com/siderolabs/talos/releases/download/v1.14.0/talosctl-linux-amd64
sha256sum pkgroot/usr/bin/talosctl talosctl-linux-amd64
```

## Limitations

- Only stable `v1.*` releases `>= v1.14.0` are packaged; adjust `MIN_VERSION`
  and the tag filter in `scripts/sync.sh` to change the scope.
- Only `amd64` and `arm64` are packaged; adjust `ARCHES` in the scripts to
  change the set.
- The packages are not GPG-signed; the binaries inside are the upstream,
  cosign-signed artifacts (see the `.bundle` files on the upstream release).

## License

The packaging code in this repository is MPL-2.0; `talosctl` and its binaries
are (c) Sidero Labs, MPL-2.0, distributed here unmodified.

## How it works

- A scheduled workflow runs every 3 days.
- It lists upstream Talos releases that are stable (no drafts, no
  pre-releases), are `v1.*`, and are `>= v1.14.0` (see `MIN_VERSION` in
  `scripts/sync.sh`).
- For every tag that this repository does not already have a complete release
  for, it builds the packages and publishes a release with the **same tag**
  here, attaching:
  - `talosctl-linux-amd64.deb`, `talosctl-linux-amd64.rpm`
  - `talosctl-linux-arm64.deb`, `talosctl-linux-arm64.rpm`
- Each package contains the binary, shell completions (bash/zsh/fish), and the
  license text. Version metadata is the upstream tag (`v1.14.0` becomes
  `1.14.0`).

The run is idempotent per release *and per asset: re-runs only ever build and
upload what is missing, so interrupted backfills resume on the next run.

## Manual triggers

The workflow also supports `workflow_dispatch`:

- `tag`: build exactly one upstream tag (e.g. `v1.14.0`), skipping detection.
- `max-releases`: process at most N releases in this run.
