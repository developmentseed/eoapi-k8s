{{/*
PostgreSQL environment variables based on the configured type
*/}}
{{- define "eoapi.postgresqlEnv" -}}
{{- if eq .Values.postgresql.type "cloudnativepg" }}
  {{- include "eoapi.cloudnativepgSecrets" . }}
{{- else if eq .Values.postgresql.type "postgrescluster" }}
  {{- include "eoapi.postgresclusterSecrets" . }}
{{- else if eq .Values.postgresql.type "external-plaintext" }}
  {{- include "eoapi.externalPlaintextPgSecrets" . }}
{{- else if eq .Values.postgresql.type "external-secret" }}
  {{- include "eoapi.externalSecretPgSecrets" . }}
{{- end }}
{{- end }}

{{/*
Environment for pgstacBootstrap Jobs/CronJobs: PostgreSQL env plus settings.extraEnv
*/}}
{{- define "eoapi.pgstacBootstrapEnv" -}}
{{- include "eoapi.postgresqlEnv" . }}
{{- with .Values.pgstacBootstrap.settings.extraEnv }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
CloudNativePG cluster name
*/}}
{{- define "eoapi.cloudnativepgName" -}}
{{- printf "%s-db" .Release.Name -}}
{{- end }}

{{/*
CloudNativePG secrets: the operator creates the <cluster>-app secret for the database owner
*/}}
{{- define "eoapi.cloudnativepgSecrets" -}}
{{- $secret := printf "%s-app" (include "eoapi.cloudnativepgName" .) }}
{{- $keys := dict "PGUSER" "user" "PGPORT" "port" "PGHOST" "host" "PGPASSWORD" "password" "PGDATABASE" "dbname" "POSTGRES_USER" "user" "POSTGRES_PORT" "port" "POSTGRES_HOST" "host" "POSTGRES_HOST_READER" "host" "POSTGRES_HOST_WRITER" "host" "POSTGRES_PASS" "password" "POSTGRES_DBNAME" "dbname" "DATABASE_URL" "uri" }}
{{- range $env, $key := $keys }}
- name: {{ $env }}
  valueFrom:
    secretKeyRef:
      name: {{ $secret }}
      key: {{ $key }}
{{- end }}
{{- end }}

{{/*
PostgreSQL cluster secrets
*/}}
{{- define "eoapi.postgresclusterSecrets" -}}
{{- range $userName, $v := .Values.postgrescluster.users -}}
{{/* do not render anything for the "postgres" user */}}
{{- if not (eq (index $v "name") "postgres") }}
# Standard PostgreSQL environment variables
- name: PGUSER
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: user
- name: PGPORT
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: port
- name: PGHOST
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: host
- name: PGPASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: password
- name: PGDATABASE
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: dbname
- name: PGBOUNCER_URI
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: pgbouncer-uri
# Legacy variables for backward compatibility
- name: POSTGRES_USER
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: user
- name: POSTGRES_PORT
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: port
- name: POSTGRES_HOST
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: host
- name: POSTGRES_HOST_READER
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: host
- name: POSTGRES_HOST_WRITER
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: host
- name: POSTGRES_PASS
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: password
- name: POSTGRES_DBNAME
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: dbname
- name: DATABASE_URL
  valueFrom:
    secretKeyRef:
      name: {{ $.Values.postgrescluster.name | default $.Release.Name }}-pguser-{{ index $v "name" }}
      key: uri
{{- end }}
{{- end }}
- name: PGADMIN_URI
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgrescluster.name | default .Release.Name }}-pguser-postgres
      key: uri
{{- end }}

{{/*
External PostgreSQL with plaintext credentials
*/}}
{{- define "eoapi.externalPlaintextPgSecrets" -}}
# Standard PostgreSQL environment variables
- name: PGUSER
  value: {{ .Values.postgresql.external.credentials.username | quote }}
- name: PGPORT
  value: {{ .Values.postgresql.external.port | quote }}
- name: PGHOST
  value: {{ .Values.postgresql.external.host | quote }}
- name: PGPASSWORD
  value: {{ .Values.postgresql.external.credentials.password | quote }}
- name: PGDATABASE
  value: {{ .Values.postgresql.external.database | quote }}
# Legacy variables for backward compatibility
- name: POSTGRES_USER
  value: {{ .Values.postgresql.external.credentials.username | quote }}
- name: POSTGRES_PORT
  value: {{ .Values.postgresql.external.port | quote }}
- name: POSTGRES_HOST
  value: {{ .Values.postgresql.external.host | quote }}
- name: POSTGRES_HOST_READER
  value: {{ .Values.postgresql.external.host | quote }}
