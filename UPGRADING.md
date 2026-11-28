# Upgrading the OpenObserve Helm charts

This document highlights upgrades that need manual attention. If a chart version is
**not** listed here, upgrading is expected to be a straight `helm upgrade` with no manual
steps. Chart versions follow [Semantic Versioning](https://semver.org/); a bump in the
**major** chart version signals a potentially breaking change to the chart itself.

> Tip: always review the rendered diff before applying an upgrade:
>
> ```bash
> helm diff upgrade <release> openobserve/<chart> -f your-values.yaml   # requires the helm-diff plugin
> ```

## How to read this file

- **App upgrades** — bumping the OpenObserve application (`appVersion`), e.g. `0.9.x → 0.10.x`.
  Application-level breaking changes (schema/meta-store migrations, renamed env vars) are the
  application's own; check the [OpenObserve release notes](https://github.com/openobserve/openobserve/releases).
- **Chart upgrades** — breaking changes to the chart templates/values themselves (renamed
  values, moved keys, renamed resources).

## Chart changes

### openobserve-standalone — Postgres DSN moved to the Secret

`ZO_META_POSTGRES_DSN` is now rendered into the **Secret** instead of the plaintext ConfigMap,
and a new `auth.ZO_META_POSTGRES_DSN` takes precedence over `config.ZO_META_POSTGRES_DSN` when
set. No values change is required — the existing `config.ZO_META_POSTGRES_DSN` is still honored
and the StatefulSet consumes it via `envFrom`. This is transparent on `helm upgrade`.

### openobserve / openobserve-standalone — cert-manager issuer annotation

The default `ingress.annotations` no longer hardcodes `cert-manager.io/issuer: letsencrypt`.
- If you rely on the **built-in** Issuer, set `certIssuer.enabled: true` — the annotation is then
  injected automatically.
- If you use your **own** `cert-manager.io/cluster-issuer`, just set it under `ingress.annotations`;
  there is no longer a conflicting `issuer` annotation.

### openobserve-standalone — persistence.enabled now gates the PVC

`persistence.enabled: false` now actually removes the data `volumeClaimTemplate` and backs `/data`
with an ephemeral `emptyDir`. Previously the PVC was always created. If you were setting
`persistence.enabled: false` and unknowingly still getting a PVC, you will now get ephemeral
storage — set it back to `true` if you need the PVC.

### openobserve-collector 0.5.0 — scrape `sample_limit` moved to `gateway.prometheus.sampleLimit`

The `cadvisor` and `prometheus-autodiscovery` jobs no longer carry a literal `sample_limit`
in `gateway.receivers.prometheus.config.scrape_configs`; the template sets it from
`gateway.prometheus.sampleLimit` (default `10000`; `0` = no per-job limit). Default installs render
unchanged. If you override `scrape_configs`, a `sample_limit` you set on either job still
wins — but if your copy **omits** it on either job (to run unlimited, or to inherit a
`global.sample_limit`), that job now gets 10000: set `gateway.prometheus.sampleLimit: 0`
to keep the previous behavior.

### openobserve-collector 0.5.1 — collector 0.163.1 renames `container.image.tag`

The gateway now emits `container.image.tags` (an array) instead of `container.image.tag`: upstream
k8sattributes stops emitting the old key from collector 0.161. In OpenObserve the
fields change name and shape: on metrics `container_image_tag` becomes `container_image_tags`, and
on traces `service_container_image_tag` becomes `service_container_image_tags`. The new value is
stored as a JSON array string, so update saved queries, dashboards and alerts that filter on it:
`container_image_tag = '1.25'` becomes `container_image_tags = '["1.25"]'`.

Also from 0.161, `container.cpu.usage`, `k8s.pod.cpu.usage` and `k8s.node.cpu.usage` are computed
as the rate of the matching `*.cpu.time` counter between scrapes, so they are not reported on the
first scrape after an agent starts.

### openobserve-collector 0.6.0 — eBPF tracing; Go `Instrumentation` deprecated

The new `ebpf` values add an optional eBPF tracing DaemonSet. It is off by default, and with
`ebpf.enabled: false` the chart renders the same resources as 0.5.1, so upgrading needs no
action. To enable it, the OpenTelemetry Operator must be **v0.142.0 or later** (tested with v0.161.0): older operators
reject or silently drop `spec.hostPID`, and the pods then trace nothing. If that happened, upgrading
the operator does not restore the field: run `helm upgrade --force` (`--force-replace` on Helm 4), or delete the
`<fullname>-ebpf` `OpenTelemetryCollector` and upgrade. The release namespace must also allow
privileged pods.

The Go `Instrumentation` resource (`openobserve-go`) and `autoinstrumentation.goImageVersion`
are deprecated and will be removed in a later release; they keep working in 0.6.0. To migrate a
pod, remove its `instrumentation.opentelemetry.io/inject-go` annotation and select the app with
`ebpf.trace` (port, executable path or command line). Don't select a pod with `ebpf.trace` while
it still uses the Go sidecar, or its spans are duplicated.

### openobserve 1.0.3 / openobserve-standalone 1.0.2 — service graph settings for OpenObserve 1.2.0

OpenObserve 1.2.0 removes the first-generation service graph job. Its settings
`O2_SERVICE_GRAPH_PROCESSING_INTERVAL_SECS`, `O2_SERVICE_GRAPH_QUERY_TIME_RANGE_MINUTES` and
`O2_SERVICE_GRAPH_EXCLUDE_INTERNAL_SPANS` are gone from `enterprise.parameters` and are ignored by
the server; remove them from your values. The rollup that replaces it is tuned with
`O2_SERVICE_GRAPH_INTERVAL_SECS` and `O2_SERVICE_GRAPH_FLUSH_SECS` (both default `60`).

`enterprise.parameters.O2_SERVICE_GRAPH_ENABLED` now defaults to `"true"`, matching the server's
default, so enterprise installs start building the service graph after the upgrade. Set it to
`"false"` to keep it off. If a collector in front of OpenObserve also runs the OpenTelemetry
`servicegraph` connector for the same organization, the service graph page uses only OpenObserve's
series, but your own PromQL over `traces_service_graph_*` counts every request twice unless it
matches `trace_stream` (see the openobserve-collector 0.7.0 entry below).

The new `config.ZO_SSRF_ALLOW_LOOPBACK`, `config.ZO_SKIP_SSRF_CHECKS`, `config.ZO_SSRF_ALLOWED_CIDRS`
and `config.ZO_SSRF_ALLOWED_HOSTS` keys, and `enterprise.parameters.O2_AGENT_SIGNALS_PROCESSING_INTERVAL_SECS`,
expose existing server settings with the server's defaults; they need no action.

### openobserve-collector 0.7.0 — `servicegraph` connector off by default

The gateway still defines the `servicegraph` connector but no longer puts it in its pipelines, so
it stops sending the `traces_service_graph_*` metrics. OpenObserve Enterprise builds the service
graph from traces on the server and writes metrics under the same names. If you rely on the
connector's metrics (for example with the open-source edition), add `servicegraph` back to the
metrics receivers and traces exporters as shown in
[traces.md — Service Graph](charts/openobserve-collector/docs/traces.md#service-graph).

### openobserve 1.0.4 / openobserve-standalone 1.0.3 — shared secret between OpenObserve and the report server

The charts now create a Secret `<fullname>-report-server` holding `ZO_REPORT_SERVER_SECRET`, so
OpenObserve and the report server share one secret; newer report-server images refuse to start
without it. If `auth.ZO_REPORT_SERVER_SECRET` is empty, the chart generates a random value on install
and keeps it on later `helm upgrade`s. It is injected only into the pods that use it: ingester,
scheduler and reportserver (in openobserve-standalone, the single OpenObserve pod), which restart
once when it first appears. The Secret is created also with `externalSecret.enabled`, so no change
to your own Secret is needed.

With `helm template` or ArgoCD, the chart cannot read the existing Secret, so an empty value
changes on every render: set `auth.ZO_REPORT_SERVER_SECRET` explicitly.

### openobserve 1.1.3 / openobserve-standalone 1.1.3 — master encryption key reaches OpenObserve

`enterprise.parameters.ZO_MASTER_ENCRYPTION_KEY` was rendered as `ZO_MASTER_ENCRYPTION_KEY`, a name
OpenObserve never reads, so installs that set it ran with no master key. The chart now renders it as
`O2_MASTER_ENCRYPTION_KEY` in the chart's Secret, and `ZO_MASTER_ENCRYPTION_ALGORITHM` as
`O2_MASTER_ENCRYPTION_ALGORITHM` in the ConfigMap, only when set. The OpenObserve pods restart once.

If you set the key, check it before upgrading, because OpenObserve now reads it:

- An invalid key, or an algorithm other than `aes-256-siv`, makes every OpenObserve pod fail at
  boot. The key must be 64 random bytes, base64-encoded, for example from
  `openssl rand -base64 64 | tr -d '\n'`. If you do not want encryption at rest, clear both values.
- A valid key turns on encryption at rest for the first time: at boot OpenObserve re-encrypts the
  stored secrets with it. From then on keep the key; if you lose it, those secrets cannot be read.

If you set `O2_MASTER_ENCRYPTION_KEY` through `extraEnv` as a workaround, that value still wins and
you can now remove it. With `externalSecret.enabled`, add `O2_MASTER_ENCRYPTION_KEY` to your own
Secret instead.

### openobserve 1.1.4 / openobserve-standalone 1.1.5 — tokens and the Dex config move to Secrets; report-server autoscaling key

**Top-level `autoscaling.enabled` is no longer read (openobserve).** It only ever affected the
report server: it removed `replicas:` from its Deployment (so it ran one pod) and created an HPA
that never worked, because it targeted a StatefulSet. If you set `autoscaling.enabled: true`, the
chart now fails to render with a message, instead of silently scaling the report server to
`replicaCount.reportserver` (default `0`). Before upgrading, remove it and set one of:

- `autoscaling.reportserver.enabled: true` to autoscale the report server with a working HPA
  (`autoscaling.reportserver.minReplicas`, default 1), or
- `replicaCount.reportserver: 1` (or the number you want) to keep a fixed count.

`autoscaling.enabled: false` is accepted and changes nothing. If you already set
`autoscaling.reportserver.enabled: true`, it had no effect before; it now creates the HPA, so the
report server (when `reportserver.enabled`) runs at least `autoscaling.reportserver.minReplicas`
pods.

**Values moved from the ConfigMap to the chart's Secret.** The values and their keys in
`values.yaml` are unchanged, and OpenObserve pods get the same environment, so no values change is
needed:

- openobserve: `ZO_INTERNAL_GRPC_TOKEN`, `ZO_USAGE_REPORTING_CREDS`, `O2_SUPER_CLUSTER_GRPC_TOKEN`,
  `ZO_ALERT_CHART_SIGNING_KEY`, `ZO_NATS_PASSWORD` and `O2_DEX_CLIENT_SECRET` (the last only when
  enterprise and Dex are enabled). `ZO_REPORT_USER_PASSWORD` is dropped from the ConfigMap, since
  the Secret already set it and took precedence.
- openobserve-standalone: `ZO_INTERNAL_GRPC_TOKEN`, `ZO_TRACING_HEADER_VALUE`,
  `ZO_USAGE_REPORTING_CREDS`, `ZO_ALERT_CHART_SIGNING_KEY` and `ZO_RUM_CLIENT_TOKEN`.

If your own tooling or `extraEnv` reads these keys from the ConfigMap (`configMapKeyRef`), read them
from the Secret instead. With `externalSecret.enabled` (openobserve) they stay in the ConfigMap,
because the chart's Secret is not used; add them to your own Secret, which takes precedence (see
the `externalSecret` example in `values.yaml`).

**Dex config is a Secret (openobserve).** `<fullname>-dex` is now a Secret instead of a ConfigMap,
mounted at the same path. Anything that patched or read that ConfigMap must target the Secret.
`helm upgrade` deletes the old ConfigMap. If you deploy with Argo CD or another tool that doesn't
prune, delete the ConfigMap `<fullname>-dex` yourself, because it still holds the old config,
including the client secret and any connector credentials.

**OpenFGA datastore URI (openobserve).** It moves from an inline env value to a new Secret,
`<fullname>-openfga-datastore`. OpenFGA no longer loads the chart's main Secret through `envFrom`:
it reads only `OPENFGA_*` variables and that Secret has none, so it was only handing OpenFGA the
app's credentials. With `externalSecret.enabled`, OpenFGA still loads your Secret, so
`OPENFGA_DATASTORE_URI` can come from there as before.

**Restarts.** The OpenObserve components, the report server, o2ai, OpenFGA and Dex restart once on
upgrade. From now on the OpenObserve components, the report server, o2ai and Dex restart when any
value in the chart's Secret changes (`checksum/secret`), and Dex also restarts when its config
changes. These checksums hash only the Secrets' values, not their labels, so a chart version bump
on its own doesn't restart Dex. OpenFGA restarts only when its datastore URI changes: the chart's
Secret holds no `OPENFGA_*` values.

**Probes (off by default).** With `probes.dex.enabled` or `probes.openfga.enabled`, readiness
calls `/healthz` on the component's web port and liveness/startup check that the port is open.
Previously these probes pointed at the wrong port and crash-looped the pods.

### openobserve 1.1.11 — example LDAP bind password replaced with a placeholder

The default LDAP connector in `enterprise.dex.config.connectors` (pointing at the sample server
`openldap:389`) no longer ships a usable `bindPW`: it is now `"<YOUR_LDAP_BIND_PASSWORD>"`. The
sample OpenLDAP in `examples/openldap.yaml` uses the same placeholder for `LDAP_ADMIN_PASSWORD`.

**Affected:** releases with Dex enabled that deployed the sample OpenLDAP and rely on the chart's
default `connectors` list. After `helm upgrade`, Dex gets the placeholder as `bindPW` while your
OpenLDAP keeps its old admin password, so Dex cannot bind and LDAP logins fail. The error shows in
Dex (its login page and logs), not in OpenObserve. Native root login keeps working.

Before upgrading, set `enterprise.dex.config.connectors` in your values file with your own `bindPW`.
Helm replaces lists as a whole, so copy the full `connectors` list from the chart's `values.yaml`,
not just `bindPW`. If you already upgraded, add it and run `helm upgrade` again.

**Not affected:** releases that already define their own `enterprise.dex.config.connectors`, and
releases with Dex disabled.

### openobserve 1.1.12 — Gateway API metrics block needs Envoy Gateway v1.2+

With `gateway.enabled`, `/metrics` and `/api/metrics` are now answered with 403 by an Envoy Gateway
`HTTPRouteFilter`. They used to get a 500: the `EnvoyPatchPolicy` meant to answer them targeted the
HTTPRoute, which Envoy Gateway does not support, so it never applied. That policy is no longer
rendered. `HTTPRouteFilter` exists from **Envoy Gateway v1.2**; on an older version, `helm install`
and `helm upgrade` with `gateway.enabled` fail with `no matches for kind "HTTPRouteFilter"`.

### openobserve 1.2.0 / openobserve-standalone 1.2.0 — credentials generated per install

The charts no longer ship shared credentials. `values.yaml` has no default root email or password,
tracing header, Dex client secret, or Postgres or pgAdmin password. Credentials
you leave empty are generated once per install, and no upgrade changes them.

**How it works.** A hook Job, `<fullname>-secret-generator`, runs before every install, upgrade and
Argo CD sync (Helm `pre-install,pre-upgrade`, Argo CD `PreSync`). It creates the Secret
`<fullname>-generated`, plus `<fullname>-postgres-generated` for the bundled Postgres, only if it
is missing. After that it only adds keys that are missing. It never changes or deletes a value. It
behaves the same with `helm install/upgrade`, `helm template | kubectl apply` and Argo CD, because
it does not rely on `lookup`. Pods read the generated values through `env`. A value you set in
`values.yaml`, `externalSecret`, `auth.existingRootUserSecret` or `extraEnv` always wins.

| Generated when empty | openobserve | openobserve-standalone |
|---|---|---|
| Root email (`root-<random>@openobserve.local`) and password (32 characters) | ✓ (not with `externalSecret`) | ✓ (not with `existingRootUserSecret`) |
| Report-server user (same as root) | ✓ | – |
| `ZO_TRACING_HEADER_VALUE` (Basic auth from the root pair) | ✓ | ✓ |
| `ZO_INTERNAL_GRPC_TOKEN` | ✓ (new installs only) | ✓ (new installs only) |
| `ZO_EXT_AUTH_SALT` (new `auth.ZO_EXT_AUTH_SALT`) | ✓ (new installs only) | ✓ (new installs only) |
| Dex client secret (passed to Dex with `secretEnv`) | ✓ | – |
| Bundled Postgres password and DSNs, pgAdmin password | ✓ | – |
| MCP login for o2ai | – | uses the effective root user |

**Existing releases: nothing changes unless you opt in.** On the first upgrade the Job sees that the
release already exists, because the chart ConfigMap is more than 2 minutes older than the Job. It
copies the values the release uses today (root user, Dex client secret, Postgres password) into
`<fullname>-generated`, so OpenObserve, Dex, OpenFGA and Postgres keep the same credentials. It
does not generate a gRPC token or a salt for an existing release, because the server keeps the
ones it stored. A changed salt would break presigned URLs and ext-token logins. If detection is
wrong for your setup, set `secretGenerator.existingRelease` to `"true"` or `"false"`.

What you will notice on that first upgrade:

- Pods restart once, because their spec changes (new `env` and `envFrom` entries).
- If the release still uses a published default (`Complexpass#123`, `example-app-secret`,
  `Batman123`, ...), `helm upgrade` prints a WARNING with rotation steps. It never prints the value.
- The chart Secret drops the root user, tracing header and gRPC token keys. Helm and Argo CD
  leave the old keys in the live Secret's `data`; the explicit `env` entries override them.
- With the bundled Postgres, the CloudNativePG role now reads `<fullname>-postgres-generated`
  (same password). Helm removes the old `<fullname>-openobservepguser` Secret.
- pgAdmin gets a new random `PGADMIN_DEFAULT_PASSWORD`. pgAdmin reads it only on its first start,
  so an existing pgAdmin keeps its login.
- The Dex client secret now defaults to empty (generated) instead of the `<YOUR_CLIENT_SECRET>`
  placeholder from 1.1.11. A new install that sets that placeholder, or the older
  `example-app-secret`, fails.

**New installs.**

- Read the root credentials with the commands that `helm install` prints:
  `kubectl get secret <fullname>-generated -o jsonpath='{.data.ZO_ROOT_USER_PASSWORD}' | base64 -d`.
- A `helm install` that explicitly sets a published default fails. `helm template` and Argo CD
  cannot see the cluster, so for them it is only a NOTES warning.
- Pods wait (`CreateContainerConfigError`) until the Job has created the Secret. If you install with
  `--no-hooks`, or Argo CD skips hooks, run the Job yourself or set every credential.

**`helm uninstall` keeps the generated Secrets.** They are not part of the release, so a
reinstall with the same name gets the same credentials. Delete them only together with the data
they belong to.

**Opting out.** With `secretGenerator.enabled: false` there is no Job, and the render fails unless
the root user, Postgres password, pgAdmin password and Dex client secret are set (or come from
`externalSecret`).

**Hook Job requirements.** It runs `alpine/kubectl` (`secretGenerator.image`) as a non-root user
with a read-only root filesystem. A namespaced Role lets it `get` the release's own Secrets,
ConfigMap and Job, `patch` the generated Secrets, and `create` Secrets. RBAC cannot limit
`create` by name. The Role, its ServiceAccount and the Job are deleted once the Job succeeds.

## Application upgrades

For OpenObserve application upgrades (the `appVersion` / image tag), always consult the
upstream release notes for migration steps before upgrading:
<https://github.com/openobserve/openobserve/releases>.

### otel-fleet-collector 0.4.0 — node IP, /hostfs and wider RBAC

Agents now get `K8S_NODE_IP` and, with `agent.hostMetrics.enabled: true` (the default), the
node's `/` mounted read-only at `/hostfs`. A plain `helm upgrade` is enough: when `extraEnv`
already sets `K8S_NODE_IP`, or `extraVolumes` / `extraVolumeMounts` already provide a `hostfs`
volume or a `/hostfs` mount, the chart leaves its own out, and you can drop yours afterwards. Set
`agent.hostMetrics.enabled: false` to keep the node's root filesystem out of the pod.

The agent ClusterRole adds `nodes/proxy` (kubeletstats reads the kubelet's `/pods`). The gateway
ClusterRole adds `nodes/metrics`, `nodes/proxy`, `/metrics`, `/metrics/cadvisor`, ingresses,
network policies, storage classes, limit ranges and service accounts; configmaps, RBAC objects
and CRDs need `gateway.clusterRole.sensitiveObjects: true`.

### otel-fleet-collector 0.1.1 — runs as root when collecting host logs

With `hostLogs.enabled: true` (the default) the supervisor container now runs as root with the
`DAC_READ_SEARCH` capability, because node log files under `/var/log/pods` are root-owned and
not world-readable; 0.1.0 ran as uid 65532 and the `filelog` receiver read nothing. The init
container re-chowns the state directory on each node to root, so a plain `helm upgrade` is
enough. Set `hostLogs.enabled: false` to keep the non-root setup (and no host log collection).
