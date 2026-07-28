#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
image=${IMAGE_NAME:-checkpoint-storm-lab:test}
container_name="checkpoint-storm-lab-test-$$"
test_port=${CONTAINER_TEST_PORT:-18162}

cleanup() {
  docker rm --force "$container_name" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

docker build --tag "$image" "$repo_dir"

image_user=$(docker image inspect "$image" --format '{{.Config.User}}')
[ "$image_user" = 'lab' ]

docker run --rm "$image" -Json |
  jq -e '.meta.language == "PowerShell" and (.strategies | length) == 4' >/dev/null

docker run --detach --name "$container_name" --publish "$test_port:8080" "$image" >/dev/null

attempt=0
until curl --fail --silent "http://127.0.0.1:$test_port/health" >/dev/null 2>&1; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 80 ]; then
    docker logs "$container_name"
    exit 1
  fi
  sleep 0.5
done

curl --fail --silent "http://127.0.0.1:$test_port/api/simulate" |
  jq -e '.diagnosis.synchronized_peak_queue_mb > 1000' >/dev/null

printf '%s\n' 'production container checks passed'
