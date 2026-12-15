#!/usr/bin/env bash

# eoAPI Scripts - Deployment Management
# Deploy and debug eoAPI instances on Kubernetes

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

source "${SCRIPT_DIR}/lib/common.sh"
source "${SCRIPT_DIR}/lib/k8s.sh"

# Defaults
RELEASE_NAME="${RELEASE_NAME:-eoapi}"
NAMESPACE="${NAMESPACE:-eoapi}"
readonly PGO_VERSION="${PGO_VERSION:-6.0.3}"
readonly CNPG_CHART_VERSION="${CNPG_CHART_VERSION:-0.29.2}"
TIMEOUT="${TIMEOUT:-6m}"
LOCAL_PROFILE="${LOCAL_PROFILE:-}"
DATABASE="${DATABASE:-cnpg}"
# Global array for custom values files
declare -a VALUES_FILES=()

resolve_local_profile_file() {
    local profile="$1"

    case "$profile" in
        k3d|k3s)
            echo "charts/eoapi/profiles/local/k3s.yaml"
            ;;
        minikube)
            echo "charts/eoapi/profiles/local/minikube.yaml"
            ;;
        *)
            log_error "Unknown local profile: $profile (expected k3d or minikube)"
            return 1
            ;;
    esac
}

values_include_local_profile() {
    local values_file
    for values_file in "${VALUES_FILES[@]}"; do
        if [[ "$values_file" == *profiles/local/* ]]; then
            return 0
        fi
    done
    return 1
}

# Install the cluster tools the experimental profile expects alongside the chart
# (scripts/stack: Knative operator, Prometheus, KEDA, Grafana), then
# Knative Serving/Eventing. Versions live in scripts/stack/Chart.yaml (Renovate).
install_test_stack() {
    local stack_dir="${PROJECT_ROOT}/scripts/stack"

    log_info "Installing test stack..."
    helm repo add knative https://knative.github.io/operator --force-update >/dev/null
    helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
    helm repo add grafana-community https://grafana-community.github.io/helm-charts --force-update >/dev/null
    helm repo add kedacore https://kedacore.github.io/charts --force-update >/dev/null
    helm dependency build "$stack_dir" || return 1
    helm upgrade --install eoapi-stack "$stack_dir" -n "$NAMESPACE" --wait || return 1
    kubectl apply -f "${stack_dir}/knative.yaml" || return 1

    # The chart renders the CloudEvents sink only once these CRDs exist; its hooks need Knative Ready
    log_info "Waiting for Knative..."
    kubectl wait --for=condition=Ready knativeserving/knative-serving -n knative-serving --timeout=600s || return 1
    kubectl wait --for=condition=Ready knativeeventing/knative-eventing -n knative-eventing --timeout=600s || return 1
    log_success "Test stack installed"
}

show_help() {
    cat <<EOF
Deployment Management for eoAPI

USAGE:
    $(basename "$0") [OPTIONS] <COMMAND> [ARGS]

COMMANDS:
    run             Deploy eoAPI with Helm
    debug           Show deployment diagnostics

OPTIONS:
    -h, --help      Show this help message
    -d, --debug     Enable debug mode
    -n, --namespace Set Kubernetes namespace
    -f, --values    Additional Helm values file(s) (can be specified multiple times)
    --profile TYPE  Local cluster profile: k3d (Traefik) or minikube (NGINX)
    --database TYPE Database operator: cnpg (CloudNativePG, default) or pgo (deprecated Crunchy operator)
    --release NAME  Helm release name (default: ${RELEASE_NAME})
    --timeout TIME  Deployment timeout (default: ${TIMEOUT})

EXAMPLES:
    # Deploy eoAPI on k3d
    $(basename "$0") run --profile k3d

    # Deploy eoAPI on minikube
    $(basename "$0") run --profile minikube

    # Deploy eoAPI on k3d with the deprecated Crunchy operator (PGO)
    $(basename "$0") run --profile k3d --database pgo

    # Deploy with custom values
    $(basename "$0") run --profile k3d -f examples/browser-customization.yaml

    # Debug deployment
    $(basename "$0") debug
EOF
}

run_deployment() {
    local deploy_timeout="${1:-$TIMEOUT}"

    if [[ -n "$LOCAL_PROFILE" ]]; then
        resolve_local_profile_file "$LOCAL_PROFILE" >/dev/null || return 1
        if values_include_local_profile; then
            log_error "Cannot combine --profile with -f profiles/local/*"
            return 1
        fi
    fi

    log_info "Deploying eoAPI (release: ${RELEASE_NAME}, namespace: ${NAMESPACE})"

    check_requirements kubectl helm || return 1
    validate_cluster || return 1

    create_namespace "$NAMESPACE"

    # A -f file that selects an external database brings its own; the last file setting the type wins, as in Helm
    local db_choice="$DATABASE" values_file db_type
    if [[ ${#VALUES_FILES[@]} -gt 0 ]]; then
        check_requirements yq || return 1
        for values_file in "${VALUES_FILES[@]}"; do
            db_type=$(yq -r '.postgresql.type // ""' "$values_file" 2>/dev/null) || db_type=""
            if [[ $db_type == external-* ]]; then db_choice=external; elif [[ -n $db_type ]]; then db_choice="$DATABASE"; fi
        done
    fi

    local notifier_secret="$RELEASE_NAME-db-app" db_values=$'postgresql:\n  type: cloudnativepg'
    case "$db_choice" in
        external)
            log_info "Values select an external database: no operator install; set the notifier's existingSecret in your values"
            notifier_secret=""
            ;;
        pgo)
            # Deprecated: remove this branch and the --database option when PGO support is removed
            log_info "Installing PostgreSQL Operator v${PGO_VERSION}..."
            if helm list -q | grep -q "^pgo$"; then
                helm upgrade pgo oci://registry.developers.crunchydata.com/crunchydata/pgo \
                    --version "$PGO_VERSION" --set disable_check_for_upgrades=true
            else
                helm install pgo oci://registry.developers.crunchydata.com/crunchydata/pgo \
                    --version "$PGO_VERSION" --set disable_check_for_upgrades=true
            fi

            log_info "Waiting for PGO to be ready..."
            kubectl wait --for=condition=Available deployment/pgo --timeout=300s
            notifier_secret="$RELEASE_NAME-pguser-eoapi"
            db_values=$'postgresql:\n  type: postgrescluster\npostgrescluster:\n  enabled: true'
            ;;
        cnpg)
            log_info "Installing CloudNativePG operator (chart v${CNPG_CHART_VERSION})..."
            helm upgrade --install cnpg cloudnative-pg \
                --repo https://cloudnative-pg.github.io/charts \
                --version "$CNPG_CHART_VERSION" \
                --namespace cnpg-system --create-namespace --wait
            ;;
        *)
            log_error "Unknown database: $DATABASE (expected pgo or cnpg)"
            return 1
            ;;
    esac

    cd "$PROJECT_ROOT"
    log_info "Building Helm dependencies from Chart.lock..."
    if ! ensure_chart_dependencies charts/eoapi; then
        log_error "Failed to build Helm chart dependencies"
        return 1
    fi

    local helm_cmd="helm upgrade --install $RELEASE_NAME charts/eoapi -n $NAMESPACE --create-namespace"
    local testing_mode=false

    if [[ -f "charts/eoapi/profiles/experimental.yaml" ]]; then
        install_test_stack || return 1
        log_info "Applying experimental profile..."
        helm_cmd="$helm_cmd -f charts/eoapi/profiles/experimental.yaml"
        # Prometheus from the test stack, for request-rate autoscaling
        helm_cmd="$helm_cmd --set keda.prometheusAddress=http://prometheus-server.$NAMESPACE.svc.cluster.local"
        testing_mode=true
    fi

    # Apply explicit local profile when requested
    if [[ -n "$LOCAL_PROFILE" ]]; then
        local profile_file
        profile_file=$(resolve_local_profile_file "$LOCAL_PROFILE") || return 1
        if [[ -f "$profile_file" ]]; then
            log_info "Applying local profile: $LOCAL_PROFILE ($profile_file)"
            helm_cmd="$helm_cmd -f $profile_file"
        else
            log_error "Local profile file not found: $profile_file"
            return 1
        fi
    fi

    # A values file, not --set, so a -f file that picks another database (e.g. external) wins
    local db_values_file="/tmp/eoapi-db-values-${RELEASE_NAME}.yaml"
    helm_cmd="$helm_cmd -f $db_values_file"

    # Add custom values files
    if [[ ${#VALUES_FILES[@]} -gt 0 ]]; then
        for values_file in "${VALUES_FILES[@]}"; do
            if [[ -f "$values_file" ]]; then
                log_info "Applying custom values from: $values_file"
                helm_cmd="$helm_cmd -f $values_file"
            else
                log_error "Values file not found: $values_file"
                return 1
            fi
        done
    fi

    if [[ -n "$notifier_secret" ]]; then
        helm_cmd="$helm_cmd --set eoapi-notifier.config.sources[0].type=pgstac"
        helm_cmd="$helm_cmd --set eoapi-notifier.config.sources[0].config.connection.existingSecret.name=$notifier_secret"
    fi

    # Set UPSTREAM_URL and OIDC_DISCOVERY_URL dynamically for stac-auth-proxy when testing mode is enabled
    # Testing mode enables stac-auth-proxy, so we need to set the correct service names
    # Also configure STAC service to run without root path when behind auth proxy
    if [[ "$testing_mode" == "true" ]]; then
        # Create temporary values file for dynamic stac-auth-proxy configuration
        local temp_values="/tmp/stac-auth-proxy-values-${RELEASE_NAME}.yaml"
        cat > "$temp_values" <<EOF
stac-auth-proxy:
  env:
    UPSTREAM_URL: "http://${RELEASE_NAME}-stac:8080"
    OIDC_DISCOVERY_URL: "http://${RELEASE_NAME}-mock-oidc-server.${NAMESPACE}.svc.cluster.local:8080/.well-known/openid-configuration"
    # Subchart default points at localhost:8081 (oauth2-proxy sidecar); override for mock OIDC service.
    OIDC_DISCOVERY_INTERNAL_URL: "http://${RELEASE_NAME}-mock-oidc-server.${NAMESPACE}.svc.cluster.local:8080/.well-known/openid-configuration"
  initContainers:
    - name: wait-for-mock-oidc
      image: busybox:1.35
      command: ['sh', '-c', 'until nc -z ${RELEASE_NAME}-mock-oidc-server.${NAMESPACE}.svc.cluster.local 8080; do echo waiting for mock-oidc; sleep 2; done']
    - name: wait-for-stac
      image: busybox:1.35
      command: ['sh', '-c', 'until nc -z ${RELEASE_NAME}-stac.${NAMESPACE}.svc.cluster.local 8080; do echo waiting for stac service; sleep 2; done']
EOF
        helm_cmd="$helm_cmd -f $temp_values"
        # Configure STAC service to run without root path when behind auth proxy
        # Empty string makes STAC service run at root path (no --root-path argument)
        helm_cmd="$helm_cmd --set 'stac.overrideRootPath='"
    fi

    if is_ci; then
        log_info "Applying CI-specific configurations..."
        testing_mode=true
    fi

    helm_cmd="$helm_cmd --timeout $deploy_timeout"

    log_info "Deploying eoAPI..."
    local deploy_result=0 helm_status=0
    # Written just for helm and removed straight after, so no early return leaves it behind
    printf '%s\n' "$db_values" > "$db_values_file"
    eval "$helm_cmd" || helm_status=$?
    rm -f "$db_values_file"
    if [[ $helm_status -eq 0 ]]; then
        log_success "eoAPI deployed successfully"

        if kubectl get job -n "$NAMESPACE" -l "app=$RELEASE_NAME-pgstac-migrate" >/dev/null 2>&1; then
            log_info "Waiting for pgstac-migrate job to complete..."
            if ! kubectl wait --for=condition=complete job -l "app=$RELEASE_NAME-pgstac-migrate" -n "$NAMESPACE" --timeout=600s; then
                log_error "pgstac-migrate job failed to complete"
                kubectl describe job -l "app=$RELEASE_NAME-pgstac-migrate" -n "$NAMESPACE"
                kubectl logs -l "app=$RELEASE_NAME-pgstac-migrate" -n "$NAMESPACE" --tail=50 || true
                return 1
            fi
        fi

        if kubectl get job -n "$NAMESPACE" -l "app=$RELEASE_NAME-pgstac-load-samples" >/dev/null 2>&1; then
            log_info "Waiting for pgstac-load-samples job to complete..."
            if ! kubectl wait --for=condition=complete job -l "app=$RELEASE_NAME-pgstac-load-samples" -n "$NAMESPACE" --timeout=600s; then
                log_error "pgstac-load-samples job failed to complete"
                kubectl describe job -l "app=$RELEASE_NAME-pgstac-load-samples" -n "$NAMESPACE"
                kubectl logs -l "app=$RELEASE_NAME-pgstac-load-samples" -n "$NAMESPACE" --tail=50 || true
                return 1
            fi
        fi

        log_info "Waiting for deployments to be ready..."
        kubectl wait --for=condition=Available deployment --all -n "$NAMESPACE" --timeout="$deploy_timeout" || {
            log_warn "Some deployments may not be ready yet"
        }

        echo ""
        kubectl get pods -n "$NAMESPACE" -l "app.kubernetes.io/instance=$RELEASE_NAME"
        echo ""

        log_info "Available services:"
        kubectl get svc -n "$NAMESPACE" -l "app.kubernetes.io/instance=$RELEASE_NAME"

        # HPAs ignore CPU samples from just-started pods; wait until they can compute metrics
        if [[ -n "$(kubectl get hpa -n "$NAMESPACE" -o name 2>/dev/null)" ]]; then
            log_info "Waiting for HPA metrics..."
            kubectl wait --for=condition=ScalingActive hpa --all -n "$NAMESPACE" --timeout=300s || {
                log_warn "Some HPAs have no metrics yet"
            }
            kubectl get hpa -n "$NAMESPACE"
        fi
    else
        log_error "Deployment failed"
        deploy_result=1
    fi

    # Cleanup temporary files
    if [[ "$testing_mode" == "true" ]] && [[ -f "/tmp/stac-auth-proxy-values-${RELEASE_NAME}.yaml" ]]; then
        rm -f "/tmp/stac-auth-proxy-values-${RELEASE_NAME}.yaml"
    fi

    return $deploy_result
}

debug_deployment() {
    log_info "Debugging eoAPI deployment (namespace: ${NAMESPACE})"

    check_requirements kubectl helm || return 1

    echo ""
    echo "═══ Helm Releases ═══"
    helm list -n "$NAMESPACE"

    echo ""
    echo "═══ Pod Status ═══"
    kubectl get pods -n "$NAMESPACE" -o wide

    echo ""
    echo "═══ Pod Descriptions ═══"
    for pod in $(kubectl get pods -n "$NAMESPACE" -o name); do
        echo "── ${pod#pod/} ──"
        kubectl describe "$pod" -n "$NAMESPACE" | grep -E "^(Status:|Ready:|Restart Count:|Events:)" -A 5
        echo ""
    done

    echo "═══ Services ═══"
    kubectl get svc -n "$NAMESPACE"

    echo ""
    echo "═══ Ingress ═══"
    kubectl get ingress -n "$NAMESPACE" 2>/dev/null || echo "No ingress found"

    echo ""
    echo "═══ Recent Events ═══"
    kubectl get events -n "$NAMESPACE" --sort-by='.lastTimestamp' | tail -20

    echo ""
    echo "═══ Recent Logs (last 50 lines per pod) ═══"
    for pod in $(kubectl get pods -n "$NAMESPACE" -o jsonpath='{.items[*].metadata.name}'); do
        echo "── $pod ──"
        kubectl logs -n "$NAMESPACE" "$pod" --tail=50 2>/dev/null || echo "No logs available"
        echo ""
    done

    echo "═══ Health Check ═══"
    local issues=0

    pending=$(kubectl get pods -n "$NAMESPACE" --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l)
    if [[ $pending -gt 0 ]]; then
        log_warn "Found $pending pending pods"
        ((issues++))
    fi

    crashloop=$(kubectl get pods -n "$NAMESPACE" -o json | jq -r '.items[] | select(.status.containerStatuses[]?.state.waiting.reason == "CrashLoopBackOff") | .metadata.name' 2>/dev/null | wc -l)
    if [[ $crashloop -gt 0 ]]; then
        log_warn "Found $crashloop pods in CrashLoopBackOff"
        ((issues++))
    fi

    if [[ $issues -eq 0 ]]; then
        log_success "No obvious issues detected"
    else
        log_warn "Found $issues potential issues"
    fi
}

main() {
    local timeout="$TIMEOUT"
    local release_name="$RELEASE_NAME"
    local command=""

    # Parse options
    while [[ $# -gt 0 ]]; do
        case $1 in
            -h|--help)
                show_help
                exit 0
                ;;
            -d|--debug)
                export DEBUG_MODE=true
                shift
                ;;
            -n|--namespace)
                NAMESPACE="$2"
                shift 2
                ;;
            -f|--values)
                VALUES_FILES+=("$2")
                shift 2
                ;;
            --release)
                release_name="$2"
                RELEASE_NAME="$release_name"
                shift 2
                ;;
            --timeout)
                timeout="$2"
                TIMEOUT="$timeout"
                shift 2
                ;;
            --profile)
                LOCAL_PROFILE="$2"
                shift 2
                ;;
            --database)
                DATABASE="$2"
                shift 2
                ;;
            run|debug)
                command="$1"
                shift
                ;;
            *)
                log_error "Unknown option: $1"
                show_help
                exit 1
                ;;
        esac
    done

    if [[ -z "$command" ]]; then
        log_error "No command specified"
        show_help
        exit 1
    fi

    case "$command" in
        run)
            run_deployment "$timeout"
            ;;
        debug)
            debug_deployment
            ;;
        *)
            log_error "Unknown command: $command"
            exit 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
