# Upstream

This repository is based on [`mozilla-services/syncstorage-rs`](https://github.com/mozilla-services/syncstorage-rs),
licensed under the Mozilla Public License 2.0 (`LICENSE`).

- Upstream version: `0.25.2`
- Imported source snapshot: `master` at the time of the `0.25.2` container
  image (`sha256:32f5b0f15377a7cd3ebec4334fe3f1e0ce44112030befb32db6977fd18ee91a6`).
- The upstream Git history is not included; the initial commit in this
  repository is a fresh import.

## Changes in this repository

- `pelican/Dockerfile` builds the Pelican image on top of the upstream
  `syncserver-postgres:0.25.2` image and adds PostgreSQL 17 and tini.
- `pelican/entrypoint.sh` initialises the local database/secrets and launches
  Syncserver.
- `pelican/egg-syncstorage-rs.json` is the Pelican Panel egg.
- `PELICAN.md` documents installation, TLS and Firefox setup.
- `.github/workflows/pelican-image.yml` builds and publishes the image.
- The upstream GitHub Actions workflows and Dependabot configuration were
  moved to `upstream-ci/` so they do not run against this packaging repository.
  They are kept for reference and can be moved back to `.github/` if the source
  tree is developed here.

## Updating from upstream

The Pelican image uses the prebuilt upstream PostgreSQL image, so rebuilding
Syncserver from source is not necessary. To move to a new upstream release:

1. Change `BASE_IMAGE` in `pelican/Dockerfile` to the new
   `ghcr.io/mozilla-services/syncstorage-rs/syncserver-postgres:<version>`.
2. Update the version tag in `.github/workflows/pelican-image.yml`.
3. Update the version shown in `PELICAN.md` if needed.
4. Push and let the workflow publish the new image.
5. Back up the Pelican server, then reinstall/recreate it so Wings pulls the
   new image.
