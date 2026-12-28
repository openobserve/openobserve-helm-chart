#!/usr/bin/env bash
# Checks that the documented uninstall and CRD adoption commands cover exactly the chart's CRDs, and that the documented
# installs and upgrades, read as data and never run, render the operator they promise. Needs helm and mikefarah yq v4.
# Usage: scripts/docs_test.sh
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
readme="${chart}/README.md"
upgrading="${chart}/../../UPGRADING.md"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

want="$(sed -n 's/^  name: \([a-z]*\)\.openobserve\.ai$/\1/p' "${chart}"/templates/crds/*.yaml | sort)"
[[ "$(wc -l <<< "$want" | tr -d ' ')" == "$(find "${chart}/templates/crds" -name '*.yaml' | wc -l | tr -d ' ')" ]] ||
  fail "could not read every CRD name from templates/crds"
[[ "$(sort -u <<< "$want")" == "$want" ]] || fail "two templates in templates/crds define the same CRD"

# UPGRADING.md: the adoption loop names every chart CRD and nothing else.
loop="$(awk '/^# let Helm adopt/{f=1} f{print} f&&/; do$/{exit}' "$upgrading" | sed -n '/^for kind in/,$p')"
adopted="$(sed -e 's/^for kind in//' -e 's/; do$//' -e 's/\\$//' <<< "$loop" | tr -s ' ' '\n' | sed '/^$/d' | sort)"
[[ "$adopted" == "$want" ]] || fail "UPGRADING.md adopts $(diff <(echo "$want") <(echo "$adopted") | grep '^[<>]' | tr '\n' ' ')"
grep -q 'Helm release $owner owns it' "$upgrading" || fail "UPGRADING.md adoption loop does not skip CRDs another release owns"

# README.md: the uninstall deletes every kind, Configs last, before helm uninstall.
block="$(awk '/^## Uninstall/{f=1} f&&/^```bash/{g=1;next} g&&/^```/{exit} g{print}' "$readme")"
deletes="$(grep '^kubectl delete ' <<< "$block")"
deleted="$(grep -o '[a-z]*\.openobserve\.ai' <<< "$deletes" | sed 's/\.openobserve\.ai$//' | sort)"
[[ "$deleted" == "$want" ]] || fail "README.md uninstall deletes $(diff <(echo "$want") <(echo "$deleted") | grep '^[<>]' | tr '\n' ' ')"
[[ "$(tail -n 1 <<< "$deletes")" == "kubectl delete configs.openobserve.ai --all -A" ]] ||
  fail "README.md uninstall does not delete Configs last"
[[ "$(grep -v '^$' <<< "$block" | tail -n 1)" == "helm uninstall o2-k8s-operator --namespace o2operator" ]] ||
  fail "README.md uninstall does not end with helm uninstall"
grep -q '^kubectl get .*app.kubernetes.io/part-of=o2-k8s-operator' <<< "$block" ||
  fail "README.md uninstall does not check that only Configs remain"

# Each pair is "dependent dependency": the dependent is deleted by an earlier command than what it refers to.
step() { grep -n "[ ,]$1\.openobserve\.ai[ ,]" <<< "$deletes" | cut -d: -f1; }
for edge in "statuspagedomains statuspages" "statuspages synthetics" "compositealerts alerts" "downtimes alerts" \
  "alerts destinations" "destinations alerttemplates"; do
  read -r dependent dependency <<< "$edge"
  [[ "$(step "$dependent")" -lt "$(step "$dependency")" ]] ||
    fail "README.md uninstall deletes ${dependency} no later than ${dependent}, which refers to it"
done

# Secret-namespace guidance covers namespaces whose resources read their own Secrets, such as users of a shared Config.
production="${chart}/values-production.yaml"
for term in allowedNamespaces Synthetic OncallTeam tokenSecretRef "StatusPage passwordSecretRef" "Destination headersFrom"; do
  grep -q "$term" "$production" || fail "values-production.yaml secretNamespaces guidance omits ${term}"
  grep -q "$term" "${chart}/values.yaml" || fail "values.yaml secretNamespaces guidance omits ${term}"
