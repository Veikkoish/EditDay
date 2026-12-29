#!/usr/bin/env bash
# Tries the server and install.sh on throwaway Linux machines in Docker (which must be running; it fetches the system images).
#   run.sh [image…]      default: debian:13 ubuntu:24.04
# Not covered: a real Tailscale, an encrypted disk, a reboot.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
[ $# -gt 0 ] || set -- debian:13 ubuntu:24.04
folder="$(mktemp -d)"
machines=()
trap 'docker rm -f "${machines[@]}" >/dev/null 2>&1; rm -rf "$folder"' EXIT

try() {
  local os="$1" name="$2"
  docker build -q --build-arg OS="$os" -t "$name" - <"$here/Dockerfile" >/dev/null || { echo "FAIL cannot build $os"; return; }
  docker run -d --name "$name" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp --network none "$name" >/dev/null || { echo "FAIL cannot start $os"; return; }
  COPYFILE_DISABLE=1 tar -C "$repo" --exclude __pycache__ -cf - server scripts/server-test.sh |
    docker exec -i "$name" sh -c 'mkdir /repo && tar -xf - -C /repo --no-same-owner 2>/dev/null; ln -s /repo/server /src; chmod -R a+rX /repo'
  for _ in $(seq 50); do docker exec "$name" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 0.2; done
  docker exec -u tester "$name" /repo/scripts/server-test.sh || echo "FAIL server tests"
  docker exec -i "$name" bash -s <"$here/machine.sh"
  echo "done $os"
}

for os in "$@"; do
  name="editday-try-${os//[^a-z0-9]/-}"
  machines+=("$name")
  docker rm -f "$name" >/dev/null 2>&1
  try "$os" "$name" >"$folder/$name" 2>&1 &
done
wait
cat "$folder"/*
[ "$(grep -h '^done ' "$folder"/* | wc -l)" -eq $# ] && ! grep -q '^FAIL' "$folder"/*
