{{- define "scyther.apiEnv" -}}
{{- $a := .Values.api -}}
{{ include "scyther.secretEnv" (dict "root" . "name" "DATABASE_URL") }}
{{ include "scyther.secretEnv" (dict "root" . "name" "AMQP_URL") }}
{{ include "scyther.secretEnv" (dict "root" . "name" "REDIS_URL") }}
{{ include "scyther.secretEnv" (dict "root" . "name" "JWT_SECRET") }}
{{ include "scyther.s3Env" . }}
- name: S3_FORCE_PATH_STYLE
  value: {{ .Values.s3.usePathStyle | quote }}
{{- with .Values.s3.publicEndpoint }}
- name: S3_PUBLIC_ENDPOINT
  value: {{ . | quote }}
{{- end }}
{{ include "scyther.commonEnv" . }}
- name: PORT
  value: {{ $a.port | quote }}
- name: COOKIE_SECURE
  value: {{ $a.cookieSecure | quote }}
{{- include "scyther.extraEnv" $a.env }}
{{- end }}
