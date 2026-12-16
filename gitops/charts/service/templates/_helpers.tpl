{{- define "svc.name" -}}{{ .Release.Name }}{{- end -}}

{{- define "svc.labels" -}}
app.kubernetes.io/name: {{ include "svc.name" . }}
app.kubernetes.io/part-of: {{ .Release.Namespace }}
app.kubernetes.io/managed-by: golden-path
{{- end -}}

{{- define "svc.selector" -}}
app.kubernetes.io/name: {{ include "svc.name" . }}
{{- end -}}

{{- define "svc.image" -}}
{{ .Values.image.repository }}@{{ .Values.image.digest }}
{{- end -}}

{{- define "svc.dbName" -}}{{ include "svc.name" . | replace "-" "_" }}{{- end -}}

{{/* Nothing is deployed until CI has written an image digest */}}
{{- define "svc.ready" -}}{{ and .Values.image.repository .Values.image.digest }}{{- end -}}
