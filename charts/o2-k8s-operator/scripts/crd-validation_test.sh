#!/usr/bin/env bash
# Checks that the rendered CRD schemas refuse values that an immutability rule would make impossible to correct, or
# that no server ID can hold, even with the admission webhook off. Needs helm and mikefarah yq v4 (whose regex is Go's RE2,
# as in the API server).
# Usage: scripts/crd-validation_test.sh
set -euo pipefail

chart="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

# schema_path FIELD: the yq path of the schema at spec.FIELD, a dotted path below spec where [] is a list's items.
schema_path() {
  local path=".spec.versions[0].schema.openAPIV3Schema.properties.spec"
  local part
  IFS=. read -ra parts <<< "$1"
  for part in "${parts[@]}"; do
    if [[ "$part" == *"[]" ]]; then
      path="${path}.properties.${part%\[\]}.items"
    else
      path="${path}.properties.${part}"
    fi
  done
  echo "$path"
}

# typed FILE FIELD TYPE: records a failure unless the schema at spec.FIELD has exactly the type TYPE.
typed() {
  if ! T="$3" yq -e "$(schema_path "$2")"'.type == strenv(T)' "$1" > /dev/null 2>&1; then
    fail "$(basename "$1") spec.$2 is not of type $3"
    return 1
  fi
}

