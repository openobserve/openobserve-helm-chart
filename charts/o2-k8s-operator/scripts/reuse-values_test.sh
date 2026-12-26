#!/usr/bin/env bash
# Checks that `helm upgrade --reuse-values` from chart 0.1.2 renders. Helm then renders the new templates against
# the previous release's values, so keys added since 0.1.2 are absent and an explicit null for one reaches the
# schema. This renders a copy of the chart without those keys, as Helm does, then upgrades a stored release with
# Helm's memory driver, running UPGRADING.md's documented removal of stored overrides. Needs helm and mikefarah yq v4.
# Usage: scripts/reuse-values_test.sh
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
discovery=""
trap '[[ -n "$discovery" ]] && kill "$discovery" 2> /dev/null; rm -rf "$work"' EXIT
failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

previous="${work}/o2-k8s-operator"
cp -R "$chart" "$previous"
yq -i 'del(.config.concurrency.statusPage, .config.concurrency.statusPageDomain, .config.statusReadback,
  .webhook.validateQueries)' "${previous}/values.yaml"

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
  expect absent STATUS_READBACK_ENABLED true
  expect absent STATUS_READBACK_INTERVAL_SECONDS 300
  expect absent VALIDATE_QUERIES true
fi
# Chart 0.6.0 added these; a reused upgrade that sets one keeps the operator default for the others.
if render readback --set config.statusReadback.enabled=false --set config.statusReadback.intervalSeconds=0; then
  expect readback STATUS_READBACK_ENABLED false
  expect readback STATUS_READBACK_INTERVAL_SECONDS 0
  expect readback VALIDATE_QUERIES true
fi
if render validate --set webhook.validateQueries=false; then
  expect validate VALIDATE_QUERIES false
  expect validate STATUS_READBACK_ENABLED true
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
# A null status page entry in extraEnv is dropped, so the concurrency value applies again; the other entry stays.
legacy_workers="${work}/legacy-workers.yaml"
printf '%s\n' 'config:' '  extraEnv:' '    STATUSPAGE_CONTROLLER_CONCURRENCY: "3"' \
  '    STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY: "05"' > "$legacy_workers"
if render legacy-workers-null -f "$legacy_workers" --set config.extraEnv.STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY=null \
  --set config.concurrency.statusPageDomain=4; then
  expect legacy-workers-null STATUSPAGE_CONTROLLER_CONCURRENCY 3
  expect legacy-workers-null STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY 4
fi
# A --set null of a key the stored chart lacked reaches the schema and the template, which must give the defaults.
if render readback-null --set config.statusReadback.enabled=null --set config.statusReadback.intervalSeconds=null \
  --set webhook.validateQueries=null; then
  expect readback-null STATUS_READBACK_ENABLED true
  expect readback-null STATUS_READBACK_INTERVAL_SECONDS 300
  expect readback-null VALIDATE_QUERIES true
fi
if render readback-parent-null --set config.statusReadback=null; then
  expect readback-parent-null STATUS_READBACK_ENABLED true
  expect readback-parent-null STATUS_READBACK_INTERVAL_SECONDS 300
fi
# Chart 0.5.0 accepted the 0.6.0 settings in config.extraEnv; a stored entry still renders and wins, written once.
# The stored entries come from a file: Helm applies --set-string after --set, so a later --set null would not win.
legacy="${work}/legacy-values.yaml"
printf '%s\n' 'config:' '  extraEnv:' '    VALIDATE_QUERIES: "false"' '    STATUS_READBACK_INTERVAL_SECONDS: "60"' \
  '    STATUSPAGE_CONTROLLER_CONCURRENCY: "3"' '    FOO: bar' > "$legacy"
if render legacy-live -f "$legacy"; then
  expect legacy-live VALIDATE_QUERIES false
  expect legacy-live STATUS_READBACK_INTERVAL_SECONDS 60
  expect legacy-live STATUS_READBACK_ENABLED true
  expect legacy-live STATUSPAGE_CONTROLLER_CONCURRENCY 3
  expect legacy-live FOO bar
fi
# The template drops a null extraEnv entry; under --reuse-values Helm keeps a stored one (see the stored release below).
if render legacy-live-cleared -f "$legacy" --set config.extraEnv.VALIDATE_QUERIES=null --set webhook.validateQueries=false \
  --set config.extraEnv.STATUS_READBACK_INTERVAL_SECONDS=null --set config.extraEnv.STATUSPAGE_CONTROLLER_CONCURRENCY=null; then
  expect legacy-live-cleared VALIDATE_QUERIES false
  expect legacy-live-cleared STATUS_READBACK_INTERVAL_SECONDS 300
  expect legacy-live-cleared STATUSPAGE_CONTROLLER_CONCURRENCY 1
  expect legacy-live-cleared FOO bar