- name: POSTGRES_HOST_WRITER
  value: {{ .Values.postgresql.external.host | quote }}
- name: POSTGRES_PASS
  value: {{ .Values.postgresql.external.credentials.password | quote }}
- name: POSTGRES_DBNAME
  value: {{ .Values.postgresql.external.database | quote }}
- name: DATABASE_URL
  value: "postgresql://{{ .Values.postgresql.external.credentials.username }}:{{ .Values.postgresql.external.credentials.password }}@{{ .Values.postgresql.external.host }}:{{ .Values.postgresql.external.port }}/{{ .Values.postgresql.external.database }}"
{{- end }}

{{/*
External PostgreSQL with secret credentials
*/}}
{{- define "eoapi.externalSecretPgSecrets" -}}
# Standard PostgreSQL environment variables
- name: PGUSER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.username }}
- name: PGPASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.password }}
# Legacy variables for backward compatibility
- name: POSTGRES_USER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.username }}
- name: POSTGRES_PASS
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.password }}

# Host, port, and database can be from the secret or from values
{{- if .Values.postgresql.external.existingSecret.keys.host }}
- name: PGHOST
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.host }}
- name: POSTGRES_HOST
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.host }}
- name: POSTGRES_HOST_READER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.host }}
- name: POSTGRES_HOST_WRITER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.host }}
{{- else }}
- name: PGHOST
  value: {{ .Values.postgresql.external.host | quote }}
- name: POSTGRES_HOST
  value: {{ .Values.postgresql.external.host | quote }}
- name: POSTGRES_HOST_READER
  value: {{ .Values.postgresql.external.host | quote }}
- name: POSTGRES_HOST_WRITER
  value: {{ .Values.postgresql.external.host | quote }}
{{- end }}

{{- if .Values.postgresql.external.existingSecret.keys.port }}
- name: PGPORT
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.port }}
- name: POSTGRES_PORT
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.port }}
{{- else }}
- name: PGPORT
  value: {{ .Values.postgresql.external.port | quote }}
- name: POSTGRES_PORT
  value: {{ .Values.postgresql.external.port | quote }}
{{- end }}

{{- if .Values.postgresql.external.existingSecret.keys.database }}
- name: PGDATABASE
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.database }}
- name: POSTGRES_DBNAME
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.database }}
{{- else }}
- name: PGDATABASE
  value: {{ .Values.postgresql.external.database | quote }}
- name: POSTGRES_DBNAME
  value: {{ .Values.postgresql.external.database | quote }}
{{- end }}

# Add DATABASE_URL for connection string
{{- if .Values.postgresql.external.existingSecret.keys.uri }}
- name: DATABASE_URL
  valueFrom:
    secretKeyRef:
      name: {{ .Values.postgresql.external.existingSecret.name }}
      key: {{ .Values.postgresql.external.existingSecret.keys.uri }}
{{- else }}
- name: DATABASE_URL
  value: "postgresql://$(PGUSER):$(PGPASSWORD)@$(PGHOST):$(PGPORT)/$(PGDATABASE)"
{{- end }}
{{- end }}

