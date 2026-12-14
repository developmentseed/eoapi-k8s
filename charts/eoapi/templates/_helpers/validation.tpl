{{/*
values.schema.json doesn't play nice combined value checks
so we use this helper function to check autoscaling rules
*/}}
{{- define "eoapi.validateAutoscaleRules" -}}
{{- range .Values.apiServices }}
{{- $autoscaling := (index $.Values . "autoscaling") | default dict }}
{{- if and $autoscaling.enabled (or (eq $autoscaling.type "requestRate") (eq $autoscaling.type "both")) }}
{{- if and (not $autoscaling.requestRateQuery) (not $.Values.ingress.enabled) }}
{{- fail (printf "%s.autoscaling.type %q reads ingress request metrics: enable ingress or set a custom %s.autoscaling.requestRateQuery" . $autoscaling.type .) }}
{{- end }}
{{- if not $.Values.keda.prometheusAddress }}
{{- fail (printf "%s.autoscaling.type %q queries Prometheus: set keda.prometheusAddress" . $autoscaling.type) }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Fail while tools removed in 1.0 are still enabled: upgrading would delete them,
including the Prometheus and Grafana volumes and their data.
*/}}
{{- define "eoapi.validateRemovedTools" -}}
{{- $set := list -}}
{{- $m := .Values.monitoring | default dict -}}
{{- range $k := list "prometheus" "metricsServer" "prometheusAdapter" -}}
{{- if (index $m $k | default dict).enabled -}}
{{- $set = append $set (printf "monitoring.%s.enabled" $k) -}}
{{- end -}}
{{- end -}}
{{- if ((.Values.observability | default dict).grafana | default dict).enabled -}}
{{- $set = append $set "observability.grafana.enabled" -}}
{{- end -}}
{{- if (.Values.knative | default dict).enabled -}}
{{- $set = append $set "knative.enabled" -}}
{{- end -}}
{{- if $set -}}
{{- fail (printf "%s: these tools are no longer part of the chart, and upgrading would delete them and their data. Follow docs/observability.md#migrating-from-the-bundled-stack, then remove these keys." (join ", " $set)) -}}
{{- end -}}
{{- end -}}

{{/*
Validate stac-auth-proxy configuration
Ensures OIDC_DISCOVERY_URL is set when stac-auth-proxy is enabled
Ensures stac-auth-proxy cannot be enabled when stac is disabled
*/}}
{{- define "eoapi.validateStacAuthProxy" -}}
{{- if index .Values "stac-auth-proxy" "enabled" }}
{{- if not .Values.stac.enabled }}
{{- fail "stac-auth-proxy cannot be enabled when stac.enabled is false. Enable stac first or disable stac-auth-proxy." }}
{{- end }}
{{- if not (index .Values "stac-auth-proxy" "env" "OIDC_DISCOVERY_URL") }}
{{- fail "stac-auth-proxy.env.OIDC_DISCOVERY_URL is required when stac-auth-proxy is enabled. Set it to your OpenID Connect discovery URL (e.g., https://your-auth-server/.well-known/openid-configuration)" }}
{{- end }}
{{- end }}
{{- end -}}
