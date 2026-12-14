# Slurm Docker Cluster - task runner (justfile equivalent of the Makefile)
#
# Usage: `just` lists recipes. Positional args replace make's VAR=value:
#   make scale-cpu-workers N=3        ->  just scale-cpu-workers 3
#   make set-version VER=25.11.8      ->  just set-version 25.11.8
#   make update-slurm FILES="a b"     ->  just update-slurm slurm.conf slurmdbd.conf

set shell := ["bash", "-euo", "pipefail", "-c"]
# Load .env so ELASTICSEARCH_HOST / GPU_ENABLE / OOD_ENABLE are visible below.
set dotenv-load := true

# All defaults live in .env.example (the one file to edit). A local .env only
# holds overrides, and a shell variable beats both: SLURM_VERSION=25.11.8 just build
#
# COMPOSE_ENV_FILES makes Compose read .env.example first, then .env on top. It is
# exported so every `docker compose` call, including the bare ones inside the
# test_*.sh scripts, uses the same defaults and project name.
export COMPOSE_ENV_FILES := ".env.example" + (if path_exists(".env") == "true" { ",.env" } else { "" })
compose := "docker compose"

# Versions covered by build-all / test-all (SUPPORTED_VERSIONS in .env.example, comma-separated)
supported_versions := `grep '^SUPPORTED_VERSIONS=' .env.example | cut -d= -f2 | tr , ' '`

# Default Slurm version
default_version := `grep '^SLURM_VERSION=' .env.example | cut -d= -f2`

# CPU workers started by `up` (default from .env.example, override in .env)
cpu_workers := env("CPU_WORKER_COUNT", `grep '^CPU_WORKER_COUNT=' .env.example | cut -d= -f2`)

# Seconds to wait for nodes to register before giving up
ready_timeout := "120"

# Compose profiles are auto-enabled from .env, same as the Makefile
profiles := (if env("ELASTICSEARCH_HOST", "") != "" { "--profile monitoring " } else { "" }) + (if env("GPU_ENABLE", "") == "true" { "--profile gpu " } else { "" }) + (if env("OOD_ENABLE", "") == "true" { "--profile ondemand " } else { "" })

# Default: list available recipes
default:
  @just --list

# ---------------------------------------------------------------- Cluster

# Build Docker images
build:
  {{compose}} --progress plain build

# Build Docker images without cache
build-no-cache:
  {{compose}} --progress plain build --no-cache

# Start containers (profiles auto-enabled from .env)
up:
  {{compose}} {{profiles}} up -d

# Stop containers
down:
  {{compose}} {{profiles}} down

# Remove containers and volumes
clean:
  {{compose}} {{profiles}} down -v

# Clean, rebuild, start, and show status
rebuild: clean build up status

# Scale CPU workers (usage: just scale-cpu-workers 3)
scale-cpu-workers n:
  @just _scale cpu-worker c "" {{n}}

# Scale GPU workers (usage: just scale-gpu-workers 2)
scale-gpu-workers n:
  @just _scale gpu-worker g "--profile gpu " {{n}}

# Scale a worker service, then delete stale dynamic nodes from Slurm
[private]
_scale service prefix extra_profile n:
  #!/usr/bin/env bash
  set -euo pipefail
  {{compose}} {{extra_profile}}{{profiles}} up -d --scale {{service}}={{n}} --no-recreate
  echo "Waiting for {{n}} {{service}}(s) to take their node names..."
  # Containers rename themselves ({{prefix}}N) in the entrypoint, so wait for that first.
  deadline=$((SECONDS + {{ready_timeout}}))
  while :; do
    live=$({{compose}} {{extra_profile}}{{profiles}} ps {{service}} -q 2>/dev/null \
      | while read -r cid; do docker exec "$cid" hostname 2>/dev/null; done | sort)
    named=$(grep -c -E '^{{prefix}}[0-9]+$' <<<"$live" || true)
    [ "$named" -eq {{n}} ] && break
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "Warning: only $named of {{n}} workers named after {{ready_timeout}}s" >&2
      break
    fi
    sleep 2
  done
  just _wait-nodes "$live" || echo "Warning: continuing with nodes not yet ready" >&2
  registered=$(docker exec slurmctld scontrol show nodes 2>/dev/null \
    | grep -o 'NodeName={{prefix}}[0-9]*' | cut -d= -f2 | sort || true)
  stale=$(comm -23 <(echo "$registered") <(echo "$live") | paste -sd, -)
  if [ -n "$stale" ]; then
    echo "Removing stale dynamic nodes: $stale"
    docker exec slurmctld scontrol delete nodename="$stale"
  fi
  docker exec slurmctld sinfo

# ------------------------------------------------------------ Quick commands

# Show cluster status
status:
  @echo "=== Containers ==="
  @{{compose}} ps
  @echo ""
  @echo "=== Cluster ==="
  @docker exec slurmctld sinfo 2>/dev/null || echo "Not ready"

# View job queue
jobs:
  docker exec slurmctld squeue

# Show all container logs (follows)
logs:
  {{compose}} logs -f

# Dump all container logs once without following (for CI failure output)
logs-dump:
  {{compose}} logs --no-color

# Show slurmctld logs (follows)
logs-slurmctld:
  {{compose}} logs -f slurmctld

# Show slurmdbd logs (follows)
logs-slurmdbd:
  {{compose}} logs -f slurmdbd

# Open a shell in slurmctld
shell:
  docker exec -it slurmctld bash

# ------------------------------------------------------ Config management

# Push config files into the running cluster (usage: just update-slurm slurm.conf slurmdbd.conf)
update-slurm +files:
  ./update_slurmfiles.sh {{files}}

