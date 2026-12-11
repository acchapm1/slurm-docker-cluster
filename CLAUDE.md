# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A multi-container Slurm cluster (Docker Compose) for dev/testing. One Rocky Linux 9 image, built from source RPMs of Slurm, is reused by every Slurm service; the container's role is chosen by the first argument to `docker-entrypoint.sh`.

## Commands

The `justfile` is the preferred task runner (`just` lists recipes); the `Makefile` is kept for parity. Arguments are positional (`just scale-cpu-workers 4`).

```bash
cp .env.example .env          # optional: .env only holds local overrides
just build / up / down / clean / rebuild
just shell                    # shell in slurmctld
just status / jobs / logs-slurmctld
just scale-cpu-workers 4      # also scale-gpu-workers (needs GPU_ENABLE=true)
just test                     # ./test_cluster.sh (needs a running cluster)
just test-monitoring | test-gpu | test-ondemand   # profile-specific suites
just test-version 25.11.8     # sets .env version, cleans, starts, tests, cleans
just set-version 25.11.8      # edits only SLURM_VERSION in .env
just update-slurm slurm.conf slurmdbd.conf   # push config/ into running cluster
just reload-slurm             # scontrol reconfigure after live edits
SLURM_VERSION=25.11.8 just build   # one-off override; shell env beats .env
```

There is no single-test runner: the `test_*.sh` scripts are monolithic bash suites run against a live cluster.

## Where defaults live

`.env.example` is the one file to edit for defaults (`SLURM_VERSION`, `SUPPORTED_VERSIONS`, `LMOD_VERSION`, `SPACK_VERSION`, base images, worker counts). The justfile passes `--env-file .env.example [--env-file .env]` to compose, so precedence is shell env > `.env` > `.env.example`, and the justfile repeats no defaults. The `${VAR:-default}` fallbacks in `docker-compose.yml`, the `Makefile` (`SUPPORTED_VERSIONS`), and the CI matrix still duplicate the version numbers and must be updated by hand.

## Architecture

- **Single `Dockerfile`**, multi-stage: `gosu-builder`, `builder` (rpmbuild of Slurm, `rpmbuild/slurm.rpmmacros`), `lmod-builder`, `spack-builder`, then the runtime stage. Versions come from build args fed by `.env` via `docker-compose.yml`. GPU builds swap `BUILDER_BASE`/`RUNTIME_BASE` to `nvidia/cuda` images and set `GPU_ENABLE`.
- **Roles via entrypoint**: `docker-entrypoint.sh` branches on `$1` (`slurmdbd`, `slurmctld`, `slurmrestd`, `slurmd-cpu`, `slurmd-gpu`) and starts munge first. It handles start ordering (waits on MySQL/slurmdbd/slurmctld), JWT key creation, and `envsubst` of DB credentials into `slurmdbd.conf`.
- **Dynamic workers**: compute nodes run `slurmd -Z` and self-register. Hostnames (`c1`, `c2`, `g1`…) are derived by `detect_replica_number`, which matches the container IP against Compose DNS names `${COMPOSE_PROJECT_NAME}-cpu-worker-N`. Scaling is `docker compose up --scale`, with no node definitions in `slurm.conf`.
- **Compose profiles** are auto-enabled by the justfile/Makefile from `.env`: `ELASTICSEARCH_HOST` set → `monitoring`, `GPU_ENABLE=true` → `gpu`, `OOD_ENABLE=true` → `ondemand`. Running bare `docker compose` skips this logic, so use `just` (or `make`).
- **Config layout** (`config/`): `<major.minor>/slurm.conf` is version-specific (25.11, 26.05); `common/` holds `slurmdbd.conf`, `cgroup.conf`, `gres.conf`, `gres-wsl.conf`, `job_submit.lua`. The Dockerfile selects by `SLURM_VERSION`, falling back to the 26.05 config. `update_slurmfiles.sh` does the same mapping when pushing to a running cluster. Config is baked into the image and persisted in the `etc_slurm` volume, so editing `config/` needs `just update-slurm` or a rebuild with cleared volumes.
- `ood/` holds Open OnDemand config and entrypoint; `examples/jobs/` is copied to `/root/examples` and run by `run_examples.sh`.
- `slurmrestd` API version depends on the Slurm version (v0.0.45 for 26.05, v0.0.44 for 25.11).

## Adding or bumping a Slurm version

The version appears in several places that must stay in sync: `SLURM_VERSION` and `SUPPORTED_VERSIONS` in `.env.example` (the source of truth), `SUPPORTED_VERSIONS` in the `Makefile`, the `${SLURM_VERSION:-...}` defaults in `docker-compose.yml`, the matrix in `.github/workflows/test.yml` (plus `publish.yml`), a new `config/<major.minor>/slurm.conf`, the Dockerfile fallback to `26.05`, and README version mentions.

## CI

`.github/workflows/test.yml` builds the GPU image, then runs the cluster tests per Slurm version (amd64 for all versions, arm64 for the latest only). `publish.yml` pushes images to Docker Hub.