fi
if render legacy-live-reset -f "$legacy" --set config.extraEnv.VALIDATE_QUERIES=null; then
  expect legacy-live-reset VALIDATE_QUERIES true
fi
# A null extraEnv entry is dropped before the reserved-name check, so it never refuses the upgrade.
reserved="${work}/reserved-values.yaml"
printf '%s\n' 'config:' '  extraEnv:' '    CLUSTER_NAME: stored' > "$reserved"
if render reserved-null -f "$reserved" --set config.extraEnv.CLUSTER_NAME=null; then
  [[ "$(yq '.data | has("CLUSTER_NAME")' "${work}/reserved-null.yaml")" == false ]] ||
    fail "reserved-null: a null extraEnv CLUSTER_NAME is written"
fi

# A real stored release, upgraded by Helm itself: the memory driver loads it and fakes every write, and the discovery
# reads an upgrade makes go to a local stub, so no cluster is needed or touched.
python3 -I -c '
import http.server, json, sys
body = {"/version": {"major": "1", "minor": "30", "gitVersion": "v1.30.0"},
        "/api": {"kind": "APIVersions", "versions": ["v1"]},
        "/apis": {"kind": "APIGroupList", "apiVersion": "v1", "groups": []},
        "/api/v1": {"kind": "APIResourceList", "groupVersion": "v1", "resources": []}}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = body.get(self.path.split("?")[0])
        self.send_response(200 if b else 404)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(b or {}).encode())
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(s.server_port))
s.serve_forever()
' "${work}/port.tmp" &
discovery=$!
disown "$discovery"
for _ in $(seq 50); do [[ -s "${work}/port.tmp" ]] && break; sleep 0.1; done
[[ -s "${work}/port.tmp" ]] || { echo "FAIL the discovery stub did not start" >&2; exit 1; }
mv "${work}/port.tmp" "${work}/port"
printf '%s\n' 'apiVersion: v1' 'kind: Config' 'clusters: [{name: stub, cluster: {server: "http://127.0.0.1:'"$(cat "${work}/port")"'"}}]' \
  'contexts: [{name: stub, context: {cluster: stub, user: stub}}]' 'users: [{name: stub, user: {}}]' 'current-context: stub' \
  > "${work}/kubeconfig"
chmod 600 "${work}/kubeconfig"
stored="${work}/stored.json"
printf '%s\n' 'config:' '  allowedEndpoints: [https://openobserve.example.com]' '  extraEnv:' '    VALIDATE_QUERIES: "false"' \
  '    STATUS_READBACK_INTERVAL_SECONDS: "60"' '    STATUS_READBACK_ENABLED: "false"' '    FOO: bar' > "${work}/stored-config.yaml"
release_of() {
  CFG="$1" VALS="${previous}/values.yaml" yq -n -o=json '[{"name": "o2-k8s-operator", "namespace": "o2operator",
    "version": 1, "info": {"status": "deployed"}, "manifest": "",
    "chart": {"metadata": {"apiVersion": "v2", "name": "o2-k8s-operator", "version": "0.5.0", "appVersion": "v2.4.0"},
      "values": load(strenv(VALS))}, "config": load(strenv(CFG))}]'
}
release_of "${work}/stored-config.yaml" > "$stored"

# upgrade NAME RELEASE ARGS...: the ConfigMap that helm upgrade of RELEASE to this chart renders into $work/NAME.yaml.
upgrade() {
  local name="$1" release="$2"
  shift 2
  if ! KUBECONFIG="${work}/kubeconfig" HELM_DRIVER=memory HELM_MEMORY_DRIVER_DATA="$release" helm upgrade o2-k8s-operator "$chart" -n o2operator \
    --dry-run=client "$@" > "${work}/${name}.out" 2> "${work}/${name}.err"; then
    fail "${name}: the upgrade does not render: $(tr '\n' ' ' < "${work}/${name}.err")"
    return 1
  fi
  awk '/^MANIFEST:/{f=1;next} /^NOTES:/{f=0} f' "${work}/${name}.out" | yq 'select(.kind == "ConfigMap")' > "${work}/${name}.yaml"
}
# Helm keeps the stored entries under --reuse-values, null or not, which is why UPGRADING.md does not offer it.
if upgrade stored-reuse "$stored" --reuse-values --set config.extraEnv.VALIDATE_QUERIES=null \
  --set config.extraEnv.STATUS_READBACK_ENABLED=null --set config.statusReadback.enabled=true; then
  expect stored-reuse VALIDATE_QUERIES false
  expect stored-reuse STATUS_READBACK_ENABLED false
fi