# admits FILE FIELD VALUE: whether the schema at spec.FIELD accepts VALUE by minLength, maxLength and pattern.
admits() {
  V="$3" yq -e "$(schema_path "$2")"' as $s | strenv(V) as $v | ($v | split("") | length) as $n |
    [(($s.minLength // 0) <= $n), (($s.maxLength // 1000000) >= $n), ($v | test($s.pattern // ""))] | all' "$1" > /dev/null 2>&1
}

# check FILE FIELD refused|admitted VALUE...: the bounds only mean something for a string, so the type is checked first.
check() {
  local file="$1" field="$2" want="$3"
  shift 3
  typed "$file" "$field" string || return 0
  for v in "$@"; do
    if admits "$file" "$field" "$v"; then
      [[ "$want" == admitted ]] || fail "$(basename "$file") spec.${field} \"${v}\" is admitted by the schema"
    else
      [[ "$want" == refused ]] || fail "$(basename "$file") spec.${field} \"${v}\" is refused"
    fi
  done
}

domains="${work}/statuspagedomains.yaml"
helm template t "$chart" --show-only templates/crds/o2statuspagedomains.yaml > "$domains"
long_label="$(printf 'a%.0s' {1..64}).com"
long_name="$(printf 'a.%.0s' {1..127})com"

check "$domains" statusPageRef refused "" " " "Public_Status" "page."
check "$domains" statusPageRef admitted "public-status" "p1"
# RE2 \s is ASCII only and has no \v, so a pattern of \S alone admits U+00A0, U+2003, U+3000 and a vertical tab.
nbsp=$'\xc2\xa0' emsp=$'\xe2\x80\x83' ideo=$'\xe3\x80\x80' vt=$'\v' tab=$'\t' cr=$'\r' lf=$'\n'
# An ID of . or .. would point the request at another path of the OpenObserve API.
check "$domains" statusPageId refused "" "   " " P1" "P1 " "P 1" "$nbsp" "P${emsp}1" "$vt" "P${tab}1" "${ideo}P1" "P1${nbsp}" \
  "." ".."
check "$domains" statusPageId admitted "2zL9abc" "P1" "2zL9-abc_DEF.0" ".a" "a." "a" "..." "-"

pages="${work}/statuspages.yaml"
helm template t "$chart" --show-only templates/crds/o2statuspages.yaml > "$pages"
check "$pages" "components[].syntheticIds[]" refused "" " " "S 1" "$nbsp" "S${emsp}1" "$vt" "." ".."
check "$pages" "components[].syntheticIds[]" admitted "2zK1abc" "S1" ".s" "s." "..." "S"
# maxLength is asserted in crds_test.yaml; a 341 KiB value would exceed Linux's per-variable limit for strenv.
check "$pages" branding.logoImage refused "data:image/png;base64,iVBORw0K" "iVBO RW0K" "iVBORw0K===" "a=b=" "-_"
check "$pages" branding.logoImage admitted "" "iVBORw0KGgo=" "AAAA" "AA==" "+/+/"
check "$pages" branding.faviconImage refused "AAAA AAAA" "AA=A"
check "$pages" branding.faviconImage admitted "AAABAAEAEBA="
check "$pages" "components[].syntheticRefs[]" refused "" " " "Invalid_Ref" "API" "-api" "api-" "api..a" "api." \
  "$(printf 'a%.0s' {1..254})" "api${nbsp}"
check "$pages" "components[].syntheticRefs[]" admitted "api-a" "a" "api.checks.v1" "$(printf 'a%.0s' {1..253})"
check "$domains" domain refused "BAD." "status.example.com." "Status.example.com" "localhost" "a..com" "-x.example.com" \
  "x-.example.com" "o2e2e_1.example.com" "$long_label" "$long_name" " status.example.com"
check "$domains" domain admitted "status.example.com" "x.y" "o2e2e-20261222-ab12.o2e2e.invalid" "a-b.example.co.uk"

# References and server IDs are strings; an integer or object type would admit values no Config, Secret or check has.
for field in statusPageRef statusPageId domain configRef.name configRef.namespace; do
  typed "$domains" "$field" string || true
done
for field in "components[].syntheticIds[]" "components[].syntheticRefs[]" configRef.name configRef.namespace \
  passwordSecretRef.name passwordSecretRef.key; do
  typed "$pages" "$field" string || true
done

# A Config or Secret name is a DNS subdomain name and a Secret key a ConfigMap key, as the API server requires of them.
names_refused=("" "BAD_NAME" "a/b" "-a" "a-" "Config" "a..b" "$(printf 'a%.0s' {1..254})")
names_admitted=("o2-config" "a" "o2.config" "1x" "$(printf 'a%.0s' {1..253})")
for file in "$domains" "$pages"; do
  check "$file" configRef.name refused "${names_refused[@]}"
  check "$file" configRef.name admitted "${names_admitted[@]}"
done
check "$pages" passwordSecretRef.name refused "${names_refused[@]}"
check "$pages" passwordSecretRef.name admitted "${names_admitted[@]}"
check "$pages" passwordSecretRef.key refused "foo/bar" "a b" "." ".." "$(printf 'a%.0s' {1..254})"
# Chart 0.2.0 admitted an empty key and operator v2.1.0 reads it as password, so it stays valid.
check "$pages" passwordSecretRef.key admitted "" "password" "PASS_word-1.txt" ".password" "$(printf 'a%.0s' {1..253})"
destinations="${work}/destinations.yaml"
helm template t "$chart" --show-only templates/crds/o2destinations.yaml > "$destinations"
check "$destinations" configRef.name refused "${names_refused[@]}"
check "$destinations" configRef.name admitted "${names_admitted[@]}"

# headersFrom: a header name is an HTTP token, so no CR, LF, colon or space can split the request it is sent in.
check "$destinations" "headersFrom[].name" refused "" "X Api" "X-Api:" "Authorization${cr}" "X-Api${lf}Key" "X${tab}Api" \
  "(a)" "a/b" 'a"b' "a,b" "a;b" "a=b" "@" "Ä" "$nbsp" "$(printf 'a%.0s' {1..257})"
check "$destinations" "headersFrom[].name" admitted "Authorization" "X-Api-Key" "DD-API-KEY" "a" "!#\$%&'*+.^_|~" \
  'a`b' "0" "$(printf 'a%.0s' {1..256})"
check "$destinations" "headersFrom[].valueFrom.name" refused "${names_refused[@]}"
check "$destinations" "headersFrom[].valueFrom.name" admitted "${names_admitted[@]}"
# The API server refuses a Secret key that is empty, . or .., or starts with .., so no Secret could hold one.
check "$destinations" "headersFrom[].valueFrom.key" refused "" "." ".." "..a" "a/b" "a b" "a:b" "$(printf 'a%.0s' {1..254})"
check "$destinations" "headersFrom[].valueFrom.key" admitted "authorization" "api-key" "API_KEY.1" ".a" "a.." \
  "$(printf 'a%.0s' {1..253})"
typed "$destinations" headersFrom array || true
typed "$destinations" "headersFrom[]" object || true
typed "$destinations" "headersFrom[].valueFrom" object || true
# A map list keyed by name lets the API server refuse a repeated name; 64 entries bound the request headers.
hf="$(schema_path headersFrom)"
yq -e "${hf}"' | [.maxItems == 64, ."x-kubernetes-list-type" == "map", (."x-kubernetes-list-map-keys" | join(",")) == "name"] | all' \
  "$destinations" > /dev/null 2>&1 || fail "o2destinations.yaml spec.headersFrom is not a map list keyed by name of at most 64"
yq -e "${hf}"'.items | [(.required | sort | join(",")) == "name,valueFrom", (.properties.valueFrom.required | sort | join(",")) == "key,name"] | all' \
  "$destinations" > /dev/null 2>&1 || fail "o2destinations.yaml spec.headersFrom does not require name, valueFrom.name and valueFrom.key"

configs="${work}/configs.yaml"
helm template t "$chart" --show-only templates/crds/o2configs.yaml > "$configs"
check "$configs" endpoint refused "https://user:pass@openobserve.example.com" "https://user@openobserve.example.com/api" \
  "http://:pass@o2.svc:5080" "openobserve.example.com" "ftp://openobserve.example.com" "https://" "https:///path"
check "$configs" endpoint admitted "https://openobserve.example.com/path" "https://openobserve.example.com" \
  "http://openobserve.openobserve.svc:5080" "https://o2.example.com/api?x=a@b"

# enumerated FILE FIELD refused|admitted VALUE...: whether the enum of the string schema at spec.FIELD lists each VALUE.
enumerated() {
  local file="$1" field="$2" want="$3"
  shift 3
  typed "$file" "$field" string || return 0
  for v in "$@"; do
    if V="$v" yq -e "$(schema_path "$field")"' | [(.enum // [])[] | tostring] | any_c(. == strenv(V))' "$file" > /dev/null 2>&1; then
      [[ "$want" == admitted ]] || fail "$(basename "$file") spec.${field} \"${v}\" is admitted by the schema"
    else
      [[ "$want" == refused ]] || fail "$(basename "$file") spec.${field} \"${v}\" is refused"
    fi
  done
}

# managementPolicy: DryRun on every kind, Observe only on the org singletons, and an omitted policy stays Enforce.
alerts="${work}/alerts.yaml"
helm template t "$chart" --show-only templates/crds/o2alerts.yaml > "$alerts"
orgsettings="${work}/orgsettings.yaml"
helm template t "$chart" --show-only templates/crds/o2orgsettings.yaml > "$orgsettings"
enumerated "$alerts" managementPolicy admitted Enforce DryRun
enumerated "$alerts" managementPolicy refused Observe dryrun DRYRUN Dryrun "" " DryRun" "DryRun " Apply
enumerated "$orgsettings" managementPolicy admitted Enforce Observe DryRun
enumerated "$orgsettings" managementPolicy refused dryrun observe "" " Observe" Ignore
for file in "$alerts" "$orgsettings"; do
  yq -e '.spec.versions[0].schema.openAPIV3Schema.properties.spec | (.required // []) | any_c(. == "managementPolicy") | not' \
    "$file" > /dev/null 2>&1 || fail "$(basename "$file") requires spec.managementPolicy, so a manifest without it is refused"
  yq -e "$(schema_path managementPolicy)"' | (.default // "Enforce") == "Enforce"' "$file" > /dev/null 2>&1 ||
    fail "$(basename "$file") spec.managementPolicy defaults to something other than Enforce"
done
yq -e "$(schema_path managementPolicy)"'.default == "Enforce"' "$orgsettings" > /dev/null 2>&1 ||
  fail "o2orgsettings.yaml spec.managementPolicy no longer defaults to Enforce"

# status.plannedChanges carries the plan's shape, so a pruned field cannot hide that a value was secret or cut.
planned='.spec.versions[0].schema.openAPIV3Schema.properties.status.properties.plannedChanges'
for file in "$alerts" "$orgsettings"; do
  yq -e "${planned}"' | [.type == "object", (.required | join(",")) == "action",
    (.properties.action.enum | join(",")) == "Create,Update,NoChange,Unknown",
    .properties.changes.type == "array", .properties.changes.items.type == "object",
    (.properties.changes.items.required | join(",")) == "path",
    ([.properties.changes.items.properties | (.path, .server, .desired) | .type == "string"] | all),
    .properties.changes.items.properties.secret.type == "boolean", .properties.truncated.type == "boolean",
    .properties.observedGeneration.type == "integer", .properties.computedAt.format == "date-time",
    .properties.message.type == "string"] | all' "$file" > /dev/null 2>&1 ||
    fail "$(basename "$file") status.plannedChanges is missing or not {action, changes[{path, server, desired, secret}], observedGeneration, computedAt, truncated, message}"
done

if ((failures)); then
  exit 1
fi
echo "crd-validation_test: ok"