done
grep -q '^| each namespace whose resources name a Secret of their own.*`StatusPage` `passwordSecretRef`' "$readme" ||
  fail "README.md Secret namespace table omits StatusPage passwordSecretRef"
grep -q '^| each namespace whose resources name a Secret of their own.*`Destination` `headersFrom` (only Secrets labelled `openobserve.ai/destination-headers=true`)' "$readme" ||
  fail "README.md Secret namespace table omits Destination headersFrom and its label"
grep -q '^| `rbac.secretNamespaces` | the namespaces that hold `Config`s and those whose resources name a Secret of their own' "$readme" ||
  fail "README.md hardening table lists only the namespaces that hold Configs"
grep -q 'including namespaces that use a `Config` shared through `allowedNamespaces`' "$readme" ||
  fail "README.md RBAC section omits namespaces that use a shared Config"

# The new kinds need an operator release that serves them; the chart renders their CRDs and webhooks for every image.
grep -q '`StatusPage` and `StatusPageDomain` need operator v2.1.0 or later' "$readme" ||
  fail "README.md does not say which operator release StatusPage and StatusPageDomain need"

# headersFrom needs the release that reads it, and its Secrets the label that lets the operator send them.
grep -q '`Destination` `headersFrom` needs operator v2.3.0 or later' "$readme" ||
  fail "README.md does not say which operator release Destination headersFrom needs"
for file in "$readme" "$upgrading"; do
  grep -q 'openobserve.ai/destination-headers=true' "$file" || fail "$(basename "$file") does not name the headersFrom Secret label"
done

# DryRun needs the release that honours it; an older operator writes the resource as Enforce.
grep -q '`managementPolicy: DryRun` needs operator v2.4.0 or later' "$readme" ||
  fail "README.md does not say which operator release managementPolicy DryRun needs"
grep -q 'set to `Enforce` every resource in `DryRun`' <<< "$(awk '/^### o2-k8s-operator 0.5.0 /{f=1;next} f&&/^##/{exit} f' "$upgrading")" ||
  fail "UPGRADING.md 0.5.0 notes do not say to leave DryRun before rolling back"
dryrun_notes="$(awk '/^### o2-k8s-operator 0.5.0 /{f=1;next} f&&/^##/{exit} f' "$upgrading")"
for term in 'needs the v2.4.0 image and this chart.s CRDs' 'A pinned older image writes `DryRun` resources' 'best-effort'; do
  grep -q "$term" <<< "$dryrun_notes" || fail "UPGRADING.md 0.5.0 notes do not say: ${term}"
done
for term in 'pinned older .image.tag. or .image.digest.' 'best-effort'; do
  grep -q "$term" "$readme" || fail "README.md does not say: ${term}"
done

# Read-back and query validation are on by default from 0.6.0, so the notes must say how to keep 0.5.0's behaviour.
grep -q 'Status read-back and query validation need operator v2.5.0 or later' "$readme" ||
  fail "README.md does not say which operator release status read-back and query validation need"
for key in config.statusReadback.enabled config.statusReadback.intervalSeconds webhook.validateQueries; do
  grep -q "^| \`${key}\` |" "$readme" || fail "README.md values table has no row for ${key}"
done
live_notes="$(awk '/^### o2-k8s-operator 0.6.0 /{f=1;next} f&&/^##/{exit} f' "$upgrading")"
for term in '`--set config.statusReadback.enabled=false --set webhook.validateQueries=false`' \
  'Each flag alone turns off only its own feature' 'A firing `Alert` is `Healthy=False`' \
  'never changes `Ready`' 'renders the operator default' 'upgrade once with `--set config.statusReadback.enabled=false`' \
  '4-second budget' '`--reuse-values` cannot remove'; do
  grep -qF -- "$term" <<< "$live_notes" || fail "UPGRADING.md 0.6.0 notes do not say: ${term}"
done
# reuse-values_test.sh runs the documented removal against a stored release; no text may offer a null under --reuse-values.
for file in "$readme" "$upgrading"; do
  ! grep -q 'null removes it\|remove it in the same upgrade with\|which removes one that' "$file" ||
    fail "$(basename "$file") still says a null removes a stored entry under --reuse-values"