# Reload Slurm config without restart (after live editing)
reload-slurm:
  @echo "Reloading Slurm configuration..."
  docker exec slurmctld scontrol reconfigure
  @echo "✓ Configuration reloaded"

# ------------------------------------------------------------ Testing

# Run main test suite (cluster must be running)
test:
  ./test_cluster.sh

# Run monitoring profile test suite
test-monitoring:
  ./test_monitoring.sh

# Run GPU profile test suite
test-gpu:
  ./test_gpu.sh

# Run Open OnDemand profile test suite
test-ondemand:
  ./test_ondemand.sh

# Submit a quick test job
quick-test:
  docker exec slurmctld bash -c "cd /data && sbatch --wrap='hostname' && sleep 3 && squeue && cat slurm-*.out 2>/dev/null | tail -5"

# Run example jobs
run-examples:
  ./run_examples.sh

# ------------------------------------------------------ Multi-version support

# Show current Slurm version
version:
  #!/usr/bin/env bash
  if [ -f .env ]; then
    grep SLURM_VERSION .env || echo "SLURM_VERSION not set (default: {{default_version}})"
  else
    echo "No .env file found (default: {{default_version}})"
  fi

# Set Slurm version in .env (other .env settings are preserved)
set-version ver: (_check-version ver)
  @just _write-version {{ver}}
  @echo "✓ Set SLURM_VERSION={{ver}} in .env"
  @echo "Run 'just rebuild' to rebuild with this version"

# Build images for all supported versions
build-all:
  #!/usr/bin/env bash
  set -euo pipefail
  echo "Building all supported Slurm versions..."
  for v in {{supported_versions}}; do
    printf '\n========================================\nBuilding Slurm %s\n========================================\n' "$v"
    SLURM_VERSION=$v {{compose}} build
    echo "✓ Built slurm-docker-cluster:$v"
  done
  printf '\n========================================\n✓ All versions built successfully\n========================================\n'
  docker images | grep slurm-docker-cluster

# Test one version: set it, clean, start, test, clean (usage: just test-version 25.11.8)
# The cluster is torn down on exit even if a step fails; on failure the last
# 100 log lines are printed first so the cause is not lost with the containers.
test-version ver: (_check-version ver)
  #!/usr/bin/env bash
  set -euo pipefail
  printf '========================================\nTesting Slurm %s\n========================================\n' "{{ver}}"
  just _write-version {{ver}}
  just clean
  cleanup() {
    status=$?
    trap - EXIT
    if [ "$status" -ne 0 ]; then
      echo "✗ Slurm {{ver}} failed (exit $status). Last 100 log lines:" >&2
      {{compose}} logs --no-color --tail 100 >&2 || true
    fi
    echo "Cleaning up..."
    just clean >/dev/null 2>&1 || true
    exit "$status"
  }
  trap cleanup EXIT
  echo "Starting cluster with Slurm {{ver}}..."
  {{compose}} up -d
  echo "Waiting for {{cpu_workers}} CPU node(s) to register..."
  just _wait-nodes "$(seq -f 'c%g' 1 {{cpu_workers}})"
  echo "Running test suite..."
  ./test_cluster.sh
  echo ""
  echo "✓ Slurm {{ver}} tests completed"

# Run the test suite against all supported versions
test-all:
  #!/usr/bin/env bash
  set -euo pipefail
  echo "Testing all supported Slurm versions: {{supported_versions}}"
  for v in {{supported_versions}}; do
    just test-version "$v"
  done
  printf '\n========================================\n✓ All version tests passed!\n========================================\n'

# Poll slurmctld until every named node is up (usage: just _wait-nodes "c1 c2" [secs])
[private]
_wait-nodes names secs=ready_timeout:
  #!/usr/bin/env bash
  set -uo pipefail
  # Callers may pass newline-separated names (e.g. from seq); join them so the
  # value stays on one line when just pastes it into this script.
  [ -z "{{replace(names, "\n", " ")}}" ] && exit 0
  want=$(printf '%s\n' {{replace(names, "\n", " ")}} | sort -u)
  deadline=$((SECONDS + {{secs}}))
  while :; do
    # %t is the compact state; a trailing * means slurmctld cannot reach the node.
    ready=$(docker exec slurmctld sinfo -h -N -o '%N %t' 2>/dev/null \
      | awk '$2 ~ /^(idle|mix|alloc|comp)$/ {print $1}' | sort -u)
    missing=$(comm -23 <(echo "$want") <(echo "$ready") | paste -sd' ' -)
    if [ -z "$missing" ]; then
      echo "✓ Nodes ready: $(echo $want)"
      exit 0
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "Error: nodes not ready after {{secs}}s: $missing" >&2
      exit 1
    fi
    sleep 2
  done

# Fail unless ver is one of supported_versions
[private]
_check-version ver:
  #!/usr/bin/env bash
  for v in {{supported_versions}}; do [ "$v" = "{{ver}}" ] && exit 0; done
  echo "Error: unsupported version '{{ver}}'. Supported: {{supported_versions}}" >&2
  exit 1

# Set SLURM_VERSION in .env in place. A new .env is seeded from .env.example so
# COMPOSE_PROJECT_NAME and friends exist (bare `docker compose` in test scripts needs them).
[private]
_write-version ver:
  #!/usr/bin/env bash
  set -euo pipefail
  [ -f .env ] || cp .env.example .env
  if [ -f .env ] && grep -q '^SLURM_VERSION=' .env; then
    sed -i.bak 's/^SLURM_VERSION=.*/SLURM_VERSION={{ver}}/' .env && rm -f .env.bak
  else
    echo "SLURM_VERSION={{ver}}" >> .env
  fi