# documented FIRST: the 0.6.0 notes' command starting FIRST, continuation lines joined, read as data and never run.
notes060="$(awk '/^### o2-k8s-operator 0.6.0 /{f=1;next} f&&/^##/{exit} f' "${chart}/../../UPGRADING.md" | sed 's/^ *//')"
documented() {
  awk -v h="$1" 'index($0, h) == 1 {f=1} f{print} f&&!/\\$/{exit}' <<< "$notes060" | sed 's/\\$//' | tr '\n' ' '
}
# flags COMMAND: the flags of a documented upgrade after its fixed head, or nothing and a failure for any other token.
flags() {
  local -a tokens out=()
  local i=8
  read -ra tokens <<< "$1"
  [[ "${tokens[*]:0:8}" == "helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 -n o2operator" ]] ||
    { fail "UPGRADING.md removal is not an upgrade of o2-k8s-operator to 0.6.0 in o2operator: $1"; return 1; }
  while ((i < ${#tokens[@]})); do
    case "${tokens[i]}" in
      --reset-then-reuse-values | --reset-values) out+=("${tokens[i]}") i=$((i + 1)) ;;
      --set) [[ "${tokens[i + 1]:-}" =~ ^config\.extraEnv\.[A-Z_]+=null$ ]] || { fail "UPGRADING.md removal sets ${tokens[i + 1]:-}"; return 1; }
        out+=(--set "${tokens[i + 1]}") i=$((i + 2)) ;;
      -f) [[ "${tokens[i + 1]:-}" == o2-values.yaml ]] || { fail "UPGRADING.md removal reads ${tokens[i + 1]:-}"; return 1; }
        out+=(-f "${work}/o2-values.yaml") i=$((i + 2)) ;;
      *) fail "UPGRADING.md removal has an unexpected token ${tokens[i]}"; return 1 ;;
    esac
  done
  printf '%s\n' "${out[@]}"
}
# removed NAME: the documented removal left the chart's defaults, written once, and every other stored value.
removed() {
  expect "$1" VALIDATE_QUERIES true
  expect "$1" STATUS_READBACK_INTERVAL_SECONDS 300
  expect "$1" "STATUS_READBACK_ENABLED" "$2"
  expect "$1" FOO bar
  expect "$1" O2_ALLOWED_ENDPOINTS https://openobserve.example.com
}
reset_cmd="$(documented 'helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 -n o2operator --reset-then-reuse-values')"
if reset_flags="$(flags "$reset_cmd")" && [[ -n "$reset_flags" ]]; then
  reset_args=()
  while IFS= read -r arg; do reset_args+=("$arg"); done <<< "$reset_flags"
  upgrade stored-reset "$stored" "${reset_args[@]}" && removed stored-reset true
  # The rollback step adds its flag to the same upgrade, and the removed entry no longer overrides it.
  upgrade stored-rollback "$stored" "${reset_args[@]}" --set config.statusReadback.enabled=false && removed stored-rollback false
else
  fail "UPGRADING.md 0.6.0 notes have no --reset-then-reuse-values removal"
fi
# The fallback for an older Helm: the documented export, the documented yq edit, then the documented upgrade.
export_cmd="$(documented 'helm get values o2-k8s-operator -n o2operator -o yaml > o2-values.yaml')"
edit="$(sed -n "s/^yq -i '\(.*\)' o2-values.yaml\$/\1/p" <<< "$notes060" | head -n 1)"
file_cmd="$(documented 'helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 -n o2operator --reset-values')"
if [[ -n "$export_cmd" && -n "$edit" ]] && file_flags="$(flags "$file_cmd")" && [[ -n "$file_flags" ]]; then
  KUBECONFIG="${work}/kubeconfig" HELM_DRIVER=memory HELM_MEMORY_DRIVER_DATA="$stored" helm get values o2-k8s-operator -n o2operator -o yaml \
    > "${work}/o2-values.yaml"
  yq -i "$edit" "${work}/o2-values.yaml"
  file_args=()
  while IFS= read -r arg; do file_args+=("$arg"); done <<< "$file_flags"
  upgrade stored-exported "$stored" "${file_args[@]}" && removed stored-exported true
else
  fail "UPGRADING.md 0.6.0 notes have no export, yq edit and --reset-values upgrade for an older Helm"
fi
# A numeric interval stored by chart 0.5.0 comes back from the release as float64 and must not render as 1e+06.
printf '%s\n' 'config:' '  extraEnv:' '    STATUS_READBACK_INTERVAL_SECONDS: 1000000' > "${work}/stored-number.yaml"
release_of "${work}/stored-number.yaml" > "${work}/stored-number.json"
if upgrade stored-number "${work}/stored-number.json" --reuse-values; then
  expect stored-number STATUS_READBACK_INTERVAL_SECONDS 1000000
fi

if ((failures)); then
  exit 1
fi
echo "reuse-values_test: ok"