done
# Only the query check fails open: an Alert's earlier org and destination checks refuse it while OpenObserve is down.
values="${chart}/values.yaml"
for file in "$readme" "$upgrading" "$values"; do
  text="$(tr '\n' ' ' < "$file" | sed 's/  *# */ /g; s/   */ /g')"
  for term in 'organization and destination checks' 'OpenObserve is down' 'is admitted with a warning'; do
    grep -qF -- "$term" <<< "$text" || fail "$(basename "$file") does not say what admission does while OpenObserve is down: ${term}"
  done
  ! grep -qi 'unreachable server admits\|unreachable server or a refused check admits\|anything else admits with a warning\|admits the change with a warning' \
    <<< "$text" || fail "$(basename "$file") still says an unreachable server admits every change"
done
# The operator bounds all query checks of one review together, so neither file may promise a per-check wait.
grep -q 'All the checks of one admission review share one 4-second budget' "$readme" ||
  fail "README.md webhook.validateQueries row does not state the shared 4-second query budget"
for file in "$readme" "$upgrading"; do
  ! grep -q 'check waits at most' "$file" || fail "$(basename "$file") still states a per-check query wait"
done

# at_least MINIMUM IMAGE: whether IMAGE's tag is release MINIMUM or later; a digest is not a release.
at_least() {
  local version="${2##*:}"
  version="${version#v}"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$(printf '%s\n' "$1" "$version" | sort -V | head -n 1)" == "$1" ]]
}

# What --reuse-values keeps from an earlier install: an older pinned tag and digest, as values-production.yaml advises,
# an allowed endpoint and Secret access limited to one namespace.
stored="${work}/stored.yaml"
printf '%s\n' "image: {tag: v2.0.2, digest: \"sha256:$(printf 'a%.0s' {1..64})\"}" \
  'config: {allowedEndpoints: ["https://stored.example.com"]}' \
  'rbac: {secretsClusterWide: false, secretNamespaces: [stored-team]}' > "$stored"
# The same install without an image pin, which follows the chart's appVersion.
stored_unpinned="${work}/stored-unpinned.yaml"
grep -v '^image:' "$stored" > "$stored_unpinned"

