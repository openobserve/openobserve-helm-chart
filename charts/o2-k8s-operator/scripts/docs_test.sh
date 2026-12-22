#!/usr/bin/env bash
# Checks that the documented uninstall and CRD adoption commands cover exactly the chart's CRDs.
# Usage: scripts/docs_test.sh
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
readme="${chart}/README.md"
upgrading="${chart}/../../UPGRADING.md"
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
for term in allowedNamespaces Synthetic OncallTeam tokenSecretRef "StatusPage passwordSecretRef"; do
  grep -q "$term" "$production" || fail "values-production.yaml secretNamespaces guidance omits ${term}"
  grep -q "$term" "${chart}/values.yaml" || fail "values.yaml secretNamespaces guidance omits ${term}"
done
grep -q '^| each namespace whose resources name a Secret of their own.*`StatusPage` `passwordSecretRef`' "$readme" ||
  fail "README.md Secret namespace table omits StatusPage passwordSecretRef"
grep -q '^| `rbac.secretNamespaces` | the namespaces that hold `Config`s and those whose resources name a Secret of their own' "$readme" ||
  fail "README.md hardening table lists only the namespaces that hold Configs"
grep -q 'including namespaces that use a `Config` shared through `allowedNamespaces`' "$readme" ||
  fail "README.md RBAC section omits namespaces that use a shared Config"

# The new kinds need an operator release that serves them; the chart renders their CRDs and webhooks for every image.
grep -q '`StatusPage` and `StatusPageDomain` need operator v2.1.0 or later' "$readme" ||
  fail "README.md does not say which operator release StatusPage and StatusPageDomain need"
minimum=2.1.0

# at_least IMAGE: whether IMAGE's tag is release $minimum or later.
at_least() {
  local version="${1##*:}"
  version="${version#v}"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$(printf '%s\n' "$minimum" "$version" | sort -V | head -n 1)" == "$minimum" ]]
}

# An older tag and digest pinned before the upgrade, as values-production.yaml advises; --reuse-values keeps them.
stored="--set image.tag=v2.0.2 --set image.digest=sha256:$(printf 'a%.0s' {1..64})"

# rendered_image PREAMBLE COMMAND: the operator image COMMAND (a documented helm install or upgrade of
# openobserve/o2-k8s-operator) installs from this chart after running PREAMBLE, or nothing if it does not render.
rendered_image() {
  local flags
  flags="$(sed -e 's/\\$//' <<< "$2" | tr '\n' ' ' |
    sed -E "s#^ *helm (install|upgrade) o2-k8s-operator openobserve/o2-k8s-operator##; s#--reuse-values#${stored}#")"
  (
    set +u
    eval "$1"
    eval "helm template o2-k8s-operator \"\$chart\" --show-only templates/deployment.yaml ${flags}" 2> /dev/null |
      yq '.spec.template.spec.containers[0].image'
  ) || true
}

# UPGRADING.md: moving a manifest install adopts the StatusPage CRDs, so it must install an operator that serves them.
migration="$(awk '/^\*\*Moving an existing/{f=1} f&&/^```bash/{g=1;next} g&&/^```/{exit} g{print}' "$upgrading")"
grep -q '^  statuspagedomains statuspages ' <<< "$migration" || fail "UPGRADING.md migration no longer adopts the StatusPage CRDs"
install="$(awk '/^helm install /{f=1} f{print} f&&!/\\$/{exit}' <<< "$migration")"
image="$(rendered_image "" "$install")"
at_least "$image" || fail "UPGRADING.md migration installs ${image:-nothing}, but adopted StatusPage CRDs need v${minimum} or later"
grep -q 'need operator v2.1.0 or later' <<< "$(awk '/^### o2-k8s-operator 0.1.0/{f=1;next} f&&/^### /{exit} f' "$upgrading")" ||
  fail "UPGRADING.md migration does not state which operator release StatusPage and StatusPageDomain need"

# UPGRADING.md: the 0.2.0 notes upgrade the operator before either kind is applied.
notes="$(awk '/^### o2-k8s-operator 0.2.0/{f=1;next} f&&/^##/{exit} f' "$upgrading")"
grep -q 'need operator v2.1.0 or later' <<< "$notes" ||
  fail "UPGRADING.md 0.2.0 notes do not state which operator release StatusPage and StatusPageDomain need"
upgrade="$(awk '/^ *helm upgrade /{f=1} f{print} f&&!/\\$/{exit}' <<< "$notes")"
grep -q 'image\.tag' <<< "$upgrade" || fail "UPGRADING.md 0.2.0 upgrade does not set image.tag"
image="$(rendered_image "" "$upgrade")"
at_least "$image" || fail "UPGRADING.md 0.2.0 upgrade installs ${image:-nothing}, not v${minimum} or later"

if ((failures)); then
  exit 1
fi
echo "docs_test: ok"