{{/*
Validate PostgreSQL configuration
*/}}
{{- define "eoapi.validatePostgresql" -}}
{{- include "eoapi.validatePgoUpgrade" . }}
{{- if not .Values.postgresql.type }}
  {{- fail "postgresql.type is required. New installs: set it to 'cloudnativepg'. Existing installs on the Crunchy operator: set it to 'postgrescluster' and postgrescluster.enabled to true to keep your database (deprecated), or follow docs/cloudnativepg.md to migrate. Switching a Crunchy install to 'cloudnativepg' without migrating deletes its database. Existing installs on the 'nginx' ingress class: also set ingress.className to 'nginx'." }}
{{- else if eq .Values.postgresql.type "cloudnativepg" }}
  {{- if .Values.postgrescluster.enabled }}
    {{- fail "When postgresql.type is 'cloudnativepg', postgrescluster.enabled must be set to false. To keep the deprecated Crunchy operator, set postgresql.type to 'postgrescluster' (see docs/cloudnativepg.md)" }}
  {{- end }}
{{- else if eq .Values.postgresql.type "postgrescluster" }}
  {{- if not .Values.postgrescluster.enabled }}
    {{- fail "When postgresql.type is 'postgrescluster', postgrescluster.enabled must be true" }}
  {{- end }}
  {{- include "eoapi.validatePostgresCluster" . }}
{{- else if eq .Values.postgresql.type "external-plaintext" }}
  {{- if .Values.postgrescluster.enabled }}
    {{- fail "When postgresql.type is 'external-plaintext', postgrescluster.enabled must be set to false" }}
  {{- end }}
  {{- if not .Values.postgresql.external.host }}
    {{- fail "When postgresql.type is 'external-plaintext', postgresql.external.host must be set" }}
  {{- end }}
  {{- if not .Values.postgresql.external.credentials.username }}
    {{- fail "When postgresql.type is 'external-plaintext', postgresql.external.credentials.username must be set" }}
  {{- end }}
  {{- if not .Values.postgresql.external.credentials.password }}
    {{- fail "When postgresql.type is 'external-plaintext', postgresql.external.credentials.password must be set" }}
  {{- end }}
{{- else if eq .Values.postgresql.type "external-secret" }}
  {{- if .Values.postgrescluster.enabled }}
    {{- fail "When postgresql.type is 'external-secret', postgrescluster.enabled must be set to false" }}
  {{- end }}
  {{- if not .Values.postgresql.external.existingSecret.name }}
    {{- fail "When postgresql.type is 'external-secret', postgresql.external.existingSecret.name must be set" }}
  {{- end }}
  {{- if not .Values.postgresql.external.existingSecret.keys.username }}
    {{- fail "When postgresql.type is 'external-secret', postgresql.external.existingSecret.keys.username must be set" }}
  {{- end }}
  {{- if not .Values.postgresql.external.existingSecret.keys.password }}
    {{- fail "When postgresql.type is 'external-secret', postgresql.external.existingSecret.keys.password must be set" }}
  {{- end }}
  {{- if not .Values.postgresql.external.existingSecret.keys.host }}
    {{- if not .Values.postgresql.external.host }}
      {{- fail "When postgresql.type is 'external-secret' and existingSecret.keys.host is not set, postgresql.external.host must be set" }}
    {{- end }}
  {{- end }}
{{- else }}
  {{- fail "postgresql.type must be one of: 'cloudnativepg', 'postgrescluster', 'external-plaintext', 'external-secret'" }}
{{- end }}
{{- end }}

{{/*
Refuse an upgrade that would make Helm delete this release's PGO PostgresCluster
(and with it, its data) unless it is annotated helm.sh/resource-policy=keep.
lookup returns nothing under helm template and ArgoCD, so this only guards helm upgrade.
lookup fails when the PostgresCluster CRD is missing, hence the Capabilities check.
The PostgresCluster is found by its Helm release annotation, not by postgrescluster.name,
because the new values may no longer carry the name it was installed with.
*/}}
{{- define "eoapi.validatePgoUpgrade" -}}
{{- $pgoApi := "postgres-operator.crunchydata.com/v1beta1/PostgresCluster" }}
{{- if and .Release.IsUpgrade .Values.postgresql.type (ne .Values.postgresql.type "postgrescluster") (.Capabilities.APIVersions.Has $pgoApi) }}
  {{- $list := lookup "postgres-operator.crunchydata.com/v1beta1" "PostgresCluster" .Release.Namespace "" }}
  {{- range $pgo := ($list.items | default list) }}
    {{- if and (eq (dig "metadata" "annotations" "meta.helm.sh/release-name" "" $pgo) $.Release.Name) (ne (dig "metadata" "annotations" "helm.sh/resource-policy" "" $pgo) "keep") }}
      {{- fail (printf "This release has a Crunchy PostgresCluster '%s'. Upgrading with postgresql.type '%s' would delete it and its data. Set postgresql.type to 'postgrescluster' and postgrescluster.enabled to true to keep it, or follow docs/cloudnativepg.md to migrate." $pgo.metadata.name $.Values.postgresql.type) }}
    {{- end }}
  {{- end }}
{{- end }}
{{- end }}

{{/*
validate:
1. the .Values.postgrescluster.users array does not have more than two elements.
2. at least one of the users is named "postgres".
*/}}
{{- define "eoapi.validatePostgresCluster" -}}
{{- $users := .Values.postgrescluster.users | default (list) -}}

{{- if gt (len $users) 2 -}}
  {{- fail "The users array in postgrescluster should not have more than two users declared b/c the last user declared will override all secrets generated in eoapi.pgstacSecrets" -}}
{{- end -}}

{{- $hasPostgres := false -}}
{{- range $index, $user := $users -}}
  {{- if eq $user.name "postgres" -}}
    {{- $hasPostgres = true -}}
  {{- end -}}
{{- end -}}

{{- if not $hasPostgres -}}
  {{- fail "The users array in postgrescluster must contain at least one user named 'postgres'." -}}
{{- end -}}

{{- end -}}
