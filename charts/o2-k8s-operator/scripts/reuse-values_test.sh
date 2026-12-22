#!/usr/bin/env bash
# Checks that `helm upgrade --reuse-values` from chart 0.1.2 renders. Helm then renders the new templates against
# the previous release's values, so keys added since 0.1.2 are absent and an explicit null for one reaches the
# schema. This renders a copy of the chart without those keys, as Helm does. Needs helm and mikefarah yq v4.
# Usage: scripts/reuse-values_test.sh
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

previous="${work}/o2-k8s-operator"
cp -R "$chart" "$previous"
yq -i 'del(.config.concurrency.statusPage, .config.concurrency.statusPageDomain)' "${previous}/values.yaml"

# render NAME ARGS...: renders the ConfigMap after a reused upgrade into $work/NAME.yaml, or records why it failed.
render() {
  local name="$1"
  shift
  if ! helm template o2-k8s-operator "$previous" --namespace o2operator --show-only templates/configmap.yaml \
    --set 'config.allowedEndpoints={https://openobserve.example.com}' "$@" > "${work}/${name}.yaml" 2> "${work}/${name}.err"; then
    fail "${name}: the upgrade does not render: $(tr '\n' ' ' < "${work}/${name}.err")"
    return 1
  fi
}

# expect NAME KEY VALUE: the rendered ConfigMap sets KEY to VALUE exactly once.
expect() {
  local got count
  got="$(K="$2" yq '.data[strenv(K)]' "${work}/$1.yaml")"
  count="$(grep -c "^  \"\{0,1\}$2\"\{0,1\}:" "${work}/$1.yaml" || true)"
  [[ "$got" == "$3" && "$count" == 1 ]] || fail "$1: $2 is ${got} (${count} times), want $3 once"
}

if render absent; then
  expect absent STATUSPAGE_CONTROLLER_CONCURRENCY 1
  expect absent STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY 1
fi
if render null --set config.concurrency.statusPage=null --set config.concurrency.statusPageDomain=null; then
  expect null STATUSPAGE_CONTROLLER_CONCURRENCY 1
  expect null STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY 1
fi
if render parent-null --set config.concurrency=null; then
  expect parent-null ALERT_CONTROLLER_CONCURRENCY 1
  expect parent-null STATUSPAGE_CONTROLLER_CONCURRENCY 1
fi
if render set --set config.concurrency.statusPage=4; then
  expect set STATUSPAGE_CONTROLLER_CONCURRENCY 4
  expect set STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY 1
fi
# Chart 0.1.2 passed these names through config.extraEnv, which overrides config.concurrency, verbatim.
if render legacy --set config.extraEnv.STATUSPAGE_CONTROLLER_CONCURRENCY=3 \
  --set-string config.extraEnv.STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY=05; then
  expect legacy STATUSPAGE_CONTROLLER_CONCURRENCY 3
  expect legacy STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY 05
fi
if render legacy-set --set config.extraEnv.STATUSPAGE_CONTROLLER_CONCURRENCY=3 --set config.concurrency.statusPage=2 \
  --set config.concurrency.statusPageDomain=4; then
  expect legacy-set STATUSPAGE_CONTROLLER_CONCURRENCY 3
  expect legacy-set STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY 4
fi

if ((failures)); then
  exit 1
fi
echo "reuse-values_test: ok"
