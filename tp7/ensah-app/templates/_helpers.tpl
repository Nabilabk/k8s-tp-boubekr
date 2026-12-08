{{/* Labels communs à toutes les ressources du chart */}}
{{- define "ensah-app.labels" -}}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: ensah-app
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{/* Nom du Secret des identifiants PostgreSQL */}}
{{- define "ensah-app.dbSecret" -}}
{{ .Release.Name }}-db-cred
{{- end -}}

{{/* securityContext de Pod commun (profil restricted) */}}
{{- define "ensah-app.podSecurity" -}}
{{- if .ctx.Values.securite.enabled }}
securityContext:
  runAsNonRoot: true
  runAsUser: {{ .uid }}
  runAsGroup: {{ .uid }}
  fsGroup: {{ .uid }}
  seccompProfile:
    type: RuntimeDefault
{{- end }}
{{- end -}}

{{/* securityContext de conteneur commun */}}
{{- define "ensah-app.containerSecurity" -}}
{{- if .ctx.Values.securite.enabled }}
securityContext:
  runAsNonRoot: true
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: {{ .readOnly }}
  capabilities:
    drop: ["ALL"]
{{- end }}
{{- end -}}
