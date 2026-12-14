{{- define "shortener.name" -}}
{{- .Release.Name | trunc 40 | trimSuffix "-" -}}
{{- end -}}

{{- define "shortener.dbEnv" -}}
- name: PGHOST
  value: {{ printf "%s-postgres" (include "shortener.name" .) | quote }}
- name: PGPORT
  value: "5432"
- name: PGUSER
  value: {{ .Values.postgres.user | quote }}
- name: PGDATABASE
  value: {{ .Values.postgres.database | quote }}
- name: PGPASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgres.existingSecret }}
      key: POSTGRES_PASSWORD
{{- end -}}
