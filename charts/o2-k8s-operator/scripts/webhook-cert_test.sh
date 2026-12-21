#!/usr/bin/env bash
# Checks the webhook certificate Helm generates: every caBundle is the Secret's CA, and that CA validates the
# serving certificate for the webhook Service's DNS names. Needs helm, mikefarah yq v4 and openssl.
# Usage: scripts/webhook-cert_test.sh
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

helm template o2-k8s-operator "$chart" --namespace o2-system --show-only templates/webhook.yaml \
  --set 'config.allowedEndpoints={https://openobserve.example.com}' > "${work}/webhook.yaml"
secret='select(.kind == "Secret")'
yq "${secret} | .data[\"ca.crt\"]" "${work}/webhook.yaml" | base64 -d > "${work}/ca.crt"
yq "${secret} | .data[\"tls.crt\"]" "${work}/webhook.yaml" | base64 -d > "${work}/tls.crt"
yq "${secret} | .data[\"tls.key\"]" "${work}/webhook.yaml" | base64 -d > "${work}/tls.key"
ca="$(yq "${secret} | .data[\"ca.crt\"]" "${work}/webhook.yaml")"
bundles="$(yq 'select(.kind == "ValidatingWebhookConfiguration") | .webhooks[].clientConfig.caBundle' "${work}/webhook.yaml" | sort -u)"

[[ "$bundles" == "$ca" ]] || fail "the webhooks' caBundle is not the Secret's ca.crt"
cmp -s "${work}/ca.crt" "${work}/tls.crt" && fail "ca.crt and tls.crt are the same certificate"
for host in o2-k8s-operator-webhook.o2-system.svc o2-k8s-operator-webhook.o2-system.svc.cluster.local; do
  openssl verify -CAfile "${work}/ca.crt" -verify_hostname "$host" "${work}/tls.crt" > /dev/null 2>&1 ||
    fail "ca.crt does not validate tls.crt for ${host}"
done
[[ "$(openssl x509 -in "${work}/tls.crt" -noout -pubkey)" == "$(openssl pkey -in "${work}/tls.key" -pubout)" ]] ||
  fail "tls.key is not the key of tls.crt"
openssl x509 -in "${work}/tls.crt" -noout -checkend $((3649 * 86400)) > /dev/null ||
  fail "tls.crt expires before webhook.certValidityDays (3650)"

if ((failures)); then
  exit 1
fi
echo "webhook-cert_test: ok"
