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

# Secret-namespace guidance covers namespaces whose resources read their own Secrets, such as users of a shared Config.
production="${chart}/values-production.yaml"
for term in allowedNamespaces Synthetic OncallTeam tokenSecretRef; do
  grep -q "$term" "$production" || fail "values-production.yaml secretNamespaces guidance omits ${term}"
done
grep -q '^| `rbac.secretNamespaces` | the namespaces that hold `Config`s and those whose resources name a Secret of their own' "$readme" ||
  fail "README.md hardening table lists only the namespaces that hold Configs"
grep -q 'including namespaces that use a `Config` shared through `allowedNamespaces`' "$readme" ||
  fail "README.md RBAC section omits namespaces that use a shared Config"

if ((failures)); then
  exit 1
fi
echo "docs_test: ok"