# parse COMMAND: reads a documented helm install or upgrade of openobserve/o2-k8s-operator as data into the globals
# args (flags for helm template, the stored values for --reuse-values), reused, namespace and pinned (the --version), or
# sets why.
parse() {
  local line token t i=4 allowed="^[-A-Za-z0-9 ./=:,{}'@+%_]*$" head="^helm (install|upgrade) o2-k8s-operator openobserve/o2-k8s-operator$"
  local -a tokens
  args=() reused=0 namespace=default release="" why="" pinned=""
  line="$(sed -e 's/\\$//' <<< "$1" | tr '\n' ' ')"
  # A whitelist, so no operator, substitution, redirection or comment can reach the arguments.
  if ! [[ "$line" =~ $allowed ]]; then
    why="uses shell syntax: ${line}"
    return 1
  fi
  read -ra tokens <<< "$line"
  for ((t = 0; t < ${#tokens[@]}; t++)); do
    token="${tokens[t]}"
    if [[ ${#token} -ge 2 && "$token" == \'*\' ]]; then
      token="${token:1:${#token}-2}"
    fi
    if [[ "$token" == *\'* ]]; then
      why="quotes a value across spaces or inside a word: ${tokens[t]}"
      return 1
    fi
    tokens[t]="$token"
  done
  if ((${#tokens[@]} < 4)) || ! [[ "${tokens[*]:0:4}" =~ $head ]]; then
    why="is not a helm install or upgrade of openobserve/o2-k8s-operator: ${line}"
    return 1
  fi
  release="${tokens[2]}"
  while ((i < ${#tokens[@]})); do
    token="${tokens[i]}"
    case "$token" in
      --namespace | -n)
        namespace="${tokens[i + 1]:-}"
        if ! [[ "$namespace" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]; then
          why="has no valid namespace after ${token}"
          return 1
        fi
        args+=(--namespace "$namespace")
        i=$((i + 2))
        ;;
      --create-namespace) i=$((i + 1)) ;;
      --version)
        pinned="${tokens[i + 1]:-}"
        if ! [[ "$pinned" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
          why="has no exact chart version after --version"
          return 1
        fi
        i=$((i + 2))
        ;;
      --reuse-values)
        reused=1
        args+=(-f "$stored")
        i=$((i + 1))
        ;;
      --set | --set-string)
        if ! [[ "${tokens[i + 1]:-}" =~ ^[A-Za-z][A-Za-z0-9.]*= ]]; then
          why="has no key=value after ${token}"
          return 1
        fi
        args+=("$token" "${tokens[i + 1]}")
        i=$((i + 2))
        ;;
      *)
        why="has an unexpected token ${token}"
        return 1
        ;;
    esac
  done
}

# render SLUG LABEL COMMAND: renders what the documented COMMAND installs from this chart into $work/SLUG.yaml.
render() {
  if ! parse "$3"; then
    fail "$2 ${why}"
    return 1
  fi
  if ! helm template o2-k8s-operator "$chart" ${args[@]+"${args[@]}"} > "${work}/$1.yaml" 2> "${work}/$1.err"; then
    fail "$2 does not render: $(tr '\n' ' ' < "${work}/$1.err")"
    return 1
  fi
}

# rendered SLUG KIND FIELD: FIELD of the rendered object of KIND.
rendered() {
  K="$2" yq "select(.kind == strenv(K)) | $3" "${work}/$1.yaml"
}

# wait_problem TEXT COMMAND: why TEXT does not wait for the release's rollout on the line after COMMAND, or nothing.
# It reads the globals args, release and namespace that parse set for COMMAND.
wait_problem() {
  local start n next want o kv labels
  local -a tokens
  start="$({ grep -nF -- "$(head -n 1 <<< "$2")" <<< "$1" || true; } | head -n 1 | cut -d: -f1)"
  if [[ -z "$start" ]]; then
    echo "is not in its section"
    return
  fi
  n="$(wc -l <<< "$2" | tr -d ' ')"
  next="$(awk -v s="$((start + n))" 'NR >= s {l = $0; sub(/^ +/, "", l); if (l != "") {print l; exit}}' <<< "$1")"
  want="kubectl -n ${namespace} rollout status deployment -l app.kubernetes.io/instance=${release},app.kubernetes.io/part-of=o2-k8s-operator"
  [[ -n "$next" ]] && read -ra tokens <<< "$next"
  # Only this exact form blocks until every pod of the release runs the new image; anything in between could be refused.
  if [[ -z "$next" ]] || ((${#tokens[@]} != 9)) || [[ "${tokens[*]:0:8}" != "$want" ]] ||
    ! [[ "${tokens[8]}" =~ ^--timeout=[1-9][0-9]*[smh]$ ]]; then
    echo "is not followed directly by '${want} --timeout=<duration>' but by '${next}'"
    return
  fi
  for o in "" nameOverride=manager fullnameOverride=openobserve-operator; do
    labels="$(helm template "$release" "$chart" ${args[@]+"${args[@]}"} ${o:+--set "$o"} --show-only templates/deployment.yaml 2> /dev/null |
      yq '.metadata.labels | to_entries | .[] | .key + "=" + .value')"
    for kv in "app.kubernetes.io/instance=${release}" "app.kubernetes.io/part-of=o2-k8s-operator"; do
      if ! grep -qxF "$kv" <<< "$labels"; then
        echo "waits on ${kv}, which the Deployment${o:+ with ${o}} does not carry"
        return
      fi
    done
  done
}

# block FILE HEADING: the first bash block after the line starting with HEADING in FILE.
block() {
  awk -v h="$2" 'index($0, h) == 1 {f=1} f&&/^```bash/{g=1;next} g&&/^```/{exit} g{print}' "$1"
}

# command_in TEXT VERB: the first `helm VERB` command in TEXT, continuation lines included, without indentation.
command_in() {
  awk -v v="helm $1 " '{l = $0; sub(/^ +/, "", l)} index(l, v) == 1 {f=1} f{print l} f&&!/\\$/{exit}' <<< "$2"
}

# UPGRADING.md: moving a manifest install adopts the StatusPage CRDs, so it must install an operator that serves them.
migration="$(block "$upgrading" '**Moving an existing')"
grep -q '^  statuspagedomains statuspages ' <<< "$migration" || fail "UPGRADING.md migration no longer adopts the StatusPage CRDs"
install="$(command_in install "$migration")"
if render migration "UPGRADING.md migration install" "$install"; then
  image="$(rendered migration Deployment '.spec.template.spec.containers[0].image')"
  at_least 2.1.0 "$image" || fail "UPGRADING.md migration installs ${image}, but adopted StatusPage CRDs need v2.1.0 or later"
  problem="$(wait_problem "$migration" "$install")"
  [[ -z "$problem" ]] || fail "UPGRADING.md migration install ${problem}"
fi
grep -q 'need operator v2.1.0 or later' <<< "$(awk '/^### o2-k8s-operator 0.1.0/{f=1;next} f&&/^### /{exit} f' "$upgrading")" ||
  fail "UPGRADING.md migration does not state which operator release StatusPage and StatusPageDomain need"

# notes CHART: the UPGRADING.md section for chart CHART.
notes() {
  awk -v h="### o2-k8s-operator $1 " 'index($0, h) == 1 {f=1;next} f&&/^##/{exit} f' "$upgrading"
}

chart_version="$(yq '.version' "${chart}/Chart.yaml")"

# crds_problem SLUG LABEL: records a failure unless the rendered SLUG holds every chart CRD, each admitting DryRun.
crds_problem() {
  local got
  got="$(yq ea '[select(.kind == "CustomResourceDefinition") | .metadata.name | sub("\\.openobserve\\.ai$", "")] | sort | .[]' \
    "${work}/$1.yaml")"
  [[ "$got" == "$want" ]] || fail "$2 does not install every chart CRD, so the cluster keeps older schemas"
  [[ "$(yq ea '[select(.kind == "CustomResourceDefinition") | .spec.versions[0].schema.openAPIV3Schema.properties.spec.properties.managementPolicy.enum // [] | any_c(. == "DryRun")] | all' \
    "${work}/$1.yaml")" == true ]] || fail "$2 installs a CRD whose managementPolicy does not admit DryRun"
}

# upgrade CHART MINIMUM: the CHART notes upgrade to operator MINIMUM or later with --reuse-values, keep the stored
# endpoint and Secret access, and wait for the rollout before a new kind is applied.
upgrade() {
  local text cmd label="UPGRADING.md $1 upgrade" slug="upgrade-$1" image fullname problem refresh at
  text="$(notes "$1")"
  grep -q "need operator v$2 or later" <<< "$text" || fail "UPGRADING.md $1 notes do not state that they need operator v$2 or later"
  cmd="$(command_in upgrade "$text")"
  grep -q 'image\.tag' <<< "$cmd" || fail "${label} does not set image.tag"
  render "$slug" "$label" "$cmd" || return 0
  ((reused)) || fail "${label} does not pass --reuse-values, so it would drop every value set at install"
  image="$(rendered "$slug" Deployment '.spec.template.spec.containers[0].image')"
  at_least "$2" "$image" || fail "${label} installs ${image}, not v$2 or later"
  fullname="$(rendered "$slug" Deployment .metadata.name)"
  [[ "$(rendered "$slug" ConfigMap .data.O2_ALLOWED_ENDPOINTS)" == https://stored.example.com ]] ||
    fail "${label} does not keep the stored config.allowedEndpoints"
  [[ "$(N="${fullname}-secrets" rendered "$slug" RoleBinding 'select(.metadata.name == strenv(N)) | .metadata.namespace')" == stored-team ]] ||
    fail "${label} does not keep the stored rbac.secretNamespaces"
  [[ -z "$(N="${fullname}-secrets" rendered "$slug" ClusterRoleBinding 'select(.metadata.name == strenv(N)) | .metadata.name')" ]] ||
    fail "${label} does not keep the stored rbac.secretsClusterWide false"
  problem="$(wait_problem "$text" "$cmd")"
  [[ -z "$problem" ]] || fail "${label} ${problem}"
  crds_problem "$slug" "$label"
  [[ -z "$pinned" || "$pinned" == "$1" ]] || fail "${label} upgrades to chart ${pinned}, not $1"
  # The newest notes must name their chart after a refresh, so a stale index fails instead of keeping old CRDs.
  if [[ "$1" == "$chart_version" ]]; then
    [[ "$pinned" == "$1" ]] || fail "${label} does not pass --version $1, so a stale repository index keeps the older CRDs"
    refresh="$({ grep -n '^ *helm repo update' <<< "$text" || true; } | head -n 1 | cut -d: -f1)"
    at="$({ grep -nF -- "$(head -n 1 <<< "$cmd")" <<< "$text" || true; } | head -n 1 | cut -d: -f1)"
    [[ -n "$refresh" && -n "$at" && "$refresh" -lt "$at" ]] || fail "${label} is not preceded by helm repo update"
  fi
}

upgrade 0.2.0 2.1.0
upgrade 0.3.0 2.2.0
upgrade 0.4.0 2.3.0
upgrade 0.5.0 2.4.0
upgrade 0.6.0 2.5.0

# The guard refuses a write before the wait, a wait that does not block and a wait on a name an override changes.
text="$(notes 0.3.0)"
cmd="$(command_in upgrade "$text")"
if parse "$cmd"; then
  for bad in "kubectl -n team-a apply -f status-page.yaml" \
    "kubectl -n ${namespace} rollout status deployment -l app.kubernetes.io/instance=${release},app.kubernetes.io/part-of=o2-k8s-operator --watch=false" \
    "kubectl -n ${namespace} rollout status deployment/o2-k8s-operator --timeout=5m"; do
    fixture="$(awk -v l="$(tail -n 1 <<< "$cmd")" -v b="$bad" '{print} !d && index($0, l) {print b; d=1}' <<< "$text")"
    [[ -n "$(wait_problem "$fixture" "$cmd")" ]] || fail "the rollout check admits '${bad}' right after the upgrade"
  done
fi

# The newest chart notes name the operator release the chart installs; an unpinned install and upgrade must get it.
promised="$(grep '^### o2-k8s-operator [0-9]' "$upgrading" | tail -n 1 | grep -o 'operator v[0-9]*\.[0-9]*\.[0-9]*' | head -n 1 || true)"
promised="${promised#operator v}"
if [[ -z "$promised" ]]; then
  fail "the newest o2-k8s-operator notes in UPGRADING.md do not name their operator release as 'operator vX.Y.Z'"
else
  if render readme-install "README.md install" "$(command_in install "$(block "$readme" '## Install')")"; then
    image="$(rendered readme-install Deployment '.spec.template.spec.containers[0].image')"
    at_least "$promised" "$image" || fail "README.md install renders ${image}, older than operator v${promised}, which the newest notes promise"
  fi
  upgrading_block="$(block "$readme" '## Upgrade')"
  readme_upgrade="$(command_in upgrade "$upgrading_block")"
  pinned="$stored"
  stored="$stored_unpinned"
  if render readme-upgrade "README.md upgrade" "$readme_upgrade"; then
    ((reused)) || fail "README.md upgrade does not pass --reuse-values"
    [[ "$pinned" == "$chart_version" ]] || fail "README.md upgrade passes --version '${pinned}', not the chart's ${chart_version}"
    crds_problem readme-upgrade "README.md upgrade"
    image="$(rendered readme-upgrade Deployment '.spec.template.spec.containers[0].image')"
    at_least "$promised" "$image" || fail "README.md upgrade renders ${image}, older than operator v${promised}, which the newest notes promise"
    problem="$(wait_problem "$upgrading_block" "$readme_upgrade")"
    [[ -z "$problem" ]] || fail "README.md upgrade ${problem}"
  fi
  stored="$pinned"
fi

if ((failures)); then
  exit 1
fi
echo "docs_test: ok"
