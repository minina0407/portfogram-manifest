#!/usr/bin/env bash
# Resolve the same controller labels and target ports that Kubernetes sees.
set -euo pipefail
bootstrap=argocd/bootstrap/argo-rollouts.yaml
release=$(yq -r '.metadata.name' "$bootstrap")
ns=$(yq -r '.spec.destination.namespace' "$bootstrap")
labels=$(
  yq -r '.spec.source.helm.values' "$bootstrap" |
    helm template "$release" "$(yq -r '.spec.source.chart' "$bootstrap")" \
      --repo "$(yq -r '.spec.source.repoURL' "$bootstrap")" \
      --version "$(yq -r '.spec.source.targetRevision' "$bootstrap")" \
      -n "$ns" -f - |
    yq -o=json 'select(.kind == "Deployment" and .metadata.name == "argo-rollouts") | .spec.template.metadata.labels'
)
jq -e '."app.kubernetes.io/component" == "rollouts-controller"' <<< "$labels" >/dev/null

check_analysis() {
  local env=$1 values=$2 service=$3
  local address="http://$service.observability.svc.cluster.local:9090"
  helm template portfogram-api apps/spring-boot -n portfogram -f "apps/spring-boot/$values" |
    yq -o=json 'select(.kind == "AnalysisTemplate") | .spec.metrics' |
    jq -se --arg address "$address" 'length == 1 and (.[0] | length > 0 and all(.provider.prometheus.address == $address))' >/dev/null

  kubectl kustomize --enable-helm "apps/monitoring/overlays/$env" |
    yq -o=json 'select(.kind == "NetworkPolicy" or .kind == "Service" or .kind == "Deployment")' |
    jq -se --argjson labels "$labels" --arg ns "$ns" --arg service "$service" '
      def resource($kind; $name):
        [.[] | select(.kind == $kind and .metadata.name == $name)]
        | if length == 1 then .[0] else error("Expected one " + $kind + "/" + $name) end;
      resource("Deployment"; $service).spec.template as $pod |
      resource("Service"; $service).spec as $svc |
      ($svc.ports[] | select(.port == 9090) | .targetPort) as $target |
      ($pod.spec.containers[].ports[]? |
        select(.containerPort == $target or .name == $target) | .containerPort) as $port |
      resource("NetworkPolicy"; "analysis-from-argo-rollouts") as $policy |
      $svc.selector == {app: $service} and $pod.metadata.labels.app == $service and
      $policy.metadata.namespace == "observability" and
      $policy.spec.podSelector == {matchLabels: $svc.selector} and
      $policy.spec.ingress == [{
        from: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": $ns}},
                podSelector: {matchLabels: $labels}}],
        ports: [{protocol: "TCP", port: $port}]
      }]' >/dev/null
  echo "PASS Rollouts analysis ($env) -> $address"
}
check_analysis dev values-portfogram-api-dev.yaml prometheus
check_analysis prod values-prod.yaml thanos-query
