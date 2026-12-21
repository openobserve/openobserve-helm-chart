{{/* Chart name, overridable with nameOverride. */}}
{{- define "o2-k8s-operator.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/* Prefix of every resource name: fullnameOverride, the release name if it contains the chart name, else <release>-<chart>. */}}
{{- define "o2-k8s-operator.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "o2-k8s-operator.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "o2-k8s-operator.selectorLabels" -}}
app.kubernetes.io/name: {{ include "o2-k8s-operator.name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end }}

{{- define "o2-k8s-operator.labels" -}}
helm.sh/chart: {{ include "o2-k8s-operator.chart" . | quote }}
{{ include "o2-k8s-operator.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/part-of: o2-k8s-operator
{{- end }}

{{- define "o2-k8s-operator.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "o2-k8s-operator.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- required "serviceAccount.name is required when serviceAccount.create is false" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "o2-k8s-operator.image" -}}
{{- if .Values.image.digest }}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest }}
{{- else }}
{{- printf "%s:%s" .Values.image.repository (default .Chart.AppVersion .Values.image.tag) }}
{{- end }}
{{- end }}

{{- define "o2-k8s-operator.configMapName" -}}
{{- printf "%s-config" (include "o2-k8s-operator.fullname" .) }}
{{- end }}

{{/* Service names must be DNS-1035 labels (leading letter, no dots, 63 characters); the suffix is always kept. */}}
{{- define "o2-k8s-operator.serviceNamePrefix" -}}
{{- $name := regexReplaceAll "[^a-z0-9-]" (include "o2-k8s-operator.fullname" . | lower) "-" }}
{{- if not (regexMatch "^[a-z]" $name) }}
{{- $name = printf "o2-%s" $name }}
{{- end }}
{{- $name | trunc 55 | trimSuffix "-" }}
{{- end }}

{{- define "o2-k8s-operator.metricsServiceName" -}}
{{- printf "%s-metrics" (include "o2-k8s-operator.serviceNamePrefix" .) }}
{{- end }}

{{- define "o2-k8s-operator.webhookServiceName" -}}
{{- printf "%s-webhook" (include "o2-k8s-operator.serviceNamePrefix" .) }}
{{- end }}

{{- define "o2-k8s-operator.webhookCertName" -}}
{{- printf "%s-webhook-cert" (include "o2-k8s-operator.fullname" .) }}
{{- end }}

{{/* cert-manager writes its own Secret, so Helm never has to adopt it when certManager.enabled changes. */}}
{{- define "o2-k8s-operator.webhookSecretName" -}}
{{- if .Values.webhook.certManager.enabled }}
{{- printf "%s-webhook-cert-manager" (include "o2-k8s-operator.fullname" .) }}
{{- else }}
{{- include "o2-k8s-operator.webhookCertName" . }}
{{- end }}
{{- end }}

{{/* True when Configs will be refused because no endpoint is allowed. */}}
{{- define "o2-k8s-operator.noEndpointAllowed" -}}
{{- if and (empty .Values.config.allowedEndpoints) (not .Values.config.allowAnyEndpoint) }}true{{ end }}
{{- end }}
