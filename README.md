# Slurm Docker Cluster

**Slurm Docker Cluster** is a multi-container Slurm cluster designed for rapid
deployment using Docker Compose. This repository simplifies the process of
setting up a robust Slurm environment for development, testing, or lightweight
usage.

## 🏁 Quick Start

**Requirements:**

- [Docker](https://docs.docker.com/get-docker/) with the Compose plugin (`docker compose`) and BuildKit (`docker buildx`)
- [just](https://github.com/casey/just#installation), the task runner used for every command below (a `Makefile` with the same targets is still included)

```bash
git clone https://github.com/acchapm1/slurm-docker-cluster.git
cd slurm-docker-cluster
# No setup needed: defaults come from .env.example. To override one, create a
# .env containing just that line, e.g. echo "CPU_WORKER_COUNT=4" > .env
# (see "Configuration" below).

# Option A: Pull pre-built image from Docker Hub (fastest)
docker pull giovtorres/slurm-docker-cluster:latest
docker tag giovtorres/slurm-docker-cluster:latest slurm-docker-cluster:<SLURM_VERSION>   # default from .env.example

# Option B: Build from source
just build

# Then, start the cluster
just up
```

**Supported Slurm versions:** listed in `SUPPORTED_VERSIONS` in `.env.example`

**Supported architectures (auto-detected):** AMD64, ARM64

### macOS (Colima)

Docker Desktop is not required. [Colima](https://github.com/abiosoft/colima) provides the Docker daemon:

```bash
brew install colima docker docker-compose docker-buildx just
colima start --cpu 4 --memory 8 --disk 60   # the Slurm source build is heavy
```

Homebrew's `docker` formula is only the CLI, so Docker must be told where the
Compose and Buildx plugins live. Add this to `~/.docker/config.json`:

```json
"cliPluginsExtraDirs": ["/opt/homebrew/lib/docker/cli-plugins"]
```

If image pulls fail with `docker-credential-desktop not found`, remove the
leftover `"credsStore": "desktop"` line from the same file.

## 📦 What's Included

**Containers:**

- **mysql** - Job and cluster database
- **slurmdbd** - Database daemon for accounting
- **slurmctld** - Controller for job scheduling
- **slurmrestd** - REST API daemon (HTTP/JSON access)
- **c1, c2** - CPU compute nodes (dynamically scalable)
- **g1** - (optional) GPU compute node with NVIDIA support (dynamically scalable)
- **ondemand** - (optional) Open OnDemand web portal
- **elasticsearch** - (optional) indexing jobs
- **kibana** - (optional) visualization for elasticsearch

**Persistent volumes:**

- Configuration (`etc_slurm`)
- Logs (`var_log_slurm`)
- Job files (`slurm_jobdir`)
- Database (`var_lib_mysql`)
- Authentication (`etc_munge`)
- OOD user home (`home_ood`)
- Extra Lmod modulefiles (`opt_modulefiles`) and Spack installs/modules (`spack_root`)
- Elasticsearch data (`elasticsearch_data`, monitoring profile only)

## 🔧 Configuration

**`.env.example` is the one file to edit for defaults.** It holds the Slurm
version, the list of supported versions, tool versions, credentials, worker
counts, and the optional-feature switches. A local `.env` (git-ignored) only
needs the lines you want to change. Precedence, highest first:

1. A shell variable for one command: `SLURM_VERSION=25.11.8 just build`
2. `.env`
3. `.env.example`

`just` and `make` export `COMPOSE_ENV_FILES=.env.example[,.env]`, so every
`docker compose` call (including the ones inside the test scripts) reads both
files and nothing is repeated in the justfile, Makefile, or `docker-compose.yml`.
CI reads the same file. Common settings:

| Variable | Default | Purpose |
| --- | --- | --- |
| `SLURM_VERSION` | see `.env.example` | Slurm release to build and run |
| `SUPPORTED_VERSIONS` | see `.env.example` | Comma-separated versions used by `just build-all`, `just test-all`, and the CI matrix |
| `LMOD_VERSION` / `SPACK_VERSION` | see `.env.example` | Lmod and Spack releases baked into the image |
| `CPU_WORKER_COUNT` | `2` | CPU workers started by `just up` |
| `ELASTICSEARCH_HOST` | unset | Set to enable the monitoring profile |
| `OOD_ENABLE` / `OOD_PORT` | unset / `8080` | Enable Open OnDemand |
| `GPU_ENABLE` / `GPU_WORKER_COUNT` | unset | Enable NVIDIA GPU workers |
| `SSH_ENABLE` / `SSH_PORT` | `false` / `3022` | SSH into slurmctld with your authorized keys |
| `IS_WSL` | unset | Disable GPU autodetection on WSL |

Compose profiles (`monitoring`, `gpu`, `ondemand`) are switched on
automatically by `just up` from those variables, so use `just` rather than
bare `docker compose`. `docker-compose.yml` has no fallback values for the
versions: running bare `docker compose` without `COMPOSE_ENV_FILES=.env.example`
stops with a message telling you where the defaults live.

`just set-version 25.11.8` changes only the `SLURM_VERSION` line in `.env`
(creating `.env` from `.env.example` if it does not exist) and rejects versions
not listed in `SUPPORTED_VERSIONS`.

## 🖥️ Using the Cluster

```bash
# Access controller
just shell

# Inside controller:
sinfo                          # View cluster status
sbatch --wrap="hostname"       # Submit job
squeue                         # View queue
sacct                          # View accounting

# Or run example jobs
just run-examples
```

## 📈 Scaling

Compute nodes use Slurm's dynamic registration (`slurmd -Z`) and self-register
with sequential hostnames (c1, c2, c3... for CPU; g1, g2... for GPU). Scale up
or down at any time without rebuilding.

### Scale CPU Workers

```bash
# Scale to 5 CPU workers (default is 2)
just scale-cpu-workers 5

# Or set the default count in .env
CPU_WORKER_COUNT=4
just up
```

### Scale GPU Workers

```bash
# Scale to 3 GPU workers (requires GPU_ENABLE=true)
just scale-gpu-workers 3
```

The scale recipes wait for the new workers to take their node names and reach
an up state (up to 120 seconds) instead of sleeping for a fixed time, then
remove stale nodes left behind by workers that were scaled away. Verify with
`just status`.

## 📊 Monitoring

### REST API

Query cluster via REST API (version auto-detected: v0.0.45 for 26.05.x, v0.0.44 for 25.11.x):

```bash
# Get JWT Token
JWT_TOKEN=$(docker exec slurmctld scontrol token 2>&1 | grep "SLURM_JWT=" | cut -d'=' -f2)

# Get nodes
docker exec slurmrestd curl -s -H "X-SLURM-USER-TOKEN: $JWT_TOKEN" \
  http://localhost:6820/slurm/v0.0.45/nodes | jq .nodes

# Get partitions
docker exec slurmrestd curl -s -H "X-SLURM-USER-TOKEN: $JWT_TOKEN" \
  http://localhost:6820/slurm/v0.0.45/partitions | jq .partitions
```

### Elasticsearch and Kibana (Optional)

Enable job completion monitoring and visualization:

```bash
# 1. Setting ELASTICSEARCH_HOST in .env enables the monitoring profile
ELASTICSEARCH_HOST=http://elasticsearch:9200

# 2. Start cluster (monitoring auto-enabled)
just up

# 3. Access Kibana at http://localhost:5601
# After loading, click: Elasticsearch → Index Management → slurm → Discover index

# 4. Query job completions directly
docker exec elasticsearch curl -s "http://localhost:9200/slurm/_search?pretty"

# Test monitoring
just test-monitoring
```

**Indexed data:** Job ID, user, partition, state, times, nodes, exit code

## 🌐 Open OnDemand (Optional)

Enable the [Open OnDemand](https://openondemand.org/) web portal for browser-based cluster access — submit jobs, manage files, and monitor the queue without the command line:

```bash
# Enable in .env
OOD_ENABLE=true

# Build and start (OOD profile auto-enabled)
just build
just up

# Access at http://localhost:8080
# Login: ood@localhost / password

# Test OOD integration
just test-ondemand
```

OOD connects to the Slurm cluster as the `ood` user and shares a home directory
across compute nodes for job I/O. OOD config files live in `ood/`. Changes
require `just rebuild`.

> **Note:** This setup uses Dex with a static password for development
> purposes. See the [OOD authentication docs](https://osc.github.io/ood-documentation/latest/authentication/dex.html).

## 🎮 GPU Support (NVIDIA)

Enable optional NVIDIA GPU support using [NVIDIA's official CUDA base images](https://hub.docker.com/r/nvidia/cuda/tags):

```bash
# 1. One-time host setup (add NVIDIA repo and install nvidia-container-toolkit)
curl -s -L https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo \
  | sudo tee /etc/yum.repos.d/nvidia-container-toolkit.repo
sudo dnf install -y nvidia-container-toolkit
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker

# 2. Enable GPU in .env (uses NVIDIA's official CUDA base images)
GPU_ENABLE=true
BUILDER_BASE=nvidia/cuda:13.1.1-devel-rockylinux9
RUNTIME_BASE=nvidia/cuda:13.1.1-base-rockylinux9

# 3. Build with GPU support
just rebuild

# 4. Verify GPU detection
docker exec g1 nvidia-smi

# Test GPU functionality
just test-gpu
```

> **Note:** GPU testing is not included in CI (GitHub-hosted runners have no GPUs). Run `just test-gpu` manually on a host with an NVIDIA GPU and `nvidia-container-toolkit` installed.

## 📦 Software Installation

[Spack](https://spack.io) is included in the image and integrates with [Lmod](https://lmod.readthedocs.io) so installed packages appear immediately as modules. All nodes share the same Spack and module tree.

```bash
just shell

spack install python@3.14
module avail
module load python/3.14.0
python --version
```

Modules are also available in batch jobs without any extra setup:

```bash
sbatch --wrap="module load python/3.14.0 && python3 --version"
```

To add a custom modulefile outside of Spack, drop a `.lua` file into the `opt_modulefiles` volume — it appears immediately on all nodes without a restart:

```bash
docker exec slurmctld mkdir -p /opt/modulefiles/myapp
docker cp myapp/1.0.lua slurmctld:/opt/modulefiles/myapp/1.0.lua
module avail
```

## 🔄 Cluster Management

Run `just` to list every recipe. Arguments are positional
(`just scale-cpu-workers 4`, not `N=4`).

| Task | Recipes |
| --- | --- |
| Lifecycle | `build`, `build-no-cache`, `up`, `down` (keeps data), `clean` (removes volumes), `rebuild` |
| Inspect | `status`, `jobs`, `shell` (into slurmctld), `logs`, `logs-slurmctld`, `logs-slurmdbd`, `logs-dump` (print once, no follow) |
| Scale | `scale-cpu-workers N`, `scale-gpu-workers N` |
| Config | `update-slurm FILE...` (push `config/` into the running cluster), `reload-slurm` |
| Jobs | `quick-test`, `run-examples` (interactive menu) |
| Versions | `version`, `set-version VER`, `build-all`, `test-all`, `test-version VER` |
| Tests | `test`, `test-monitoring`, `test-gpu`, `test-ondemand` |

The `Makefile` provides the same targets with `make VAR=value` arguments.

## ✅ Testing and CI

The test scripts (`test_cluster.sh` and friends) are bash suites that run
against a live cluster:

```bash
just up && just test     # daemons, accounting, scaling, REST API, JWT, Lmod, Spack
just test-version 25.11.8  # sets the version, starts a clean cluster, tests, and cleans up
just test-all            # every version in SUPPORTED_VERSIONS
```

GitHub Actions (`.github/workflows/test.yml`) runs on every pull request to
`main` and every push to `main`. It builds the GPU image, then builds and tests
the cluster for each supported Slurm version on amd64 (latest version also on
arm64), with and without monitoring, plus an Open OnDemand job. Each CI job
creates `.env` from `.env.example`, so it uses the same defaults as a local
checkout. A new push to a pull request cancels that PR's previous run.
Images are only pushed to Docker Hub when a release is published
(`publish.yml`).

## 🐳 Docker Hub

The upstream project publishes pre-built multi-arch images (amd64 + arm64) on each [GitHub release](https://github.com/giovtorres/slurm-docker-cluster/releases). This fork builds from source with `just build`:

```bash
# CPU images
docker pull giovtorres/slurm-docker-cluster:latest
docker pull giovtorres/slurm-docker-cluster:26.05.5          # latest build for this Slurm version
docker pull giovtorres/slurm-docker-cluster:26.05.5-2.1.0   # pinned to a specific release

# GPU images (built on nvidia/cuda base)
docker pull giovtorres/slurm-docker-cluster:latest-gpu
docker pull giovtorres/slurm-docker-cluster:26.05.5-gpu
docker pull giovtorres/slurm-docker-cluster:26.05.5-gpu-2.1.0
```

## ⚙️ Advanced

### Version Management

```bash
just set-version 25.11.8   # Switch Slurm version (edits only SLURM_VERSION in .env)
just rebuild               # Rebuild and restart on that version
just version               # Show current version
just build-all             # Build every version in SUPPORTED_VERSIONS
just test-all              # Test every version in SUPPORTED_VERSIONS
SLURM_VERSION=25.11.8 just build   # One-off, without touching .env
```

To add or bump a version, update `SLURM_VERSION` and `SUPPORTED_VERSIONS` in
`.env.example` and, for a new minor release, add
`config/<major.minor>/slurm.conf`. The justfile, Makefile, Compose file, and CI
(test matrix and image publishing) all read `.env.example`, so nothing else
needs editing.

### Configuration Updates

```bash
# Live edit (persists across restarts)
docker exec -it slurmctld vi /etc/slurm/slurm.conf
just reload-slurm

# Push local changes
vi config/26.05/slurm.conf
just update-slurm slurm.conf

# Permanent changes
just rebuild
```

### Multi-Architecture Builds

```bash
# Cross-platform build (uses QEMU emulation); versions come from .env.example
set -a; source .env.example; set +a
docker buildx build --platform linux/arm64 \
  --build-arg SLURM_VERSION --build-arg LMOD_VERSION --build-arg SPACK_VERSION \
  --load -t slurm-docker-cluster:$SLURM_VERSION .
```

### Windows subsystem for Linux

Slurm's NVIDIA GPU autodetection doesn't currently work in WSL. To workaround this issue set `IS_WSL=true` in `.env`. The docker images will need to be rebuilt after setting this.

## 📚 Documentation

- **Commands:** Run `just` to list all available commands
- **Examples:** Job scripts in `examples/` directory

## 🤝 Contributing

Contributions are welcomed! Fork this repo, create a branch, and submit a pull request.

## 📄 License

This project is licensed under the [MIT License](LICENSE).
