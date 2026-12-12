{{- define "scyther.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "scyther.labels" -}}
app.kubernetes.io/part-of: scyther
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
app.kubernetes.io/version: {{ .root.Chart.AppVersion | quote }}
helm.sh/chart: {{ printf "%s-%s" .root.Chart.Name .root.Chart.Version }}
{{ include "scyther.selector" . }}
{{- end -}}

{{- define "scyther.selector" -}}
app.kubernetes.io/name: scyther
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{- define "scyther.image" -}}
{{- $g := .root.Values.global -}}
{{- $tag := .image.tag | default $g.imageTag -}}
{{- if $g.imageRegistry -}}
{{- printf "%s/%s:%s" $g.imageRegistry .image.repository $tag -}}
{{- else -}}
{{- printf "%s:%s" .image.repository $tag -}}
{{- end -}}
{{- end -}}

{{- define "scyther.secretName" -}}
{{- .Values.secrets.existingSecret | default (printf "%s-secrets" (include "scyther.fullname" .)) -}}
{{- end -}}

{{- define "scyther.host" -}}
{{- printf "%s-%s" (include "scyther.fullname" .root) .component -}}
{{- end -}}

{{- /* FQDN: o operador do KEDA lê esta URL de outro namespace. */ -}}
{{- define "scyther.amqpUrl" -}}
{{- printf "amqp://%s:%s@%s.%s.svc:5672" .Values.rabbitmq.username .Values.rabbitmq.password (include "scyther.host" (dict "root" . "component" "rabbitmq")) .Release.Namespace -}}
{{- end -}}

{{- define "scyther.redisUrl" -}}
{{- printf "redis://%s:6379" (include "scyther.host" (dict "root" . "component" "redis")) -}}
{{- end -}}

{{- define "scyther.databaseUrl" -}}
{{- if .Values.secrets.databaseUrl -}}
{{- .Values.secrets.databaseUrl -}}
{{- else -}}
{{- $p := .Values.postgres -}}
{{- printf "postgres://%s:%s@%s:5432/%s" $p.username $p.password (include "scyther.host" (dict "root" . "component" "postgres")) $p.database -}}
{{- end -}}
{{- end -}}

{{- define "scyther.secretEnv" -}}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ include "scyther.secretName" .root }}
      key: {{ .key | default .name }}
{{- if .optional }}
      optional: true
{{- end }}
{{- end -}}

{{- define "scyther.commonEnv" -}}
- name: LOG_LEVEL
  value: {{ .Values.global.logLevel | quote }}
{{- if .Values.global.otlpEndpoint }}
- name: OTEL_EXPORTER_OTLP_ENDPOINT
  value: {{ .Values.global.otlpEndpoint | quote }}
{{- end }}
{{- end -}}

{{- define "scyther.s3Env" -}}
- name: S3_BUCKET
  value: {{ .Values.s3.bucket | quote }}
- name: S3_REGION
  value: {{ .Values.s3.region | quote }}
{{- with .Values.s3.endpoint }}
- name: S3_ENDPOINT
  value: {{ . | quote }}
{{- end }}
- name: S3_USE_PATH_STYLE
  value: {{ .Values.s3.usePathStyle | quote }}
{{- if .Values.secrets.s3AccessKey }}
{{ include "scyther.secretEnv" (dict "root" . "name" "S3_ACCESS_KEY") }}
{{ include "scyther.secretEnv" (dict "root" . "name" "S3_SECRET_KEY") }}
{{- end }}
{{- end -}}

{{- define "scyther.extraEnv" -}}
{{- range $k, $v := . }}
- name: {{ $k }}
  value: {{ $v | quote }}
{{- end }}
{{- end -}}

{{- define "scyther.podSecurity" -}}
runAsNonRoot: true
# Numérico: o kubelet só confere runAsNonRoot quando o usuário da imagem é um UID.
runAsUser: {{ . }}
runAsGroup: {{ . }}
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "scyther.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end -}}

{{- define "scyther.scrapeAnnotations" -}}
prometheus.io/scrape: "true"
prometheus.io/port: {{ .port | quote }}
prometheus.io/path: /metrics
{{- end -}}
