# o2-k8s-operator Helm chart

Installs the [OpenObserve Kubernetes operator](https://github.com/openobserve/o2-k8s-operator):
the thirty-four `openobserve.ai` CRDs, the operator Deployment, its RBAC, and the
validating admission webhook. The operator turns `Config`, `Alert`,
`AlertTemplate`, `Destination`, `Function`, `Pipeline`, `Dashboard`,
`PrometheusRuleBinding`, `Folder`, `Stream`, `SavedView`, `CompositeAlert`,
`SLO`, `Synthetic`, `AnomalyAlert`, `Downtime`, `RegexPattern`,
`StreamPatternAssociation`, `OncallTeam`, `OncallOwnershipRule`,
`IncidentIntegration`, `StatusPage` and `StatusPageDomain` resources into
objects in OpenObserve. The org-wide kinds
(`OrgSettings`, `AlertCalibrationConfig`, `FleetSettings`, `OncallRoutingConfig`,
`FleetConfig`, `Fleet`, `FleetToken`) and identity kinds (`IngestionToken`,
`OpenObserveServiceAccount`, `OpenObserveRole`, `OpenObserveGroup`) are off
until `config.orgKinds` or `config.identityKinds` enables them.

| | |
|---|---|
| Repository | `https://charts.openobserve.ai` (`openobserve/o2-k8s-operator`) |
| Operator | [openobserve/o2-k8s-operator](https://github.com/openobserve/o2-k8s-operator); `appVersion` is its image tag |
| Kubernetes | >= 1.28 |
| Helm | >= 3.8 |

The chart version is the chart's own semver and moves independently of the
operator release it installs (`appVersion`).

`StatusPage` and `StatusPageDomain` need operator v2.1.0 or later, and the
chart's `appVersion` is v2.5.0. The chart renders their CRDs, RBAC and webhook
entries whatever the image, and an older operator has neither a webhook handler
nor a controller for them: with `webhook.failurePolicy: Fail` every create and
update of either kind is refused, and with `Ignore` or the webhook off they are
admitted unchecked and never synced. A pinned `image.tag` must be v2.1.0 or
later, and a pinned `image.digest`, which wins over the tag, must be such a
release's; `helm upgrade --reuse-values` keeps both. The install notes warn
while the tag is older.

`Destination` `headersFrom` needs operator v2.3.0 or later: it reads header
values from Secrets, and an older operator ignores the field and writes the
destination without those headers. Each Secret it names must be in the
destination's namespace and carry the label
`openobserve.ai/destination-headers=true`; the operator sends no other Secret
as a header. See
[UPGRADING.md](../../UPGRADING.md#o2-k8s-operator-040--operator-v230-destination-headersfrom).

`managementPolicy: DryRun` needs operator v2.4.0 or later and this chart's
CRDs, installed together: in `DryRun` the operator writes nothing to
OpenObserve and records a best-effort plan of what `Enforce` would change in
`status.plannedChanges`. With only one of them, a `DryRun` resource is written
to OpenObserve. A pinned older `image.tag` or `image.digest`, which
`helm upgrade --reuse-values` keeps, runs an operator that writes every
`DryRun` resource as `Enforce`, and old CRDs can prune the field. Upgrade with the chart version
named, as below, and move a pin with it. An omitted policy is `Enforce`. RBAC
is unchanged. See
[UPGRADING.md](../../UPGRADING.md#o2-k8s-operator-050--operator-v240-managementpolicy-dryrun).

Status read-back and query validation need operator v2.5.0 or later. After a
successful sync, `Alert`, `SLO` and `Stream` resources read their live state
from OpenObserve into new status fields and a `Healthy` condition (a firing
`Alert` is `Healthy=False`), with list calls only: read-back never writes to
OpenObserve and never changes `Ready`. The `Alert` and `SLO` webhooks check
SQL and PromQL with OpenObserve's parse-only endpoints, which run no search,
and the check refuses only when the server answers that a query is invalid; a
check that cannot reach the server only warns. The `Alert` webhook's earlier
organization and destination checks still need the server, so while
OpenObserve is down an `Alert` is refused before its query is checked; an
`SLO` is admitted with a warning. Both are on by default
(`config.statusReadback.enabled`, `webhook.validateQueries`); an older
operator ignores both settings, and with older CRDs the API server drops the
new status fields. RBAC is unchanged. See
[UPGRADING.md](../../UPGRADING.md#o2-k8s-operator-060--operator-v250-status-read-back-and-query-validation)
and the operator's
[Live status guide](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/live-status.md).

## Install

```bash
helm repo add openobserve https://charts.openobserve.ai
helm repo update
helm install o2-k8s-operator openobserve/o2-k8s-operator \
  --namespace o2operator --create-namespace \
  --set 'config.allowedEndpoints={https://openobserve.example.com}'
```

`config.allowedEndpoints` is required in practice: while it is empty (and
`config.allowAnyEndpoint` is false) the chart installs, but every `Config` is
refused with reason `EndpointRefused` and no credentials are read or sent. The
install notes say so. For an in-cluster OpenObserve over plain HTTP add
`--set config.allowInsecureEndpoints=true`. A `Config` endpoint must not carry
credentials: the CRD refuses a URL with a user name or password, such as
`https://user:pass@openobserve.example.com`; they belong in the `Config`'s
`credentialsSecretRef`.

From a checkout of this repository: `helm install o2-k8s-operator charts/o2-k8s-operator ...`.

Everything is created in the release namespace. Resource names start with the
release's full name: the release name if it contains `o2-k8s-operator`,
otherwise `<release>-o2-k8s-operator` (`fullnameOverride` replaces it). Service
names must be DNS-1035 labels, so in the two Service names dots become `-` and a
name that does not start with a letter gets the prefix `o2-` (release `ops.eu`:
`ops-eu-o2-k8s-operator-metrics`; release `123`: `o2-123-o2-k8s-operator-webhook`).

## Upgrade

```bash
helm repo update openobserve
helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 \
  --namespace o2operator --reuse-values
kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
```

- `--version` names the chart this README describes, so an index that was
  not refreshed fails the upgrade instead of keeping the older chart's CRDs.
- The image defaults to the chart's `appVersion`, so upgrading the chart
  upgrades the operator; a pinned `image.tag` or `image.digest` stays. See
  [UPGRADING.md](../../UPGRADING.md) for chart versions that need manual
  steps.
- Wait for `kubectl rollout status` before applying a kind or field the new
  release adds: until the rollout ends, old pods still answer the webhook
  Service and refuse or ignore it. The selector names the release, so it
  finds the Deployment whatever `nameOverride` or `fullnameOverride` is.
- A change to any `config.*` value rolls the pods: the pod template carries a
  checksum of the ConfigMap, because the operator reads its settings only at
  start.
- The webhook certificate Helm generated is reused until 30 days before it
  expires, then renewed (see below).

### CRD upgrades

The CRDs are rendered from `templates/crds/`, not Helm's `crds/` directory,
because Helm never upgrades CRDs in `crds/`. So `helm upgrade` applies new CRD
schemas together with the operator that needs them. They are annotated
`helm.sh/resource-policy: keep` (`crds.keep`), so neither an upgrade that drops
them nor `helm uninstall` deletes them, which would delete every custom
resource. Set `crds.install=false` to manage the CRDs outside Helm (for example
with the release's `crds.yaml`); then apply the new CRDs before upgrading the
chart.

## Uninstall

Delete the custom resources first while the operator still runs, so it removes
their objects from OpenObserve. Delete what refers to other resources before
what it refers to, and `Config`s last: without its `Config` a resource can no
longer reach OpenObserve and keeps its finalizer. Each `kubectl delete` waits
until the operator has finished; a delete that OpenObserve refuses (for example
an `Alert` an `SLO` still measures) is retried, so `SLO`s and `Alert`s go
together.

```bash
kubectl delete statuspagedomains.openobserve.ai --all -A
kubectl delete statuspages.openobserve.ai --all -A
kubectl delete downtimes.openobserve.ai,compositealerts.openobserve.ai,prometheusrulebindings.openobserve.ai,dashboards.openobserve.ai,pipelines.openobserve.ai,savedviews.openobserve.ai,synthetics.openobserve.ai,anomalyalerts.openobserve.ai,streampatternassociations.openobserve.ai,oncallownershiprules.openobserve.ai,oncallroutingconfigs.openobserve.ai,incidentintegrations.openobserve.ai,fleettokens.openobserve.ai,openobservegroups.openobserve.ai --all -A
kubectl delete slos.openobserve.ai,alerts.openobserve.ai,regexpatterns.openobserve.ai,oncallteams.openobserve.ai,fleets.openobserve.ai,openobserveroles.openobserve.ai,openobserveserviceaccounts.openobserve.ai,ingestiontokens.openobserve.ai --all -A
kubectl delete destinations.openobserve.ai,functions.openobserve.ai,folders.openobserve.ai,streams.openobserve.ai,fleetconfigs.openobserve.ai,orgsettings.openobserve.ai,alertcalibrationconfigs.openobserve.ai,fleetsettings.openobserve.ai --all -A
kubectl delete alerttemplates.openobserve.ai --all -A

# must print nothing but Configs before you go on
kubectl get "$(kubectl get crd -l app.kubernetes.io/part-of=o2-k8s-operator -o jsonpath='{.items[*].metadata.name}' | tr ' ' ',')" -A

kubectl delete configs.openobserve.ai --all -A
helm uninstall o2-k8s-operator --namespace o2operator
```

What a delete leaves in OpenObserve:

- A resource in `managementPolicy: DryRun` deletes nothing, whatever the
  rules below say; set it to `Enforce` and wait for `Ready` first if its
  object should go.
- A `Stream` keeps the stream and its data unless its `spec.deletionPolicy` is
  `Delete`. Set that first to drop the data.
- A `Folder` (once empty), `SavedView`, `CompositeAlert`, `SLO`, `Synthetic`
  or `StatusPage` taken over with `spec.adopt: true` is deleted with its
  resource, although the operator did not create it, and an adopted
  `StatusPageDomain` releases its hostname claim. To keep such an object,
  remove the resource's finalizers instead (the operator's
  [Troubleshooting](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/troubleshooting.md)
  guide shows how); the object then stays in OpenObserve.
- The org-wide kinds follow
  [What delete does](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/org-kinds.md#what-delete-does):
  `OrgSettings` changes nothing, `AlertCalibrationConfig` and `FleetSettings`
  write the defaults only with `resetOnDelete: true`, a `FleetToken` is revoked,
  and OpenObserve refuses to delete a `Fleet` that still has collectors, so its
  delete waits until they are gone.

The CRDs stay (`crds.keep`). Delete them yourself once nothing uses them:
`kubectl delete crd -l app.kubernetes.io/part-of=o2-k8s-operator`.

## Webhook certificate

| `webhook.certManager.enabled` | Certificate |
|---|---|
| `false` (default) | Helm generates a CA and a serving certificate (`genCA`, `genSignedCert`, valid `webhook.certValidityDays`) into the Secret `<fullname>-webhook-cert`, and sets every webhook's `caBundle` to that CA. The Secret carries the expiry and a SHA-256 checksum of the CA, certificate, key, expiry and webhook Service host (annotations `openobserve.ai/webhook-cert-not-after` and `openobserve.ai/webhook-cert-checksum`). On upgrade the chart reads the Secret back with `lookup` and reuses it only when that checksum still matches and more than 30 days remain; otherwise (a changed or foreign key, certificate or CA, a Secret without the annotations, or a certificate close to expiry) it generates a new pair, and webhook calls may fail for about a minute until the pods load it. Templates cannot parse X.509, so the checksum is what proves the stored key, certificate and CA belong together. Delete the Secret and upgrade to rotate early. `helm template` and `--dry-run=client` cannot read the cluster and always show a new pair. |
| `true` | cert-manager (installed separately) issues the certificate from the chart's self-signed `Issuer`, or from `webhook.certManager.issuerRef`, into the Secret `<fullname>-webhook-cert-manager`, and fills `caBundle` through the `cert-manager.io/inject-ca-from` annotation. |

The two Secrets have different names, so `webhook.certManager.enabled` can be
switched in either direction with `helm upgrade`. The Secret left behind by
cert-manager is not deleted; remove it once the new pods run.

`webhook.enabled=false` passes `--enable-webhooks=false` and renders no webhook
configuration, Service or certificate. Resources are then checked only by the
CRD schemas, and problems surface in their `Ready` condition.

## RBAC

The ClusterRole has exactly the rules of the operator's `manifests/02-rbac.yaml`,
one per call the operator makes. `tests/rbac_test.yaml` pins them here, and the
operator repository's `scripts/chart-parity.sh` fails its CI when they drift. Secrets are read
by name (`get` only):

- `rbac.secretsClusterWide=true` (default): ClusterRole and ClusterRoleBinding
  `<fullname>-secrets`.
- `rbac.secretsClusterWide=false`: nothing cluster-wide. Each namespace in
  `rbac.secretNamespaces` gets a Role and RoleBinding `<fullname>-secrets`; for
  other namespaces whose Secrets the operator reads, create the same pair yourself (see
  [Security](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/security.md#hardened-secret-access)).
  A resource without access goes `Ready=False` with a `forbidden` error.

The operator reads Secrets in two places, so `rbac.secretNamespaces` must list both:

| Namespace | Secrets read there |
|---|---|
| each namespace that holds a `Config` | the `Config`'s credentials Secret and `caBundleSecretRef` |
| each namespace whose resources name a Secret of their own, including namespaces that use a `Config` shared through `allowedNamespaces` | `Synthetic` `auth.secretRef` (and the Secrets its cookies and variables name), `OncallTeam` `emailFrom`, `StatusPage` `passwordSecretRef`, `Destination` `headersFrom` (only Secrets labelled `openobserve.ai/destination-headers=true`), and the `tokenSecretRef` of `IngestionToken`, `OpenObserveServiceAccount`, `IncidentIntegration` and `FleetToken` |

Writing Secrets is off by default (least privilege). The kinds that store a
token in a Secret they create and own need it:

| Kind | Needs Secret writes |
|---|---|
| `FleetToken` | always (`tokenSecretRef` is required; the Secret is the only copy of the token) |
| `IngestionToken`, `OpenObserveServiceAccount` | when `tokenSecretRef` is set |
| `IncidentIntegration` | when `tokenSecretRef` is set |

The chart always defines the ClusterRole `<fullname>-secrets-write` (`create`
and `update` on Secrets) but binds it only with `rbac.secretsWrite=true`:
cluster-wide with `rbac.secretsClusterWide=true`, otherwise a Role and
RoleBinding per namespace in `rbac.secretNamespaces`, so list every namespace
that holds such a resource there. Without it those resources report
`SecretWriteForbidden` and create nothing in OpenObserve. The install notes warn
when `config.orgKinds` enables `FleetToken` without `rbac.secretsWrite`.

## Production hardening

The defaults favour a working first install: the operator may read Secrets in
every namespace (`rbac.secretsClusterWide=true`), because the chart cannot know
which namespaces will hold `Config`s. While that is so, the install notes print
a one-line hardening hint. For production, narrow every grant:

| Value | Production setting | Why |
|---|---|---|
| `rbac.secretsClusterWide` | `false` | No cluster-wide Secret read |
| `rbac.secretNamespaces` | the namespaces that hold `Config`s and those whose resources name a Secret of their own (see [RBAC](#rbac)), e.g. `[team-a, team-b, team-c]` | Role and RoleBinding `<fullname>-secrets` (`get` on Secrets) in each, and nowhere else |
| `rbac.secretsWrite` | `false` | No Secret writes; turn on only for the token kinds above (`FleetToken`, or `IngestionToken`, `OpenObserveServiceAccount` and `IncidentIntegration` with `tokenSecretRef`), then scoped to the same namespaces |
| `config.allowedEndpoints` | your OpenObserve URLs | Credentials go only to these endpoints |
| `config.allowAnyEndpoint` | `false` | Never accept an endpoint outside the allowlist |
| `config.allowInsecureEndpoints` | `false` | TLS with verification only; use a `Config`'s `caBundleSecretRef` for a private CA |
| `config.identityKinds`, `config.orgKinds` | `[]` | Org-wide kinds stay off; identity kinds can mint OpenObserve credentials |
| `resources` | requests and limits set | Bounded CPU and memory |

[`values-production.yaml`](values-production.yaml) holds exactly these settings
and ships in the chart package. Copy it, replace the example endpoints and
namespaces, and install with it:

```bash
helm pull openobserve/o2-k8s-operator --untar
cp o2-k8s-operator/values-production.yaml my-values.yaml   # edit endpoints and namespaces
helm install o2-k8s-operator openobserve/o2-k8s-operator \
  --namespace o2operator --create-namespace -f my-values.yaml
```

Or narrow the RBAC of an existing release:

```bash
helm upgrade o2-k8s-operator openobserve/o2-k8s-operator -n o2operator --reuse-values \
  --set rbac.secretsClusterWide=false --set 'rbac.secretNamespaces={team-a,team-b}' \
  --set rbac.secretsWrite=false
```

A `Config` in a namespace that is not listed, or a resource that names a Secret
in such a namespace (for example a `Synthetic`, a `StatusPage` with a
`passwordSecretRef`, or a `Destination` with `headersFrom`, using a `Config`
shared through `allowedNamespaces`), goes
`Ready=False` with a `forbidden` error; add the namespace and upgrade. The plain-manifest install
reaches the same state with a RoleBinding per namespace in place of the
cluster-wide binding; see
[Hardened Secret access](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/security.md#hardened-secret-access).
`tests/production_values_test.yaml` renders `values-production.yaml` and checks
that no Secret access is bound cluster-wide.

## Values

`values.schema.json` validates every value and rejects unknown top-level keys.

| Key | Default | Description |
|-----|---------|-------------|
| `nameOverride` | `""` | Replaces the chart name in resource names and the `app.kubernetes.io/name` label |
| `fullnameOverride` | `""` | Replaces the resource name prefix; `openobserve-operator` keeps most of the manifest install's names (UPGRADING.md lists the rest) |
| `replicaCount` | `2` | Operator replicas; leader election keeps one active |
| `image.repository` | `ghcr.io/openobserve/o2-k8s-operator` | Releases may also be mirrored to `public.ecr.aws/zinclabs/o2operator`; check the tag exists there before switching |
| `image.tag` | `""` | Empty uses the chart's `appVersion` |
| `image.digest` | `""` | `sha256:...`; used instead of the tag when set |
| `image.pullPolicy` | `IfNotPresent` | `Always`, `IfNotPresent` or `Never` |
| `imagePullSecrets` | `[]` | e.g. `[{name: regcred}]` |
| `serviceAccount.create` | `true` | When false, `serviceAccount.name` must name an existing one |
| `serviceAccount.name` | `""` | Empty uses the full name |
| `serviceAccount.annotations` | `{}` | |
| `rbac.secretsClusterWide` | `true` | Bind `get` on Secrets cluster-wide |
| `rbac.secretNamespaces` | `[]` | With `secretsClusterWide=false`: namespaces that get a Secret Role and RoleBinding; list every namespace whose Secrets the operator reads (see [RBAC](#rbac)) |
| `rbac.secretsWrite` | `false` | Bind `create` and `update` on Secrets (`<fullname>-secrets-write`, scoped like the read grant); off by default, needed for the token Secrets of `FleetToken`, `IngestionToken`, `OpenObserveServiceAccount` and `IncidentIntegration` |
| `leaderElection.enabled` | `true` | `--leader-elect`; keep on with more than one replica; must be set (`null` is refused) |
| `config.allowedEndpoints` | `[]` | `O2_ALLOWED_ENDPOINTS`: URL prefixes a `Config` endpoint must match, each `http(s)://host[:port][/path]` with a numeric port of 1 to 65535. Required; `http://` entries also need `allowInsecureEndpoints`, and the install notes warn about them otherwise |
| `config.allowAnyEndpoint` | `false` | `O2_ALLOW_ANY_ENDPOINT`: accept any endpoint |
| `config.allowInsecureEndpoints` | `false` | `O2_ALLOW_INSECURE_ENDPOINTS`: allow `http://` and `tlsVerify: false` |
| `config.identityKinds` | `[]` | `O2_ENABLE_IDENTITY_KINDS`: opt-in org-wide kinds, `[all]` or names of `IngestionToken`, `OpenObserveServiceAccount`, `OpenObserveRole`, `OpenObserveGroup`; Configs also need the annotation `openobserve.ai/org-wide-kinds: identity` |
| `config.promruleCrossNamespaceBindings` | `[]` | `O2_PROMRULE_CROSS_NAMESPACE_BINDINGS`: namespaces whose bindings may read other namespaces' rules (`*` for all) |
| `config.orgKinds` | `[]` | `O2_ENABLE_ORG_KINDS`: org-wide kinds to turn on, `["all"]` or kind names (OrgSettings, AlertCalibrationConfig, FleetSettings, OncallRoutingConfig, FleetConfig, Fleet, FleetToken); off by default, and each Config must consent with the annotation `openobserve.ai/org-wide-kinds: org` |
| `config.orgKindsObserveOnly` | `false` | `O2_ORG_KINDS_OBSERVE_ONLY`: force Observe mode on every org kind (the singletons only read, the fleet kinds write nothing) |
| `config.maxResponseBytes` | `67108864` | `O2_MAX_RESPONSE_BYTES`; must be set (`null` is refused) |
| `config.logLevel` | `info` | `O2OPERATOR_LOG_LEVEL`: `error`, `info`, `debug`, `debug2` or an integer |
| `config.concurrency.{alert,template,destination,pipeline,function,config,dashboard,promrule,folder,stream,savedView,compositeAlert,slo,synthetic,anomalyAlert,downtime,regexPattern,streamPatternAssociation,oncallTeam,oncallOwnershipRule,incidentIntegration,statusPage,statusPageDomain}` | `1` | `*_CONTROLLER_CONCURRENCY`, from 1 to 9007199254740991 (2^53 - 1, the largest integer a values file, which Helm reads as float64, holds exactly; `--set` keeps integers, but the bound is the same for both); an absent or `null` key, such as a new one after `helm upgrade --reuse-values`, also gives `1`. `--reuse-values` keeps a stored count even when `--set` gives `null`, so reset one with `1`. A `config.extraEnv` entry `STATUSPAGE_CONTROLLER_CONCURRENCY` or `STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY` overrides `statusPage` or `statusPageDomain` |
| `config.rateLimit.rps` | `10` | `O2_RATE_LIMIT_RPS`, per OpenObserve endpoint |
| `config.rateLimit.burst` | `20` | `O2_RATE_LIMIT_BURST` |
| `config.http.timeout` | `30s` | `O2_HTTP_TIMEOUT` |
| `config.http.maxConnsPerHost` | `10` | `O2_MAX_CONNS_PER_HOST` |
| `config.http.maxIdleConns` | `100` | `O2_MAX_IDLE_CONNS` |
| `config.http.maxIdleConnsPerHost` | `10` | `O2_MAX_IDLE_CONNS_PER_HOST` |
| `config.http.idleConnTimeout` | `90s` | `O2_IDLE_CONN_TIMEOUT` |
| `config.reconcileIntervalSeconds` | `60` | `RECONCILE_INTERVAL_SECONDS` |
| `config.promruleReconcileIntervalSeconds` | `60` | `PROMRULE_RECONCILE_INTERVAL_SECONDS` |
| `config.resyncIntervalSeconds` | `600` | `RESYNC_INTERVAL_SECONDS`: drift correction; every synced object is written again this often, `0` turns it off; must be set (`null` is refused) |
| `config.statusReadback.enabled` | `true` | `STATUS_READBACK_ENABLED`: read the live state of `Alert`, `SLO` and `Stream` into status and the `Healthy` condition after each successful sync (operator v2.5.0 or later); `false` removes those fields. The annotation `openobserve.ai/status-readback: "false"` turns it off for one resource |
| `config.statusReadback.intervalSeconds` | `300` | `STATUS_READBACK_INTERVAL_SECONDS`: each resource reads at most this often, from 0 to 9223372036; `0` reads on every successful sync, and it may be shorter than `resyncIntervalSeconds` |
| `config.orgCacheTTL` | `""` | `O2_ORG_CACHE_TTL`: how long an organization lookup is reused (operator default `5m`; `"0"` turns it off) |
| `config.clusterName` | `""` | `CLUSTER_NAME`; empty uses the `kube-system` namespace UID |
| `config.skipStreamValidation` | `false` | `SKIP_STREAM_VALIDATION=true` |
| `config.skipApiValidation` | `false` | `SKIP_API_VALIDATION=true` |
| `config.extraEnv` | `{}` | Extra variables in the ConfigMap; a variable the chart sets from a `config.*` value is refused, except `STATUSPAGE_CONTROLLER_CONCURRENCY`, `STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY`, `STATUS_READBACK_ENABLED`, `STATUS_READBACK_INTERVAL_SECONDS` and `VALIDATE_QUERIES`, which earlier charts accepted: they override `config.concurrency.statusPage`, `statusPageDomain`, `config.statusReadback.enabled`, `config.statusReadback.intervalSeconds` and `webhook.validateQueries` and are written as given. A `null` entry is dropped, but `--reuse-values` keeps a stored entry even when `--set` gives it `null`: remove one with `--reset-then-reuse-values` (Helm 3.14 or later) or from exported values, as [UPGRADING.md](../../UPGRADING.md#o2-k8s-operator-060--operator-v250-status-read-back-and-query-validation) shows |
| `webhook.enabled` | `true` | Register the admission webhook; must be set (`null` is refused) |
| `webhook.port` | `9443` | Webhook server port in the pod; must differ from `metrics.port` and `healthPort` |
| `webhook.failurePolicy` | `Fail` | `Fail` or `Ignore` |
| `webhook.timeoutSeconds` | `10` | 1 to 30 |
| `webhook.validateQueries` | `true` | `VALIDATE_QUERIES`: the `Alert` and `SLO` webhooks check SQL and PromQL with OpenObserve's parse-only endpoints (operator v2.5.0 or later) and the check refuses only a query the server calls invalid; any other check result only warns. While OpenObserve is down an `Alert` is still refused by the webhook's earlier organization and destination checks, and an `SLO` is admitted with a warning. All the checks of one admission review share one 4-second budget, so with `webhook.timeoutSeconds` below 10 and `failurePolicy: Fail` a slow server can time out the review and refuse the change |
| `webhook.certManager.enabled` | `false` | Use cert-manager for the serving certificate |
| `webhook.certManager.issuerRef` | `{}` | Existing issuer, e.g. `{kind: ClusterIssuer, name: my-ca}`; `name` is required once any field is set |
| `webhook.certValidityDays` | `3650` | Validity of the certificate Helm generates; at least 1, and `null` is refused. At 30 or less every upgrade renews it |
| `crds.install` | `true` | Install and upgrade the CRDs; must be set (`null` is refused) |
| `crds.keep` | `true` | Annotate the CRDs `helm.sh/resource-policy: keep`; must be set (`null` is refused) |
| `metrics.port` | `8080` | Metrics port (`/metrics`) and metrics Service port; must differ from `healthPort` and, with the webhook on, `webhook.port` |
| `metrics.service.annotations` | Prometheus scrape annotations | `prometheus.io/port` is added as `metrics.port` unless set here |
| `healthPort` | `8081` | Probe port (`/healthz`, `/readyz`); must be set and differ from the other ports |
| `extraArgs` | `[]` | Extra container arguments, e.g. `[--zap-encoder=json]` |
| `pdb.enabled` | `true` | PodDisruptionBudget, rendered only with more than one replica |
| `pdb.minAvailable` | `1` | |
| `resources` | requests 200m / 256Mi, limits 1 CPU / 1Gi | |
| `podSecurityContext` | `{}` | |
| `securityContext` | non-root 65534, read-only root filesystem, no capabilities, `RuntimeDefault` seccomp | Same as `manifests/03-deployment.yaml` |
| `podAnnotations` | `{}` | Merged over the Prometheus scrape annotations; `checksum/config` is the chart's and is refused |
| `podLabels` | `{}` | Merged over the chart's labels; the selector labels `app.kubernetes.io/name`, `app.kubernetes.io/instance` and `control-plane` are refused |
| `priorityClassName` | `""` | |
| `nodeSelector` | `kubernetes.io/os: linux` | |
| `tolerations` | control-plane and master `NoSchedule` | |
| `affinity` | preferred anti-affinity across nodes | Rendered with `tpl`, so it may use `{{ .Release.Name }}` |
| `topologySpreadConstraints` | zone spread, `ScheduleAnyway` | Rendered with `tpl` |
| `terminationGracePeriodSeconds` | `30` | |

## Moving from the manifests or deploy.sh

The plain-manifest install keeps working and will be deprecated in a future
release. The two installs name their objects differently and Helm cannot adopt
objects it did not create, so remove the manifest install's operator objects
(keeping the CRDs and namespace), let Helm adopt the CRDs, and install the
chart, whose `appVersion` (v2.5.0) serves the adopted `StatusPage` and
`StatusPageDomain` CRDs; an `image.tag` you set must be v2.1.0 or later. The steps are in [UPGRADING.md](../../UPGRADING.md#o2-k8s-operator-010--new-chart)
and in the operator's
[Upgrading guide](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/upgrading.md#moving-from-the-manifests-to-helm).

## Maintaining the chart

The CRDs come from the operator repository (`manifests/01-*.crd.yaml`, the single
source of truth) and are copied into `templates/crds/` by
`scripts/sync-crds.sh`, which needs [yq](https://github.com/mikefarah/yq) v4:

```bash
charts/o2-k8s-operator/scripts/sync-crds.sh v2.5.0             # a released operator tag, fetched from GitHub
charts/o2-k8s-operator/scripts/sync-crds.sh ../o2-k8s-operator # an operator checkout
```

It changes nothing unless every input is one complete CRD named after its file
(`01-o2alerts.crd.yaml` must define `alerts.openobserve.ai` with names, scope and
versions with a schema), and it never overwrites a file in `templates/crds/`
that it did not generate.

For each new operator release:

1. Set `appVersion` in `Chart.yaml` to the operator tag (for example `"v2.5.0"`),
   only once that release's image is public: `docker manifest inspect
   ghcr.io/openobserve/o2-k8s-operator:v2.5.0` must succeed without logging in.
2. Run `scripts/sync-crds.sh <tag>` and review the CRD diff.
3. Mirror any change to the operator's `manifests/02-rbac.yaml`,
   `manifests/04-webhook.yaml`, `manifests/02-configmap.yaml` (new settings) or
   `manifests/03-deployment.yaml` in the templates, `values.yaml`,
   `values.schema.json` and `tests/`. The operator's CI runs
   `scripts/chart-parity.sh` and its e2e suite against this chart's `main`, so a
   missed RBAC or webhook change fails there.
4. Bump `version` in `Chart.yaml`: patch for CRD or image-only changes, minor
   for new values, major for anything that breaks existing values or names.
   Move the `--version` of the [Upgrade](#upgrade) command to it.
5. Add an entry to [UPGRADING.md](../../UPGRADING.md) when the upgrade needs a
   manual step (for example a CRD change that needs `crds.install=true`, or a
   renamed value).
6. Run the tests below.

## Testing the chart

```bash
helm lint --strict charts/o2-k8s-operator
helm lint --strict charts/o2-k8s-operator -f charts/o2-k8s-operator/values-production.yaml
helm unittest charts/o2-k8s-operator       # helm-unittest v1.0.3, as in CI
charts/o2-k8s-operator/scripts/sync-crds_test.sh
charts/o2-k8s-operator/scripts/docs_test.sh
charts/o2-k8s-operator/scripts/crd-validation_test.sh
charts/o2-k8s-operator/scripts/reuse-values_test.sh   # helm upgrade --reuse-values from 0.1.x
charts/o2-k8s-operator/scripts/webhook-cert_test.sh   # needs openssl
```

The operator repository's `INSTALL_METHOD=helm make e2e` installs this chart
(with the operator's current CRDs) into kind with OpenObserve and applies every
example.
