{{/*
Expand the name of the chart.
*/}}
{{- define "ceph-csi-drivers.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "ceph-csi-drivers.fullname" -}}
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

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "ceph-csi-drivers.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "ceph-csi-drivers.labels" -}}
helm.sh/chart: {{ include "ceph-csi-drivers.chart" . }}
{{ include "ceph-csi-drivers.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "ceph-csi-drivers.selectorLabels" -}}
app.kubernetes.io/name: {{ include "ceph-csi-drivers.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "ceph-csi-drivers.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "ceph-csi-drivers.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/* Helper function to normalize the driver name */}}
{{- define "normalizeDriverName" -}}
{{- . | lower | replace "." "-" -}}
{{- end -}}

{{/*
Namespaces the CSI plugin Secret access is scoped to, as a comma separated list.
An empty value keeps the cluster-wide Secret rules. A comma separated string is
accepted as well as a list. Empty entries and duplicates are dropped, so a
namespace listed twice does not render the same Role twice.
*/}}
{{- define "ceph-csi-drivers.secretNamespaces" -}}
{{- $rbac := .Values.rbac | default dict -}}
{{- $namespaces := $rbac.secretNamespaces | default list -}}
{{- if kindIs "string" $namespaces -}}
{{- $namespaces = splitList "," $namespaces -}}
{{- end -}}
{{- $cleaned := list -}}
{{- range $namespaces -}}
{{- $namespace := trim . -}}
{{- if and $namespace (not (has $namespace $cleaned)) -}}
{{- $cleaned = append $cleaned $namespace -}}
{{- end -}}
{{- end -}}
{{- join "," $cleaned -}}
{{- end -}}

{{/*
Whether the cluster-wide ServiceAccount rules are granted, independently of
Secret namespace scoping. Required by the Vault tenant ServiceAccount KMS.
*/}}
{{- define "ceph-csi-drivers.grantServiceAccountAccess" -}}
{{- $rbac := .Values.rbac | default dict -}}
{{/* A missing key means the release was rendered from a chart that predates
rbac.grantServiceAccountAccess, which is what helm upgrade --reuse-values
reuses. Default it to true so an upgrade does not drop the rules.
Compare the string form: --set-string and quoted values in a values file hand
over the string "false", which is not falsy in a template condition. */}}
{{- if eq (toString (dig "grantServiceAccountAccess" true $rbac)) "true" }}true{{ else }}false{{ end -}}
{{- end -}}
