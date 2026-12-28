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

### openobserve-collector 0.12.0 — batch processor replaced by exporter batching

The deprecated OpenTelemetry Collector `batch` processor is gone. Batching now happens in each
exporter's `sending_queue.batch`, with the same sizes as before (`min_size: 2000`,
`max_size: 5000`, `flush_timeout: 5s`, `sizer: items`). The queue is now counted in records
(`sizer: items`, `queue_size: 1000000`): batching happens after the queue, so the upstream
default of 1000 requests would hold only about 100,000 log lines during an outage. See the
[OpenTelemetry announcement](https://opentelemetry.io/blog/2026/collector-batching-migration/).

- Default values need no change.
- If you override `agent.service`, `gateway.service`, or a pipeline's `processors` list and it
  still names `batch`, remove `batch` from the list. The chart now fails at render time with a
  message naming the pipeline, instead of deploying a collector that cannot start.
- If you set `agent.processors.batch` or `gateway.processors.batch` (for example to keep
  requests under an ingest limit), move those settings to `exporters.<name>.sending_queue.batch`
  (`send_batch_size` → `min_size`, `send_batch_max_size` → `max_size`, `timeout` →
  `flush_timeout`). The chart fails at render time if `processors.batch` is set but no pipeline
  uses it, so the tuning is never silently ignored. Defining a `batch` processor and listing it
  in a pipeline yourself is still allowed.
- If you set `sending_queue.queue_size` yourself, it counted requests until now and counts records
  from 0.12.0. Do one of these:
  - Set a size in records, such as the new default of `1000000`.
  - Set `sizer: requests` next to your `queue_size` to keep counting requests.

  The chart fails at render time if `queue_size` is smaller than `batch.min_size` in the same unit,
  because the collector would not start. A larger leftover value, such as `5000`, does start, but
  holds only that many records.
- The eBPF collector's `otlphttp/gateway` exporter reads `exporters.otlphttp/openobserve.sending_queue`,
  so overrides there apply to it too, except `storage`: the eBPF collector has no storage extension.
- If you replace `exporters` with your own exporters, add a `sending_queue` to keep batching.
  `sending_queue: {batch: {}}` uses the upstream defaults (`min_size: 8192`,
  `flush_timeout: 200ms`), not the chart's previous sizes. To keep the previous behaviour:

  ```yaml
  exporters:
    otlphttp/openobserve:
      # endpoint, headers ...
      sending_queue:
        sizer: items
        queue_size: 1000000
        batch:
          flush_timeout: 5s
          min_size: 2000
          max_size: 5000
          sizer: items
  ```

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

### openobserve 1.1.13 / openobserve-standalone 1.1.9 — single-instance Postgres, NOTES, SMTP placeholders

- **Bundled Postgres with `postgres.spec.instances: 1` (openobserve).** `ZO_META_POSTGRES_RO_DSN`
  pointed at the `<fullname>-postgres-ro` Service, which routes only to replicas and has no
  endpoints with one instance. OpenObserve then failed at start-up ("failed to get db schema
  version ... pool timed out"). With fewer than 2 instances the read-only DSN now uses the primary
  (`-rw`). Two or more instances are unchanged.
- **Standalone NOTES.txt** printed `port-forward svc/openobserve-router`, a Service this chart does
  not create. It now names the chart's own Service.
- **SMTP placeholders (openobserve).** `auth.ZO_SMTP_USER_NAME` and `auth.ZO_SMTP_PASSWORD` default to
  empty instead of made-up strings. If you rely on SMTP you already set both. Because the chart
  Secret changes, pods restart once on upgrade.

### openobserve 1.1.14 / openobserve-standalone 1.1.10 — `statusPageDomains` (off by default)

Both charts gain a `statusPageDomains` block for built-in TLS on status page custom domains (see the
chart READMEs). With `statusPageDomains.enabled: false`, the default, the chart adds no domain
resources, ports or settings. The version bump changes the `helm.sh/chart` label. That label is part
of the ConfigMap that feeds the `checksum/*config` pod annotations, so the OpenObserve pods restart
once on upgrade, as they do on any chart version bump. `helm upgrade --reuse-values` from an earlier
chart version works: the block is absent from the stored values and the
feature stays off.

Turning it on adds container ports, a `preStop` delay and a `ClusterIP` Service for the listener. The
chart creates no load balancer: attach your own to that Service (see the chart READMEs). The chart
holds no domain key and renders none: the app reads `ZO_STATUS_PAGE_DOMAIN_ENCRYPTION_KEY` or derives
the key from the master key. Put the variable in the top-level `extraEnv` (see the chart READMEs), or
reuse a master key you already have. With `externalSecret.enabled` (openobserve only) the chart ignores
`enterprise.parameters.ZO_MASTER_ENCRYPTION_KEY`, so the master key must be `O2_MASTER_ENCRYPTION_KEY`
in your own Secret, or you use the `extraEnv` variable. Do not set a new master key only for this
feature: it turns on encryption at rest for the whole installation, an invalid value stops every pod
at boot, and losing it makes stored secrets unreadable (see the "master encryption key reaches
OpenObserve" entry above). With neither key set the feature reports `no_key` and the rest of
OpenObserve keeps running.

Proxy mode, the other way to run custom domains, needs no chart value: it is one variable set through
the top-level `extraEnv` (see the "Proxy mode" section of the chart READMEs). If this installation already serves
custom domains behind your proxy: after the upgrade to the minimum version, custom domains are off
until you set the mode. Existing domains keep being served meanwhile, and none can be added or
verified. Once the mode is on, every domain is checked for its TXT record; a domain whose record was
removed has 72 hours to get it again, so tell the owners first.

### openobserve-collector 0.11.0 — gateway fills `service.version` from the container image

The gateway's `k8sattributes` now fills `service.version` in the OpenTelemetry order: the
`resource.opentelemetry.io/service.version` pod annotation, then the `app.kubernetes.io/version`
label, then the image tag and digest from the pod spec. Before, it used only the label. Traces, OTLP
logs and OTLP metrics that pass through the gateway from a pod without the label now carry the image
tag, such as `1.4.2`, `latest` or `1.4.2@sha256:...`; a `service.version` the SDK already set is kept.
The gateway also adds `container.image.repo_digests`, and turns every `resource.opentelemetry.io/<key>`
pod annotation into the `<key>` resource attribute, so such an annotation now overrides the
`app.kubernetes.io/name` label for `service.name`. No values change is needed. If you override
`gateway.processors.k8sattributes.extract`, copy the new keys into your copy.

### openobserve 1.1.18 — OpenFGA pinned and sized

With `enterprise.openfga.enabled: true`, OpenFGA now runs `openfga/openfga:v1.22.1` instead of `latest`, with
2 replicas, a PodDisruptionBudget and `resources.openfga` defaulting to requests 500m / 256Mi and limits 2 / 1Gi.
- The cluster must fit 2 × 500m CPU of requests for OpenFGA. A rollout briefly runs `replicas + 1` pods
  (`maxSurge: 1`), so Postgres must accept (`replicas` + 1) × `datastore.maxOpenConns` (default 30) OpenFGA
  connections, up from 2 × 30 during a rollout of the old single replica. Set `enterprise.openfga.replicas: 1` to
  keep the old pod count.
- `resources.openfga` is no longer empty by default, and Helm merges your value over the new default. A partial
  override such as `resources.openfga: {limits: {cpu: 200m, memory: 200Mi}}` now also gets requests 500m / 256Mi,
  so requests exceed limits and the upgrade is rejected. Set both `requests` and `limits`, or remove the one you
  do not want with `null` (for example `requests: null`).
- An explicit `resources.openfga: {}` no longer gives the old 100m-200m CPU: Helm merges it with the new defaults.
- If your nodes already pulled a `latest` newer than v1.22.1, set `enterprise.openfga.image.tag` to that version
  before upgrading, and add it to `listTestedTags` only after testing it.
- Rendering fails when `requestTimeoutMs` or `listObjectsDeadlineMs` is below 3000, or when
  `listObjectsDeadlineMs` is above `requestTimeoutMs + 3000`.

### openobserve 1.1.19 / openobserve-standalone 1.1.13 — Dex gets only its client secret, `loadBalancerSourceRanges`

**Dex gets only its client secret from the chart's Secret (openobserve).** Dex used to load the
whole Secret through `envFrom`, including the root, S3, database and SMTP credentials. It now gets
`O2_DEX_CLIENT_SECRET` only. If your Dex config references other variables from that Secret (a
connector value like `$ZO_SMTP_PASSWORD`), pass them with `enterprise.dex.extraEnv`. With
`externalSecret.enabled` nothing changes: Dex still loads your Secret. Dex's pod spec changes, so it
restarts on upgrade (as all pods do on a chart version change).

**`loadBalancerSourceRanges` for LoadBalancer Services.** `service.loadBalancerSourceRanges`
(router, and the standalone Service) and `serviceIngester.loadBalancerSourceRanges` restrict which
client CIDRs can reach a `LoadBalancer`. They are empty by default, so nothing changes unless you
set them. A LoadBalancer publishes the internal gRPC port (5081) as well as HTTP.

**The packaged chart no longer contains `examples/` or `basic_check.sh` (openobserve).** They
were never installed; they remain in the Git repository.

### openobserve 1.1.22 / openobserve-standalone 1.1.14 — `reportServerSecret.existingSecret`

Both charts gain `reportServerSecret.existingSecret`, the name of a Secret in the release namespace
holding `ZO_REPORT_SERVER_SECRET`. With it set, the chart creates no `<fullname>-report-server`
Secret, the pods read the value from yours, and they carry no `checksum/report-server-secret`
annotation, so rotating the value needs a restart you do yourself. Use it when you render with
`helm template` or Argo CD: without `lookup` the chart generates a new value on every render, and
its checksum restarts the pods that read it on every sync. Empty, the default, changes nothing. The
version bump restarts the OpenObserve pods once, as any chart version bump does.

If you move an existing installation to it, copy the current value into your Secret first, or the
report server and OpenObserve pick up the new one together on their next restart.

Do not name the chart's own `<fullname>-report-server` Secret: the chart stops rendering it, so
Helm deletes it on that upgrade and the pods that read it fail to start.

### openobserve 1.1.23 — `auth.ZO_REPORT_USER_EMAIL` and `auth.ZO_REPORT_USER_PASSWORD` take effect

The chart Secret always gave the report server the root user's email and password, so
`auth.ZO_REPORT_USER_EMAIL` and `auth.ZO_REPORT_USER_PASSWORD` had no effect. They now do. Empty, the
default, still means the root user, so nothing changes unless you set them. With
`externalSecret.enabled` nothing changes either: the pods read your Secret.

If you set either value earlier, it starts to apply on this upgrade. The report server then logs in
as that user, so the user must exist in OpenObserve and be able to open the dashboards it reports
on. Every OpenObserve pod also gets `ZO_REPORT_USER_PASSWORD` from the chart Secret and pairs it with
`config.ZO_REPORT_USER_NAME` when it generates reports itself; if you set `config.ZO_REPORT_USER_NAME`,
set it to the same user as `auth.ZO_REPORT_USER_EMAIL`.

### openobserve 1.1.24 / openobserve-standalone 1.1.15 — O2 AI internal secret is generated when unset

With `enterprise.o2ai.enabled: true`, the secret shared by OpenObserve and O2 AI (`auth.O2_AI_INTERNAL_SECRET`) is
now required: without it, newer O2 AI and OpenObserve Enterprise images start, log an error and refuse AI approvals
and identity-bound AI actions. With O2 AI off, this change has no effect.

- **Value set:** nothing changes, except that O2 AI in openobserve-standalone restarts once (its secret variable
  becomes optional).
- **Value empty:** `helm upgrade` generates a random value, stores it in the chart Secret under
  `O2_AI_INTERNAL_SECRET` and keeps it on later upgrades. O2 AI and every OpenObserve pod restart once. The chart
  generates it only when its Secret is already in the cluster, so a first `helm install` gets none until the next
  `helm upgrade`, and `helm template` or ArgoCD never get one (a value generated there would change on every
  render and restart the pods on each sync). In those cases set it explicitly (`openssl rand -hex 32`); until a
  value exists, `helm install` and `helm upgrade` print a warning. With `helm template` or ArgoCD only O2 AI
  restarts once, because it now always gets the (optional) secret variable.
- **`enterprise.o2ai.extraEnv` sets `O2_INTERNAL_API_SECRET`:** the chart generates no new value (it keeps one it
  already stored). Give OpenObserve the same value as `O2_AI_INTERNAL_SECRET` in the top-level `extraEnv`.
- **`externalSecret.enabled: true` (openobserve):** add an `O2_AI_INTERNAL_SECRET` key to your Secret before
  upgrading. Without the key O2 AI still starts, but refuses AI approvals and identity-bound AI actions until it exists.
- **OpenObserve image older than v1.1.0:** it does not send the secret, so incident root-cause analysis
  (`sre-rca`) gets 401 from O2 AI. Upgrade the image together with the chart.

### o2-k8s-operator 0.1.0 — new chart

The [OpenObserve Kubernetes operator](https://github.com/openobserve/o2-k8s-operator)
(`appVersion` `v2.0.0`) is now installed with this chart. Before this chart it was
installed from the operator repository with `kubectl apply -f install.yaml` or
`./deploy.sh`; that install keeps working for now and will be deprecated.

`config.allowedEndpoints` is required: with it empty, every `Config` is refused
(`Ready=False`, reason `EndpointRefused`) and the install notes say so.

**Moving an existing `install.yaml` or `deploy.sh` install to the chart.** Helm
cannot adopt the old objects and their names differ (`openobserve-operator`
against `<release>-o2-k8s-operator`), so remove the old operator objects but
**keep the CRDs and the namespace**; deleting a CRD deletes every resource of
that kind. Do not use `deploy.sh --uninstall` or `kubectl delete -f install.yaml`:
both delete the CRDs.

`StatusPage` and `StatusPageDomain` need operator v2.1.0 or later. From chart
0.2.0 the loop below also adopts their CRDs, and the chart installs its
`appVersion` (v2.4.0 from chart 0.5.0), which serves them. An older release has no webhook
handler or controller for either kind: with `webhook.failurePolicy: Fail` every
create and update of them is refused, and nothing reconciles them. So when you
set `image.tag` (for example to the release the old Deployment runs, which the
first command prints, when that is newer), use v2.1.0 or later; never an older one.

```bash
kubectl -n o2operator get deployment openobserve-operator -o jsonpath='{.spec.template.spec.containers[*].image}{"\n"}'
kubectl -n o2operator get configmap openobserve-operator-config -o yaml   # note your settings
kubectl delete validatingwebhookconfiguration openobserve-validating-webhook
kubectl -n o2operator delete deployment openobserve-operator
kubectl -n o2operator delete service openobserve-operator-metrics openobserve-webhook-service
kubectl -n o2operator delete pdb openobserve-operator-pdb
kubectl -n o2operator delete configmap openobserve-operator-config
kubectl -n o2operator delete secret openobserve-webhook-server-cert --ignore-not-found
# only if the install used cert-manager (release install.yaml or 05-cert-manager.yaml)
kubectl -n o2operator delete issuer openobserve-selfsigned-issuer --ignore-not-found
kubectl -n o2operator delete certificate openobserve-webhook-serving-cert --ignore-not-found
kubectl -n o2operator delete serviceaccount openobserve-operator
kubectl -n o2operator delete role,rolebinding openobserve-operator-leader-election
kubectl delete clusterrole,clusterrolebinding openobserve-operator openobserve-operator-secrets

# let Helm adopt the chart's CRDs (or install with --set crds.install=false); never take one another release owns
for kind in alertcalibrationconfigs alerts alerttemplates anomalyalerts compositealerts configs dashboards \
  destinations downtimes fleetconfigs fleets fleetsettings fleettokens folders functions incidentintegrations \
  ingestiontokens oncallownershiprules oncallroutingconfigs oncallteams openobservegroups openobserveroles \
  openobserveserviceaccounts orgsettings pipelines prometheusrulebindings regexpatterns savedviews slos \
  statuspagedomains statuspages streampatternassociations streams synthetics; do
  crd="crd/${kind}.openobserve.ai"
  owner=$(kubectl get "$crd" -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-namespace}/{.metadata.annotations.meta\.helm\.sh/release-name}' 2>/dev/null) || continue
  if [ "$owner" != / ] && [ "$owner" != o2operator/o2-k8s-operator ]; then
    echo "not adopting $crd: Helm release $owner owns it" >&2
    continue
  fi
  kubectl label "$crd" app.kubernetes.io/managed-by=Helm --overwrite
  kubectl annotate "$crd" meta.helm.sh/release-name=o2-k8s-operator \
    meta.helm.sh/release-namespace=o2operator --overwrite
done

helm install o2-k8s-operator openobserve/o2-k8s-operator --namespace o2operator \
  --set 'config.allowedEndpoints={https://openobserve.example.com}'
kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
```

Apply or change resources only after the rollout: until a pod is ready, the
webhook Service has no endpoint and every create and update is refused. The
selector names the release, so it finds the Deployment whatever `nameOverride`
or `fullnameOverride` is.

Map the old ConfigMap keys to values: `O2_ALLOWED_ENDPOINTS` →
`config.allowedEndpoints` (a list), `O2_ALLOW_INSECURE_ENDPOINTS` →
`config.allowInsecureEndpoints`, `O2_PROMRULE_CROSS_NAMESPACE_BINDINGS` →
`config.promruleCrossNamespaceBindings`; the full table is in the
[chart README](charts/o2-k8s-operator/README.md#values). The loop adopts only
the chart's CRDs (34 as of chart 0.5.0); a CRD that another Helm release owns is
reported and left alone, and `helm install` then stops with an ownership error until you decide
which release keeps it. Existing custom resources and the objects they created
in OpenObserve are untouched; nothing reconciles between deleting the old
Deployment and the new one starting.

`--set fullnameOverride=openobserve-operator` keeps the names of the Deployment,
ServiceAccount, ConfigMap `openobserve-operator-config`, metrics Service
`openobserve-operator-metrics`, the ClusterRoles and ClusterRoleBindings and the
leader-election Role and RoleBinding. These names still change:

| Object | Manifest install | Chart with `fullnameOverride=openobserve-operator` |
|---|---|---|
| Webhook Service | `openobserve-webhook-service` | `openobserve-operator-webhook` |
| ValidatingWebhookConfiguration | `openobserve-validating-webhook` | `openobserve-operator-validating-webhook` |
| Webhook certificate Secret | `openobserve-webhook-server-cert` | `openobserve-operator-webhook-cert`, or `openobserve-operator-webhook-cert-manager` with `webhook.certManager.enabled=true` |
| cert-manager Certificate and Issuer | `openobserve-webhook-serving-cert`, `openobserve-selfsigned-issuer` | `openobserve-operator-webhook-cert`, `openobserve-operator-selfsigned-issuer` |
| PodDisruptionBudget | `openobserve-operator-pdb` | `openobserve-operator` |

Update anything that refers to these objects by name, such as monitoring or
network policies.

### o2-k8s-operator 0.1.1 — webhook certificate checked before reuse, stricter values

- **The webhook certificate is generated again once.** With
  `webhook.certManager.enabled=false` the chart now reuses the Secret
  `<fullname>-webhook-cert` only when its annotations prove the chart generated
  that CA, certificate and key together for the current webhook Service and more
  than 30 days remain. A Secret written by chart 0.1.0 has no such annotations,
  so the upgrade to 0.1.1 replaces it and every webhook's `caBundle`. Admission
  requests can fail (`failurePolicy: Fail`) for about a minute, until the
  kubelet refreshes the mounted Secret and the operator serves the new
  certificate; upgrade outside a deploy window, or retry a refused `kubectl apply`.
- **Values that rendered broken manifests are refused.** `null` for
  `webhook.enabled`, `webhook.port`, `webhook.certValidityDays`,
  `leaderElection.enabled`, `metrics.port`, `healthPort`,
  `config.resyncIntervalSeconds` or `config.maxResponseBytes`; `podLabels` with
  `app.kubernetes.io/name`, `app.kubernetes.io/instance` or `control-plane`;
  `podAnnotations` with `checksum/config`; `metrics.port`, `healthPort` and
  (with the webhook on) `webhook.port` that are not all different; and a
  `config.allowedEndpoints` entry whose port is not a number from 1 to 65535.
  Remove or correct the value and upgrade again.
- **Service names are valid DNS labels.** A release or `fullnameOverride`
  that starts with a digit or contains a dot now gets working Services (dots
  become `-`, a leading `o2-` is added); with such a name 0.1.0 could not
  install.
- **`kubectl get functions -o wide`** no longer shows the `Dependencies`
  column, which could not display a count.

### o2-k8s-operator 0.2.0 — `StatusPage` and `StatusPageDomain`

- **These kinds need operator v2.1.0 or later, the chart's new `appVersion`.**
  The chart adds their CRDs, RBAC and webhook entries, and a release that
  leaves `image.tag` and `image.digest` empty moves to v2.1.0 with the chart.
  `--reuse-values` keeps a previously set `image.tag` or `image.digest`, and a
  digest wins over the tag, so a release pinned to an older operator stays on
  it. That operator has no webhook handler or controller for either kind: with
  `webhook.failurePolicy: Fail` every create and update of them is refused;
  with `Ignore`, or the webhook off, they are admitted unchecked and never
  synced. Move the pin in the same `helm upgrade` that brings the CRDs, and
  wait for the rollout before applying either kind: until it ends, old pods
  still answer the webhook Service and refuse them.

  ```bash
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator -n o2operator --reuse-values \
    --set image.tag=v2.1.0 --set-string image.digest=
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  The command clears a stored digest. To keep pinning by digest, replace
  `--set-string image.digest=` with `--set image.digest=sha256:...`, the
  digest of the v2.1.0 (or later) release you verified; to follow the chart's
  `appVersion` instead, use `--set-string image.tag=`. Use a later release if
  you run one; the install notes warn while the tag is older than v2.1.0 and
  no digest is set. Moving a manifest install to the chart (0.1.0 above)
  installed v2.1.0 by default with chart 0.2.0; it installs the chart's
  `appVersion`.
- **Worker counts for the new controllers.** `config.concurrency.statusPage`
  and `config.concurrency.statusPageDomain` default to 1. After
  `--reuse-values` from 0.1.x they are absent and give 1, as does `null`. A
  `STATUSPAGE_CONTROLLER_CONCURRENCY` or
  `STATUSPAGEDOMAIN_CONTROLLER_CONCURRENCY` entry in `config.extraEnv`, as
  chart 0.1.x took them, still works and overrides the matching
  `config.concurrency` key.

### o2-k8s-operator 0.3.0 — operator v2.2.0, reference patterns

- **The delete rule and the other fixes need operator v2.2.0 or later, the
  chart's new `appVersion`.** A release that leaves `image.tag` and
  `image.digest` empty moves to v2.2.0 with the chart. As for 0.2.0,
  `--reuse-values` keeps a pinned `image.tag` or `image.digest`, so move the
  pin in the same upgrade that brings the CRDs, and wait for the rollout before
  applying resources, so none reaches an old pod through the webhook Service:

  ```bash
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator -n o2operator --reuse-values \
    --set image.tag=v2.2.0 --set-string image.digest=
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  To keep pinning by digest, or to follow the chart's `appVersion`, change the
  `image.digest` or `image.tag` flag as described for 0.2.0.
- **References must be names the API server can hold.** `configRef.name` on
  `StatusPage`, `StatusPageDomain` and `Destination`, and
  `passwordSecretRef.name` and `.key` on `StatusPage`, must be a DNS subdomain
  name and a Secret key of at most 253 characters, even with the webhook off.
  An empty `passwordSecretRef.key` still means `password`. No real `Config`
  or Secret could match another value, so only an object that never synced
  is affected; its next update is refused until the reference is corrected.
- **Deletes wait for a delete that can run.** A resource deleted while its
  `Config` is not ready or its credentials Secret cannot be read stays in
  `Terminating` until the delete succeeds, instead of leaving its object in
  OpenObserve. Remove the finalizer by hand only to leave the object there.
- **Worker counts have a maximum.** Each `config.concurrency` key now refuses
  a value above 9007199254740991 (2^53 - 1). Helm reads a values file as
  float64, so a larger count given there rendered as another number
  (9007199254740993 as 9007199254740992); `--set` kept it exact. Either way
  the upgrade now fails with a schema error until the value is lowered.

### o2-k8s-operator 0.4.0 — operator v2.3.0, Destination `headersFrom`

- **Destinations with `headersFrom` need operator v2.3.0 or later, the
  chart's new `appVersion`, and this chart's `Destination` CRD.** An older CRD
  prunes the field, and an older operator ignores it; either way the
  destination is written without those headers and nothing reports it. A release that leaves
  `image.tag` and `image.digest` empty moves to v2.3.0 with the chart. As for
  0.2.0, `--reuse-values` keeps a pinned `image.tag` or `image.digest`, so move
  the pin in the same upgrade that brings the CRDs, and wait for the rollout
  before applying a `Destination` with `headersFrom`:

  ```bash
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator -n o2operator --reuse-values \
    --set image.tag=v2.3.0 --set-string image.digest=
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  To keep pinning by digest, or to follow the chart's `appVersion`, change the
  `image.digest` or `image.tag` flag as described for 0.2.0. With
  `crds.install=false`, apply the operator's v2.3.0 CRDs yourself first.
- **The Secret must carry the label `openobserve.ai/destination-headers=true`.**
  `spec.headersFrom` lists `{name, valueFrom: {name, key}}` for `http`
  destinations, at most 64, and each Secret must be in the destination's
  namespace. The operator reads it by name and uses it only with that label,
  so a Secret made for something else, such as a `Config`'s credentials, is
  never sent as a header. A missing or unlabelled Secret, a missing key, or an
  empty, non-UTF-8, control-character or over-8-KiB value gives `Ready=False`
  reason `SecretError` and nothing is sent. Label the Secret before applying
  the `Destination`:

  ```bash
  kubectl -n team-a label secret webhook-alert-headers openobserve.ai/destination-headers=true
  ```
- **Secret access.** With `rbac.secretsClusterWide=false`, list each namespace
  that holds a `Destination` with `headersFrom` in `rbac.secretNamespaces`;
  otherwise the read is forbidden and the destination stays `Ready=False`. No
  new RBAC rule is needed: the operator only `get`s Secrets, as before.
- **Destinations without `headersFrom` are unchanged.** Rolling back to chart
  0.3.0 or operator v2.2.0 drops `headersFrom` again, so the next write of such
  a destination sends it without those headers; remove `headersFrom` and set
  the headers another way first.

### o2-k8s-operator 0.5.0 — operator v2.4.0, `managementPolicy: DryRun`

- **`managementPolicy: DryRun` needs the v2.4.0 image and this chart's CRDs
  together; with only one of them, a `DryRun` resource is written to
  OpenObserve.** Every kind gains `spec.managementPolicy`: `Enforce` or
  `DryRun`, and on the org singletons (`OrgSettings`,
  `AlertCalibrationConfig`, `FleetSettings`, `OncallRoutingConfig`) also
  `Observe`. An omitted policy is `Enforce`, so existing resources behave
  exactly as before. They need operator v2.4.0 or later, the chart's new `appVersion`.
  - **A pinned older image writes `DryRun` resources.** `--reuse-values`
    keeps a stored `image.tag` or `image.digest` (a digest wins over the
    tag), so after a plain upgrade the CRDs accept `DryRun` while the
    operator is still v2.3.0 or older. That operator does not know `DryRun`:
    it syncs the resource as `Enforce`, and on the non-singleton kinds the
    update that adds its finalizer can drop `managementPolicy` from the
    resource, so it stays `Enforce` after a later operator upgrade too.
  - **Old CRDs with the new image** prune `managementPolicy` from the
    non-singleton kinds for a client that does not ask the API server to
    refuse unknown fields, so those resources are synced as `Enforce`; the
    singletons refuse `DryRun`.

  Refresh the repository, name the chart version, which fails instead of
  upgrading from a stale index, move the image with it, and wait for the
  rollout before applying any resource with `managementPolicy: DryRun`:

  ```bash
  helm repo update openobserve
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.5.0 -n o2operator --reuse-values \
    --set image.tag=v2.4.0 --set-string image.digest=
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  Then check both halves; the first must print `["Enforce","DryRun"]` and the
  second only v2.4.0 (or the digest you pinned):

  ```bash
  kubectl get crd alerts.openobserve.ai -o jsonpath='{.spec.versions[0].schema.openAPIV3Schema.properties.spec.properties.managementPolicy.enum}'
  kubectl -n o2operator get pods -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator -o jsonpath='{.items[*].spec.containers[0].image}'
  ```

  To keep pinning by digest, or to follow the chart's `appVersion`, change the
  `image.digest` or `image.tag` flag as described for 0.2.0. A release
  installed with `crds.install=false` keeps it under `--reuse-values` and
  this upgrade changes no CRD: apply the operator's v2.4.0 `crds.yaml`
  release asset first.
- **`DryRun` guarantees that nothing is written; `status.plannedChanges` is
  best-effort.** It holds `action` (`Create`, `Update`, `NoChange` or
  `Unknown`), at most 100 `changes` of `{path, server, desired, secret}` with
  each value cut to 256 characters, `truncated`, `observedGeneration`,
  `computedAt`, and a `message` when the plan is incomplete. A value taken
  from a Secret is shown only as `secret: true`. The plan predicts the common
  cases; where Enforce would stop, wait or refuse it says `Unknown` with
  Enforce's reason. Known limits, where the plan can differ from what Enforce
  then does: a server list that lags behind a recent write, an organization
  move while a `PrometheusRuleBinding` waits, and duplicate generated alerts.
  The field is set only in `DryRun` and cleared when the policy leaves it;
  setting `Enforce` changes the generation and starts a normal sync.
- **A `DryRun` resource reports `Ready=False`** with reason `DryRun` (or
  `PlanFailed` when no plan could be computed), so a monitor that alerts on
  `Ready=False` sees it as not ready. A `Config` keeps its usual `Ready`,
  since it writes nothing to OpenObserve.
- **Deleting a `DryRun` resource never deletes anything in OpenObserve.** If
  it synced earlier under `Enforce`, its object stays there and the operator
  emits a `LeftInOpenObserve` Warning event.
- **RBAC is unchanged.** `DryRun` uses the reads `Enforce` already makes.
- **Before rolling back** to chart 0.4.0 or an operator older than v2.4.0,
  delete or set to `Enforce` every resource in `DryRun`: the older operator
  would write each of them as `Enforce`.

### openobserve 1.3.2 — an ingester volume is deleted only after a complete drain

Only for ingesters with `ingester.persistentVolumeClaimRetentionPolicy.whenScaled: Delete`. The default is to keep the
volumes.

Until now Kubernetes deleted the volume of an ingester that was scaled away as soon as its pod was gone, also when the
drain had failed, had hit its 60 minutes or had been killed. Data that was not uploaded yet was lost.

- **The drain hook now deletes the volume itself, after everything is uploaded.** In every other case the volume is
  kept. You still set `whenScaled: Delete`, but the StatefulSet shows `whenScaled: Retain`.
- **`whenScaled: Delete` without the drain is an error now.** Set `ingester.drainOnShutdown.enabled: true`, or remove
  `whenScaled: Delete`.
- The Role of the hook also allows deleting the volumes of the ingesters, by name: twice as many as there are replicas
  (`autoscaling.ingester.maxReplicas` with autoscaling), at least 100. Whoever installs the chart must be allowed to
  give that permission. A volume with a higher number is kept.
- **Look for kept volumes:** a volume with a number that is not below the replicas belongs to an ingester that was not
  drained completely. To upload its data, scale the ingesters up until that number runs again, then scale down. The
  hook writes the reason to the ingester log, and Kubernetes shows a `FailedPreStopHook` event.
- **If you changed the root password in OpenObserve,** also change `auth.ZO_ROOT_USER_PASSWORD` (or your external
  Secret) and restart the ingesters. The hook logs in with it. With the old password it gets a 401 and drains nothing.
- **OpenObserve Enterprise up to v1.3.0** can stop its uploads a moment too early during a drain and leave a small file,
  for example of its own `usage` stream. The hook then waits the full 60 minutes and keeps the volume.
- **Remote pipeline destinations:** OpenObserve up to v1.3.0 does not tell whether all data for them is sent. The hook
  then keeps the volume if it has files for them.
- `whenDeleted: Delete` works as before: Kubernetes deletes the volumes with the StatefulSet, drained or not.

This also applies to the cases in the 1.3.1 entry below that lose data with `whenScaled: Delete`: the volume is now
kept.

### openobserve 1.3.1 / openobserve-standalone 1.3.1 — `preStop` hooks work with the OpenObserve image

Both charts had `preStop` hooks that ran `/bin/sh`. The OpenObserve image has no shell, so the hooks failed with a
`FailedPreStopHook` event and the pods stopped at once. The ingester readiness probe changes too. With these features
off (the default), only the chart version changes.

**Ingester drain (openobserve)**, on with `autoscaling.ingester.enabled` or `ingester.drainOnShutdown.enabled`:

- The hook now runs. It uses a copy of busybox that a new init container (`image.busybox`) puts in a small in-memory
  volume. If you set your own `image.busybox`, use a busybox image that is static or built for glibc, as the default
  is. Alpine does not work.
- **Only an ingester that does not come back is drained:** one that is scaled away, or whose StatefulSet is deleted. A
  restart, rollout, eviction or node drain does not wait, because the pod gets its volume back and goes on with the
  files on it. With `ingester.persistence.enabled: false` every stop drains.
- The hook tells the two apart by the replicas of the ingester StatefulSet. For that the chart adds a Role and a
  RoleBinding that allow the pods to read this one StatefulSet, so whoever installs the chart must be allowed to create
  them. If the hook cannot read it, it drains.
- **A drain takes as long as the upload, at most 60 minutes.** The hook waits until every file in the WAL is uploaded,
  not only until `/node/drain_status` says ready, because that can be true while files are left. OpenObserve uploads
  small files only when they are `config.ZO_MAX_FILE_RETENTION_TIME` seconds old, so with the default of 600 it takes
  about 10 minutes. A lower value makes it faster, but OpenObserve then stores more small files.
- After 60 minutes the hook gives up and logs how many files are left. `ingester.terminationGracePeriodSeconds` now
  defaults to 3900 with the hook. If you set your own value, a shorter one cuts the drain off.
- **Known limit with OpenObserve Enterprise** (up to v1.3.0): its metrics upload can stop a moment too early and
  leave the last seconds of metrics in the WAL. The hook then waits the full 60 minutes and logs a warning. If the
  volume stays, OpenObserve uploads them when the ingester starts again. With `whenScaled: Delete` they are lost.
- **Scaling down during a rollout:** an ingester that restarts just then and is scaled away before it is back does not
  drain. Its files stay on the volume. With `whenScaled: Delete` they are lost.
- **During this upgrade** the old pods still have the old hook. Do not scale the ingesters down with
  `whenScaled: Delete` before the upgrade is complete. That includes the `scale --replicas=0` step in the 1.3.0 entry
  below: set `whenScaled: Retain` first.
- **Clients that write to the ingester Service directly**, not through the router, can hold up the drain. Kubernetes
  sends new connections to other ingesters, but a client with an open keep-alive or gRPC connection goes on writing.
  The hook then waits the full 60 minutes. Do not use `whenScaled: Delete` with such clients.
- The hook writes its progress to the ingester log, in lines that start with `[drain]`.
- `kubectl drain` needs `--delete-emptydir-data` for the ingester pods, because of the new volume.

**Ingester probes (openobserve)**, on with `probes.ingester.enabled`:

- The readiness probe called `/healthz`, which always succeeds. It now calls `/schedulez`, which fails while the
  ingester is disabled with `PUT /node/enable?value=false`. The ingester Service then gives it no new connections. The
  liveness probe stays on `/healthz`, so the ingester keeps running and uploads its data.
- **Turn the probes on if clients write to the ingester Service directly.** Disabling an ingester alone only stops the
  traffic from the router.
- An ingester now becomes unready after about 15 seconds (`periodSeconds` 5, `failureThreshold` 3), not after 5
  minutes. This also applies when it is too busy to answer. Raise `failureThreshold` if that happens under load.
- `helm upgrade --wait` waits for every ingester to be ready, so it times out while one is disabled.
- With `config.ZO_BASE_URI` set, the probes now use it. Before, they got a 404 and Kubernetes restarted the pod.

**Status page domains**, on with `statusPageDomains.enabled`:

- openobserve: the `preStopSeconds` delay of the router now uses the Kubernetes `sleep` action, which needs Kubernetes
  1.30. On an older version, or with `preStopSeconds: 0`, there is no delay. If you render with `helm template`, pass
  your version with `--kube-version`.
- openobserve-standalone: the delay is gone, and `statusPageDomains.preStopSeconds` has no effect any more. The delay
  gives a load balancer time to move to another pod, but this chart runs only one, so it would only make a restart
  longer. The pod is back to the default grace period of 30 seconds.

### o2-k8s-operator 0.6.0 — operator v2.5.0, status read-back and query validation

- **Status read-back and query validation need operator v2.5.0 or later and
  this chart's CRDs.** Both are on by default, so the upgrade changes what
  the operator does without any new value:
  - After each successful sync of an `Alert`, `SLO` or `Stream` in
    `managementPolicy: Enforce`, the operator reads its live state from
    OpenObserve into new status fields and a new `Healthy` condition, at
    most every `config.statusReadback.intervalSeconds` (300). It lists each
    kind once per organization, never once per resource, never writes to
    OpenObserve and never changes `Ready`. A status is written only when a
    live field or `Healthy` changed.
  - The `Alert` and `SLO` webhooks check SQL and PromQL with OpenObserve's
    parse-only endpoints, which run no search. A change whose query the
    server calls invalid (`400`) is now refused at admission, where 0.5.0
    admitted it and reported `Ready=False` on sync; a GitOps sync that
    applies such a query fails there. For the query check, an unreachable
    server, a `5xx`, `401`, `403` or `404` only warns, and an update that
    keeps a query does not check it again. The `Alert` webhook's earlier
    organization and destination checks still need the server, so while
    OpenObserve is down an `Alert` is refused before its query is checked;
    an `SLO` is admitted with a warning.
  - With a pinned older `image.tag` or `image.digest`, which `--reuse-values`
    keeps, the operator ignores the new settings: no `Healthy`, no live
    fields, no query checks.
  - With older CRDs (`crds.install=false`), the API server drops the new
    status fields and `kubectl get` lacks the new columns; apply the
    operator's v2.5.0 `crds.yaml` release asset first.

  Refresh the repository, name the chart version, move the image with it,
  and wait for the rollout:

  ```bash
  helm repo update openobserve
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 -n o2operator --reuse-values \
    --set image.tag=v2.5.0 --set-string image.digest=
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  To keep 0.5.0's behaviour, add both
  `--set config.statusReadback.enabled=false --set webhook.validateQueries=false`
  to that upgrade. Each flag alone turns off only its own feature:
  `config.statusReadback.enabled=false` stops read-back and leaves query
  validation on, and `webhook.validateQueries=false` stops query validation
  and leaves read-back on. To pin by digest, or to follow
  the chart's `appVersion`, change the `image.digest` or `image.tag` flag as
  described for 0.2.0.
- **`--reuse-values` keeps the 0.5.0 values, which lack the new keys**; an
  absent `config.statusReadback.enabled`, `config.statusReadback.intervalSeconds`
  or `webhook.validateQueries` renders the operator default (`true`, `300`,
  `true`), as does an explicit `null`.
- **A firing `Alert` is `Healthy=False`** (reason `Firing`); `Ready` stays
  `True`. A monitor or `kubectl wait --for=condition=Ready` that reads only
  `Ready` sees no change. Argo CD reads `Healthy` only with the health check
  in the operator's
  [Live status guide](https://github.com/openobserve/o2-k8s-operator/blob/main/docs/guides/live-status.md),
  which then shows a firing `Alert`, and its application, as `Degraded`.
- **Cost.** Each interval costs one `GET` per organization for alerts, one
  for SLOs and one per stream type, shared by every resource for 30 seconds
  and limited by `config.rateLimit`, plus a status write per resource whose
  live state changed. All the query checks of one admission review share one
  4-second budget, and after a check the server does not answer the rest
  are not sent; keep `webhook.timeoutSeconds` at 10 or more, since with
  `failurePolicy: Fail` a review that times out refuses the change.
- **A `config.extraEnv` entry `STATUS_READBACK_ENABLED`,
  `STATUS_READBACK_INTERVAL_SECONDS` or `VALIDATE_QUERIES`, which chart 0.5.0
  accepted, overrides the matching value** and is written once, as given, so
  a stored entry does not stop the upgrade. `--reuse-values` cannot remove
  one: Helm keeps the stored entry even when `--set` gives it `null`. Remove
  the entries with `--reset-then-reuse-values` (Helm 3.14 or later), which
  lays the stored values over this chart's defaults and honours the `null`:

  ```bash
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 -n o2operator --reset-then-reuse-values \
    --set config.extraEnv.VALIDATE_QUERIES=null --set config.extraEnv.STATUS_READBACK_INTERVAL_SECONDS=null \
    --set config.extraEnv.STATUS_READBACK_ENABLED=null
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  With an older Helm, export the stored values, delete the entries and
  upgrade from that file with `--reset-values`:

  ```bash
  helm get values o2-k8s-operator -n o2operator -o yaml > o2-values.yaml
  yq -i 'del(.config.extraEnv.VALIDATE_QUERIES, .config.extraEnv.STATUS_READBACK_INTERVAL_SECONDS, .config.extraEnv.STATUS_READBACK_ENABLED)' o2-values.yaml
  helm upgrade o2-k8s-operator openobserve/o2-k8s-operator --version 0.6.0 -n o2operator --reset-values -f o2-values.yaml
  kubectl -n o2operator rollout status deployment -l app.kubernetes.io/instance=o2-k8s-operator,app.kubernetes.io/part-of=o2-k8s-operator --timeout=5m
  ```

  Either way every other stored value stays; add the `--set` flags of a
  value you want to change to the same upgrade.
- **RBAC is unchanged.** Read-back uses the existing `*/status` update grant.
- **Before rolling back** to chart 0.5.0 or an operator older than v2.5.0,
  upgrade once with `--set config.statusReadback.enabled=false` and let each
  `Alert`, `SLO` and `Stream` reconcile: that removes `Healthy` and the live
  fields, which an older operator would leave stale in the status. A stored
  `config.extraEnv` `STATUS_READBACK_ENABLED` overrides that flag; remove it
  in the same upgrade as shown above.

## Application upgrades

For OpenObserve application upgrades (the `appVersion` / image tag), always consult the
upstream release notes for migration steps before upgrading:
<https://github.com/openobserve/openobserve/releases>.

### openobserve 1.3.0 / openobserve-standalone 1.3.0 — OpenObserve v1.3.0 and O2 AI v1.3.0

The default images move from OpenObserve v1.1.2 to v1.3.0 and from O2 AI v1.1.0 to v1.3.0. This skips
v1.2.0, so read the upgrade notes of both [v1.2.0](https://github.com/openobserve/openobserve/releases/tag/v1.2.0)
and [v1.3.0](https://github.com/openobserve/openobserve/releases/tag/v1.3.0).

- **Back up the metadata database first.** v1.3.0 runs migrations that cannot be undone. After them
  `helm rollback` alone does not work: v1.1.2 does not start until you restore the backup, and what
  changed since the backup is lost.
  - **Postgres:** back up the database that `ZO_META_POSTGRES_DSN` points to, for example with `pg_dump`.
  - **SQLite (the openobserve-standalone default):** it is in `/data/db` on the `data` volume. Snapshot the
    volume while the pod is stopped. `kubectl cp` does not work, because the image has no `tar`.
- **This is not a rolling upgrade.** By default `helm upgrade` replaces the pods of the openobserve chart one
  by one, so old and new versions run together for a while. During that time requests can fail, and searches
  can return too few rows without an error. To avoid it, stop OpenObserve, back up, then upgrade:

  ```bash
  kubectl -n <namespace> scale sts,deploy --replicas=0 \
    -l app.kubernetes.io/instance=<release>,app.kubernetes.io/name=openobserve
  # wait until these pods are gone and take the backup, then:
  helm upgrade <release> openobserve/openobserve --version 1.3.0 -n <namespace> -f your-values.yaml
  ```

  `helm upgrade` sets the replica counts again. The exception is a component with `autoscaling` enabled: the
  chart sets no replica count for it and an HPA does not scale up from 0, so scale it to 1 yourself. Nothing is
  ingested while OpenObserve is stopped. openobserve-standalone runs a single pod, so versions never mix.
- **To stay on your version,** pin `image.oss.tag`, `image.enterprise.tag` and `image.o2ai.tag`.
  `--reuse-values` also keeps the old tags; to move to the new images use `--reset-then-reuse-values`.
- **Memory:** with less than about 1 GiB, an openobserve-standalone or ingester pod exits at startup with
  `invalid memory budget`. The charts set no memory limit for OpenObserve; if you set one in `resources`,
  make it at least 1Gi.
- **O2 AI** does not start if `auth.O2_AI_INTERNAL_SECRET` is set but shorter than 32 characters. The value the
  chart generates has 48.
- **`enterprise.dex.connectorPolicy` (openobserve)** now takes effect: v1.1.2 ignored it.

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
