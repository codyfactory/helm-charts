#!/usr/bin/env bash
set -euo pipefail
chart=charts/cody-execution
values=examples/lint-values.yaml
validate_documents() {
  awk '
    function check() {
      if ((versions || kinds) && (versions != 1 || kinds != 1)) {
        print "Rendered YAML document must contain exactly one apiVersion and kind" > "/dev/stderr"
        invalid = 1
      }
      versions = kinds = 0
    }
    /^---[[:space:]]*$/ { check() }
    /^apiVersion:/ { versions++ }
    /^kind:/ { kinds++ }
    END { check(); exit invalid }
  '
}
rendered="$(helm template fixture "$chart" -f "$values")"
rg -q -- '--fresh-only' <<<"$rendered"
rg -q -- 'name: fixture-runtime-auth' <<<"$rendered"
rg -q -- 'name: fixture-installation-token' <<<"$rendered"
rg -q -- 'kind: Workflow' <<<"$rendered"
rg -q -- 'resourceID: "installation-fixture"' <<<"$rendered"
for invalid in 'installationTokenSecret=external' 'receipts.initializeOnInstall=false,onboarding.image='; do
  if helm template fixture "$chart" -f "$values" --set "$invalid" >/dev/null 2>&1; then
    echo "Invalid chart configuration unexpectedly rendered: $invalid" >&2
    exit 1
  fi
done
# Offline upgrade is refused when it cannot read the saved runtime key.
if helm template fixture "$chart" -f "$values" --is-upgrade --set receipts.initializeOnInstall=false >/dev/null 2>&1; then
  echo 'Offline upgrade generated a replacement runtime key' >&2
  exit 1
fi
external="$(helm template fixture "$chart" -f "$values" -f examples/existing-secrets.yaml --is-upgrade)"
if rg -q '^kind: Secret$|initialize-receipts' <<<"$external"; then
  echo 'Existing-Secret mode must neither own customer keys nor initialize retained storage' >&2
  exit 1
fi

rg -q 'name: fixture-execution-plane' <<<"$rendered"
rg -q -- '--execution-plane-url' <<<"$rendered"
rg -q -- '--runtime-token-file' <<<"$rendered"
rg -q -- '--asset-validation-directory' <<<"$rendered"
rg -q 'claimName: receipts-fixture-execution-plane-0' <<<"$rendered"
rg -q 'resources: \[agents/status\]' <<<"$rendered"
for retired in 'workerTokenSecret=old' 'sandbox.assetPullSecret=old' 'sandbox.assetGitSecret=old'; do
  if helm template fixture "$chart" -f "$values" --set "$retired" >/dev/null 2>&1; then
    echo "Retired value unexpectedly accepted: $retired" >&2
    exit 1
  fi
done
azure="$(helm template fixture "$chart" -f "$values" --set assetAccess.azure.tenantID=tenant,assetAccess.azure.clientID=client)"
rg -q 'audience: api://AzureADTokenExchange' <<<"$azure"
test "$(rg -c -- '--asset-access-config' <<<"$azure")" = 1
if helm template fixture "$chart" -f "$values" --set assetAccess.azure.clientID=client >/dev/null 2>&1; then
  echo 'Incomplete Azure identity unexpectedly accepted' >&2
  exit 1
fi

broker="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --include-crds)"
rg -q 'name: fixture-broker-kubernetes' <<<"$broker"
rg -q -- '--broker-listen=:8444' <<<"$broker"
rg -q -- '--transport-mode=mesh' <<<"$broker"
rg -q -- '--feed-transport-mode=mesh' <<<"$broker"
rg -q -- '--broker-feed-transport-mode=mesh' <<<"$broker"
rg -q -- '--feed-url=http://fixture-broker-feed.default.svc.cluster.local:8444' <<<"$broker"
rg -q '"transportMode":"mesh"' <<<"$broker"
rg -q 'name: accessprofiles.execution.cody.so' <<<"$broker"
rg -q 'accessProfileRef:' <<<"$broker"
rg -q 'resources: \[accessprofiles/status\]' <<<"$broker"
rg -q 'resources: \[tokenreviews\]' <<<"$broker"
if rg -q 'fixture-broker-azure|serviceaccounts/token|impersonate|IDENTITY_ENDPOINT|api://AzureADTokenExchange|--tls-cert|--broker-tls-cert|--feed-ca|"identities"' <<<"$broker"; then
  echo 'Kubernetes-only mesh broker rendered privileged identity grants, TLS, or Azure access' >&2
  exit 1
fi
azure_broker="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.azure.enabled=true)"
rg -q 'name: fixture-broker-azure' <<<"$azure_broker"
controller_rbac="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --show-only templates/rbac.yaml)"
rg -U -q 'resources: \[serviceaccounts\]\n    verbs: \[get\]' <<<"$controller_rbac"
test "$(rg -c 'resources: \[pods, serviceaccounts\]' <<<"$azure_broker")" = 2
rg -U -q 'resources: \[pods, serviceaccounts\]\n    verbs: \[get, watch\]' <<<"$azure_broker"
if rg -q 'resourceNames:' <<<"$controller_rbac"; then
  echo 'Controller ServiceAccount metadata lookup unexpectedly requires per-profile grants' >&2
  exit 1
fi
rg -U -q 'resources: \[serviceaccounts\]\n    resourceNames: \[sre-reader\]\n    verbs: \[impersonate\]' examples/access-profile.yaml
rg -U -q 'resources: \[serviceaccounts/token\]\n    resourceNames: \[sre-reader\]\n    verbs: \[create\]' examples/access-profile-azure-rbac.yaml
if rg -q 'sre-profile-resolver|verbs: \[get, watch\]' examples/access-profile.yaml examples/access-profile-azure-rbac.yaml; then
  echo 'Profile examples unexpectedly require metadata observation grants' >&2
  exit 1
fi
test "$(rg -c -- '--kube-api-qps=20' <<<"$azure_broker")" = 2
test "$(rg -c -- '--kube-api-burst=40' <<<"$azure_broker")" = 2
broker_limits="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.azure.enabled=true,kubernetes.burst=25 --set-json kubernetes.qps=12.5)"
test "$(rg -c -- '--kube-api-qps=12.5' <<<"$broker_limits")" = 2
test "$(rg -c -- '--kube-api-burst=25' <<<"$broker_limits")" = 2
if rg -q 'serviceaccounts/token|impersonate' <<<"$azure_broker"; then
  echo 'Chart must not create admin-owned selected-identity grants' >&2
  exit 1
fi
for invalid in 'accessBroker.replicas=0' 'accessBroker.topologySpreadConstraints[0].whenUnsatisfiable=Sometimes' 'accessBroker.networkPolicy.externalEnforcementConfigured=false' 'accessBroker.enabled=false,accessBroker.azure.enabled=true' 'accessBroker.transport.mode=invalid' 'accessBroker.tlsSecret=unexpected' 'accessBroker.caSecret=unexpected' 'accessBroker.transport.mode=tls' 'accessBroker.identities[0].agentUID=retired'; do
  if helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set "$invalid" >/dev/null 2>&1; then
    echo "Invalid broker configuration unexpectedly rendered: $invalid" >&2
    exit 1
  fi
done
spread="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.azure.enabled=true)"
test "$(rg -c '^      topologySpreadConstraints:$' <<<"$spread")" = 2
test "$(rg -c 'whenUnsatisfiable: ScheduleAnyway' <<<"$spread")" = 2
for mode in kubernetes azure; do
  rg -U -q "whenUnsatisfiable: ScheduleAnyway\n          labelSelector:\n            matchLabels:\n              app: fixture-broker-$mode\n" <<<"$spread"
done
strict="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set-json 'accessBroker.topologySpreadConstraints=[{"maxSkew":1,"topologyKey":"topology.kubernetes.io/zone","whenUnsatisfiable":"DoNotSchedule"}]')"
rg -q 'topologyKey: topology.kubernetes.io/zone' <<<"$strict"
rg -q 'whenUnsatisfiable: DoNotSchedule' <<<"$strict"
single="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.replicas=1 --set-json 'accessBroker.topologySpreadConstraints=[]' --show-only templates/access-broker.yaml)"
rg -q '^  replicas: 1$' <<<"$single"
if rg -q 'topologySpreadConstraints' <<<"$single"; then
  echo 'Empty topologySpreadConstraints unexpectedly rendered' >&2
  exit 1
fi
plaintext="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=plaintext)"
rg -q -- '--transport-mode=plaintext' <<<"$plaintext"
rg -q -- '--broker-feed-transport-mode=plaintext' <<<"$plaintext"
tls="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=tls,accessBroker.tlsSecret=server-tls,accessBroker.feedTLSSecret=feed-tls,accessBroker.caSecret=trust)"
rg -q -- '--tls-cert=/etc/cody/broker-tls/tls.crt' <<<"$tls"
rg -q -- '--broker-tls-cert=/broker-feed-tls/tls.crt' <<<"$tls"
rg -q -- '--feed-url=https://fixture-broker-feed.default.svc.cluster.local:8444' <<<"$tls"
rg -q 'secretName: "trust"' <<<"$tls"
for invalid in 'accessBroker.tlsSecret=' 'accessBroker.feedTLSSecret='; do
  if helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=tls,accessBroker.tlsSecret=server-tls,accessBroker.feedTLSSecret=feed-tls --set "$invalid" >/dev/null 2>&1; then
    echo "Incomplete TLS configuration unexpectedly rendered: $invalid" >&2
    exit 1
  fi
done
system_roots="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=tls,accessBroker.tlsSecret=server-tls,accessBroker.feedTLSSecret=feed-tls)"
if rg -q -- '--feed-ca|mountPath: /broker-ca' <<<"$system_roots"; then
  echo 'System-root TLS unexpectedly mounts an empty custom CA' >&2
  exit 1
fi
mixed="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.brokerToFeed.mode=tls,accessBroker.feedTLSSecret=feed-tls,accessBroker.caSecret=trust)"
rg -q -- '--transport-mode=mesh' <<<"$mixed"
rg -q -- '--feed-transport-mode=tls' <<<"$mixed"
rg -q -- '--broker-tls-cert=/broker-feed-tls/tls.crt' <<<"$mixed"
if rg -q -- '--tls-cert=|mountPath: /broker-ca' <<<"$mixed"; then
  echo 'HTTP sandbox leg unexpectedly configures TLS' >&2
  exit 1
fi
managed="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=tls,accessBroker.issuerRef.name=internal,accessBroker.caSecret=trust,accessBroker.azure.enabled=true)"
test "$(rg -c '^kind: Certificate$' <<<"$managed")" = 2
rg -q '"caFile":"/broker-ca/ca.crt"' <<<"$managed"
rg -q -- '--feed-ca=/etc/cody/feed-ca/ca.crt' <<<"$managed"
if helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=tls,accessBroker.issuerRef.name=internal >/dev/null 2>&1; then
  echo 'Managed TLS without a CA Secret unexpectedly rendered' >&2
  exit 1
fi
rg -q 'secretName: fixture-broker-tls' <<<"$managed"
rg -q 'fixture-broker-azure.default.svc.cluster.local' <<<"$managed"
if helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set accessBroker.transport.mode=tls,accessBroker.issuerRef.name=internal,accessBroker.caSecret=trust,accessBroker.tlsSecret=ambiguous >/dev/null 2>&1; then
  echo 'Mixed managed and existing TLS Secrets unexpectedly rendered' >&2
  exit 1
fi
cilium_broker="$(helm template fixture "$chart" -f "$values" -f examples/broker.yaml --set networkPolicy.enabled=true,accessBroker.networkPolicy.provider=cilium)"
rg -q 'kind: CiliumNetworkPolicy' <<<"$cilium_broker"
rg -q 'port: "8443"' <<<"$cilium_broker"
if rg -q 'matchName: management.azure.com|matchName: api.loganalytics.io' <<<"$cilium_broker"; then
  echo 'Kubernetes-only broker unexpectedly enables Azure network destinations' >&2
  exit 1
fi
rg -q -- '--broker-sandbox-service-account=fixture-sandbox' <<<"$broker"
rg -q -- '--sandbox-service-account=fixture-sandbox' <<<"$broker"
rg -q '^automountServiceAccountToken: false$' <<<"$broker"
if rg -q 'client-ca|client-signer|broker-client-ca|verbs: \[get, create, update, delete\]' <<<"$broker"; then
  echo 'Retired client-certificate provisioning unexpectedly rendered' >&2
  exit 1
fi
for mode in broker azure_broker; do
  rendered="${!mode}"
  binding="$(sed -n '/^kind: ClusterRoleBinding$/,/^---$/p' <<<"$rendered")"
  rg -q 'name: fixture-execution-plane' <<<"$binding"
  rg -q 'name: fixture-broker-kubernetes' <<<"$binding"
  if rg -q 'name: fixture-sandbox' <<<"$binding"; then
    echo 'Sandbox account unexpectedly receives TokenReview permissions' >&2
    exit 1
  fi
  if [[ "$mode" == azure_broker ]]; then
    rg -q 'name: fixture-broker-azure' <<<"$binding"
  elif rg -q 'name: fixture-broker-azure' <<<"$binding"; then
    echo 'Disabled Azure broker unexpectedly receives TokenReview permissions' >&2
    exit 1
  fi
done

for azure in false true; do
  for transport in mesh plaintext tls; do
    args=(--set "networkPolicy.enabled=true,accessBroker.networkPolicy.provider=cilium,accessBroker.azure.enabled=$azure,accessBroker.transport.mode=$transport")
    if [[ "$transport" == tls ]]; then
      args+=(--set accessBroker.tlsSecret=server-tls,accessBroker.feedTLSSecret=feed-tls,accessBroker.caSecret=trust)
    fi
    helm template fixture "$chart" -f "$values" -f examples/broker.yaml "${args[@]}" | validate_documents
  done
done

github="$(helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml)"
rg -q -- '--mode=github' <<<"$github"
rg -q -- '--github-broker-service-account=default/fixture-broker-github' <<<"$github"
rg -q '"githubEndpoint":"https://fixture-broker-github.default.svc.cluster.local"' <<<"$github"
rg -q 'name: fixture-github-broker' <<<"$github"
printf '%s\n' "$github" | validate_documents
for origin in https://gateway.example.test https://Gateway.Example.Test:443/; do
  policy="$(helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set-string "gatewayURL=$origin" -s templates/network-policy.yaml)"
  test "$(rg -c 'matchName: "gateway.example.test"' <<<"$policy")" = 2
  rg -Fq 'serverNames: ["gateway.example.test"]' <<<"$policy"
  if rg -Fq 'api.cody.so' <<<"$policy"; then
    echo "Unexpected default gateway in a custom installation" >&2
    exit 1
  fi
done
for origin in 'https://*.example.test' 'https://api.github.com' 'https://user@example.test' 'http://example.test' 'https://example.test:9999' 'https://127.0.0.1' 'https://example.test/path'; do
  if helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set-string "gatewayURL=$origin" >/dev/null 2>&1; then
    echo "Unexpected gateway accepted by Cilium policy: $origin" >&2
    exit 1
  fi
done
for invalid in 'networkPolicy.toolDomains[0]=github.com' 'networkPolicy.toolDomains[0]=api.github.com' 'accessBroker.enabled=false' 'accessBroker.github.upstreamHosts={}' ; do
  if helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set "$invalid" >/dev/null 2>&1; then
    echo "Invalid GitHub configuration rendered: $invalid" >&2
    exit 1
  fi
done
fixture_hosts="$(helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set 'accessBroker.github.upstreamHosts={forge.fixture,api.forge.fixture}')"
rg -q 'matchName: "forge.fixture"' <<<"$fixture_hosts"
if helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set 'accessBroker.github.upstreamHosts={forge.fixture,api.forge.fixture}' --set 'networkPolicy.toolDomains[0]=forge.fixture' >/dev/null 2>&1; then
  echo 'Connector-host bypass unexpectedly rendered' >&2
  exit 1
fi

if helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set 'accessBroker.github.upstreamHosts={Forge.Fixture,API.Forge.Fixture}' --set 'networkPolicy.toolDomains[0]=forge.fixture' >/dev/null 2>&1; then
  echo 'Case-equivalent connector-host bypass unexpectedly rendered' >&2
  exit 1
fi

broker_policy="$(awk 'BEGIN { RS="---" } /name: fixture-github-broker/ { print }' <<<"$github")"
for domain in codeload.github.com '*.githubusercontent.com' '*.blob.core.windows.net'; do
  test "$(rg -c -F "\"$domain\"" <<<"$broker_policy")" = 3
done
rg -q -F 'matchName: "codeload.github.com"' <<<"$broker_policy"
rg -q -F 'matchPattern: "*.githubusercontent.com"' <<<"$broker_policy"
rg -q -F 'matchPattern: "*.blob.core.windows.net"' <<<"$broker_policy"
sandbox_policy="$(awk 'BEGIN { RS="---" } /name: fixture-sandbox-egress/ { print }' <<<"$github")"
if rg -q 'codeload.github.com|githubusercontent.com|blob.core.windows.net' <<<"$sandbox_policy"; then
  echo 'Managed download domain unexpectedly granted sandbox egress' >&2
  exit 1
fi
if rg -q -- '--github-download-hosts=' <<<"$github"; then
  echo 'Removed download configuration flag rendered' >&2
  exit 1
fi
for setting in 'accessBroker.github.downloadHosts=["blob.example.com"]' 'accessBroker.github.downloadHosts=[]'; do
  if helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set-json "$setting" >/dev/null 2>&1; then
    echo 'Removed download host configuration accepted' >&2
    exit 1
  fi
done
for domain in codeload.github.com objects.githubusercontent.com OBJECTS.GITHUBUSERCONTENT.COM productionresultssa19.blob.core.windows.net productionresultssa98.blob.core.windows.net '*.githubusercontent.com' '*.github.com'; do
  for provider in cilium external; do
    if helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set "networkPolicy.toolDomains[0]=$domain" --set "accessBroker.networkPolicy.provider=$provider,accessBroker.networkPolicy.externalEnforcementConfigured=true" >/dev/null 2>&1; then
      echo "Sandbox bypass of managed download domain rendered: $domain" >&2
      exit 1
    fi
  done
done
external_downloads="$(helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set 'accessBroker.networkPolicy.provider=external,accessBroker.networkPolicy.externalEnforcementConfigured=true,networkPolicy.enabled=false')"
if rg -q 'kind: CiliumNetworkPolicy' <<<"$external_downloads"; then
  echo 'External enforcement mode unexpectedly emits Cilium policies' >&2
  exit 1
fi
rg -q -F "!('actions' in self) || self.actions == 'read'" charts/cody-execution/crds/accessprofiles.yaml
rg -q -F "self.all(k, k in ['contents', 'pull_requests', 'actions', 'checks'])" charts/cody-execution/crds/accessprofiles.yaml
rg -q -F "!('checks' in self) || self.checks == 'read'" charts/cody-execution/crds/accessprofiles.yaml

unenforced="$(helm template fixture "$chart" -f "$values" -f examples/github-broker.yaml --set 'accessBroker.networkPolicy.provider=none,networkPolicy.enabled=false,accessBroker.networkPolicy.externalEnforcementConfigured=false')"
if rg -q 'kind: CiliumNetworkPolicy' <<<"$unenforced"; then
  echo 'Network enforcement opt-out rendered a Cilium policy' >&2
  exit 1
fi
rg -q 'name: fixture-broker-github' <<<"$unenforced"
rg -q 'maxLength: 65536' "$chart/crds/agents.yaml"

packages="$(helm template fixture "$chart" -f "$values" -f examples/packages-broker.yaml --include-crds)"
rg -q -- '--mode=packages' <<<"$packages"
rg -q -- '--package-registry-broker-service-account=default/fixture-broker-packages' <<<"$packages"
rg -q '"packageRegistryEndpoint":"https://fixture-broker-packages.default.svc.cluster.local"' <<<"$packages"
rg -q 'name: fixture-packages-broker' <<<"$packages"
printf '%s\n' "$packages" | validate_documents
package_policy="$(awk 'BEGIN { RS="---" } /name: fixture-packages-broker/ { print }' <<<"$packages")"
rg -q 'matchName: "npm.pkg.github.com"' <<<"$package_policy"
package_sandbox="$(awk 'BEGIN { RS="---" } /name: fixture-sandbox-egress/ { print }' <<<"$packages")"
if rg -q 'npm.pkg.github.com|registry.npmjs.org' <<<"$package_sandbox"; then
  echo 'Sandbox policy directly allows package registries' >&2
  exit 1
fi
for invalid in 'accessBroker.enabled=false' 'accessBroker.packages.upstreamHosts={}' 'networkPolicy.toolDomains[0]=npm.pkg.github.com' 'networkPolicy.toolDomains[0]=NPM.PKG.GITHUB.COM'; do
  if helm template fixture "$chart" -f "$values" -f examples/packages-broker.yaml --set "$invalid" >/dev/null 2>&1; then
    echo "Invalid package broker configuration rendered: $invalid" >&2
    exit 1
  fi
done
mixed_packages="$(helm template fixture "$chart" -f "$values" -f examples/packages-broker.yaml -f examples/github-broker.yaml --set accessBroker.azure.enabled=true,accessBroker.issuerRef.name=issuer,accessBroker.tlsSecret=,accessBroker.feedTLSSecret=,accessBroker.caSecret=ca)"
rg -q 'fixture-broker-packages.default.svc.cluster.local' <<<"$mixed_packages"
printf '%s\n' "$mixed_packages" | validate_documents

rg -q 'matchName: "pkg-npm.githubusercontent.com"' <<<"$package_policy"
if rg -q 'pkg-npm.githubusercontent.com' <<<"$package_sandbox"; then
  echo 'Sandbox policy directly allows package CDN' >&2
  exit 1
fi
if helm template fixture "$chart" -f "$values" -f examples/packages-broker.yaml --set networkPolicy.toolDomains[0]=pkg-npm.githubusercontent.com >/dev/null 2>&1; then
  echo 'Package CDN bypass unexpectedly allowed' >&2
  exit 1
fi
if rg -q matchPattern <<<"$package_policy"; then
  echo 'Exact package host policy rendered wildcard rule' >&2
  exit 1
fi
tools="$(helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --include-crds)"
rg -q -- '--mode=tools' <<<"$tools"
rg -q -- '--tools-broker-service-account=default/fixture-broker-tools' <<<"$tools"
rg -q '"toolsEndpoint":"https://fixture-broker-tools.default.svc.cluster.local"' <<<"$tools"
rg -q 'sessionAffinity: ClientIP' <<<"$tools"
printf '%s\n' "$tools" | validate_documents
tools_policy="$(awk 'BEGIN { RS="---" } /name: fixture-tools-broker/ { print }' <<<"$tools")"
rg -q 'mcp.datadoghq.eu' <<<"$tools_policy"
rg -q 'port: "8080"' <<<"$tools_policy"
rg -q 'k8s:io.kubernetes.pod.namespace: "tools"' <<<"$tools_policy"
tools_deployment="$(awk 'BEGIN { RS="---" } /kind: Deployment/ && /name: fixture-broker-tools/ { print }' <<<"$tools")"
rg -q -- '--transport-mode=tls' <<<"$tools_deployment"
if rg -q 'datadog-mcp-headers|headersSecretRef' <<<"$tools_deployment"; then
  echo 'Toolbox upstream credentials must not be mounted in broker' >&2
  exit 1
fi
for invalid in 'accessBroker.enabled=false' 'accessBroker.tools.externalEndpoints={},accessBroker.tools.internalEndpoints={}' 'networkPolicy.toolDomains[0]=mcp.datadoghq.eu' 'networkPolicy.toolDomains[0]=CODY-TOOLS.TOOLS.SVC.CLUSTER.LOCAL' 'accessBroker.tools.internalEndpoints[0].port=0'; do
  if helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set "$invalid" >/dev/null 2>&1; then
    echo "Invalid tools broker configuration rendered: $invalid" >&2
    exit 1
  fi
done
tools_role="$(awk 'BEGIN { RS="---" } /kind: Role/ && /name: fixture-broker-tools-pods/ { print }' <<<"$tools")"
rg -q 'resources: \[pods, serviceaccounts\]' <<<"$tools_role"
if rg -q 'resources:.*secrets|verbs:.*\*' <<<"$tools_role"; then
  echo 'Tools broker must not have Secret-read or wildcard RBAC' >&2
  exit 1
fi
tools_service="$(awk 'BEGIN { RS="---" } /kind: Service[[:space:]]/ && /name: fixture-broker-tools/ { print }' <<<"$tools")"
rg -q 'sessionAffinity: ClientIP' <<<"$tools_service"

for invalid in 'accessBroker.networkPolicy.provider=none,networkPolicy.enabled=false' 'accessBroker.networkPolicy.provider=none,accessBroker.networkPolicy.externalEnforcementConfigured=true' 'accessBroker.networkPolicy.provider=external,accessBroker.networkPolicy.externalEnforcementConfigured=false' 'accessBroker.networkPolicy.provider=cilium,networkPolicy.enabled=false'; do
  if helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set "$invalid" >/dev/null 2>&1; then
    echo "Tools broker rendered without acknowledged network isolation: $invalid" >&2
    exit 1
  fi
done
tools_external="$(helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set 'networkPolicy.enabled=false,accessBroker.networkPolicy.provider=external,accessBroker.networkPolicy.externalEnforcementConfigured=true')"
rg -q -- '--mode=tools' <<<"$tools_external"
if rg -q 'kind: CiliumNetworkPolicy' <<<"$tools_external"; then
  echo 'External tools enforcement rendered Cilium policies' >&2
  exit 1
fi

rg -q 'cpu: 100m' <<<"$tools_deployment"
rg -q 'memory: 512Mi' <<<"$tools_deployment"
for key in requests.cpu requests.memory limits.cpu limits.memory; do
  if helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set "accessBroker.tools.resources.$key=null" >/dev/null 2>&1; then
    echo "Tools broker rendered without resource bound: $key" >&2
    exit 1
  fi
done
if helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set-json 'accessBroker.tools.resources={}' >/dev/null 2>&1; then
  echo 'Tools broker rendered with empty resources' >&2
  exit 1
fi

if helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set 'networkPolicy.toolDomains[0]=MCP.DATADOGHQ.EU.' >/dev/null 2>&1; then
  echo 'Trailing-dot toolbox host bypass unexpectedly allowed' >&2
  exit 1
fi

rg -q -- '--tools-max-scopes=128' <<<"$tools_deployment"
rg -q -- '--tools-max-scopes-per-lease=64' <<<"$tools_deployment"
for invalid in 'accessBroker.tools.maxScopes=0' 'accessBroker.tools.maxScopesPerLease=0' 'accessBroker.tools.maxScopes=4,accessBroker.tools.maxScopesPerLease=5'; do
  if helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set "$invalid" >/dev/null 2>&1; then
    echo "Invalid tools capacity rendered: $invalid" >&2
    exit 1
  fi
done
tools_capacity="$(helm template fixture "$chart" -f "$values" -f examples/tools-broker.yaml --set 'accessBroker.tools.maxScopes=20,accessBroker.tools.maxScopesPerLease=5')"
rg -q -- '--tools-max-scopes=20' <<<"$tools_capacity"
rg -q -- '--tools-max-scopes-per-lease=5' <<<"$tools_capacity"

assert_sandbox_argument() {
  local manifest="$1" flag="$2" expected="$3" actual
  actual="$(awk -v flag="$flag" '$0 ~ " - " flag "$" { getline; sub(/^[[:space:]]*- /, ""); print }' <<<"$manifest")"
  if [[ "$actual" != "$expected" ]]; then
    echo "Unexpected value for $flag: $actual (expected $expected)" >&2
    exit 1
  fi
}
assert_sandbox_argument "$rendered" --sandbox-node-selector '"{}"'
assert_sandbox_argument "$rendered" --sandbox-tolerations '"[]"'
assert_sandbox_argument "$rendered" --sandbox-storage ''
assert_sandbox_argument "$rendered" --sandbox-idle-timeout '"1h"'
placement="$(helm template fixture "$chart" -f "$values" --set-json 'sandbox.nodeSelector={"pool":"reviews"}' --set-json 'sandbox.tolerations=[{"key":"reviews","operator":"Exists","effect":"NoSchedule"}]' --set-json 'sandbox.storage={"type":"persistent","size":"10Gi","className":"fast"}')"
assert_sandbox_argument "$placement" --sandbox-node-selector '"{\"pool\":\"reviews\"}"'
assert_sandbox_argument "$placement" --sandbox-tolerations '"[{\"effect\":\"NoSchedule\",\"key\":\"reviews\",\"operator\":\"Exists\"}]"'
assert_sandbox_argument "$placement" --sandbox-storage '"{\"className\":\"fast\",\"size\":\"10Gi\",\"type\":\"persistent\"}"'
assert_refused() {
  local expected="$1" output
  shift
  if output="$(helm template fixture "$chart" -f "$values" "$@" 2>&1)"; then
    echo "Expected a refusal: $*" >&2
    exit 1
  fi
  if ! rg -qF -- "$expected" <<<"$output"; then
    printf 'Expected "%s", got: %s\n' "$expected" "$output" >&2
    exit 1
  fi
}
assert_refused 'sandbox.workspaceSize was removed; set sandbox.storage.size' --set sandbox.workspaceSize=10Gi
assert_refused 'sandbox.storageClass was removed; set sandbox.storage.className' --set sandbox.storageClass=fast
assert_refused 'sandbox.resources accepts cpu and memory only; set sandbox.storage.size' --set 'sandbox.resources.requests.ephemeral-storage=3Gi'
assert_refused 'sandbox.resources accepts cpu and memory only; set sandbox.storage.size' --set 'sandbox.resources.limits.ephemeral-storage=3Gi'
assert_refused 'sandbox.storage.className applies to persistent storage only' --set sandbox.storage.type=temporary,sandbox.storage.className=fast
assert_refused "missing property 'type'" --set sandbox.storage.size=20Gi
assert_refused "missing property 'type'" --set sandbox.storage.className=fast
assert_refused "additional properties 'sise' not allowed" --set sandbox.storage.type=temporary,sandbox.storage.sise=20Gi
assert_refused 'scheduling.active_turns was renamed to scheduling.activeTurns' --set scheduling.active_turns=1
assert_refused 'scheduling.admission_window was renamed to scheduling.admissionWindow' --set scheduling.admission_window=1
assert_refused 'scheduling.idle_sandboxes was renamed to scheduling.idleSandboxes' --set scheduling.idle_sandboxes=1
assert_refused 'scheduling.default_source_active_limit was renamed to scheduling.defaultSourceActiveLimit' --set scheduling.default_source_active_limit=1
assert_refused 'scheduling.default_lane_active_limit was renamed to scheduling.defaultLaneActiveLimit' --set scheduling.default_lane_active_limit=1
assert_refused 'scheduling.source_overrides was renamed to scheduling.sourceOverrides' --set-json 'scheduling.source_overrides=[]'
assert_refused 'scheduling.lane_overrides was renamed to scheduling.laneOverrides' --set-json 'scheduling.lane_overrides=[]'
if missing="$(sed '/^  activeTurns:/d' "$values" | helm template fixture "$chart" -f - 2>&1)"; then
  echo 'Scheduling accepted values without activeTurns' >&2
  exit 1
fi
rg -qF 'scheduling.activeTurns is required' <<<"$missing"
helm template fixture "$chart" -f "$values" --set scheduling.idleSandboxes=0 | rg -qF 'idleSandboxes\":0'
rg -U -q 'resources: \[agents/status\]\n\s+verbs: \[update, patch\]' <<<"$rendered"
for invalid in 'sandbox.nodeSelector={"pool":2}' 'sandbox.tolerations={}' 'sandbox.tolerations=[{"operator":"Invalid"}]'; do
  if helm template fixture "$chart" -f "$values" --set-json "$invalid" >/dev/null 2>&1; then
    echo "Invalid placement unexpectedly rendered: $invalid" >&2
    exit 1
  fi
done
if rg -q -- '--sandbox-classes' <<<"$rendered"; then
  echo 'Sandbox classes flag rendered without classes' >&2
  exit 1
fi
classes="$(helm template fixture "$chart" -f "$values" --set-json 'sandbox.classes={"device":{"extendedResources":{"example.com/dev":1},"supplementalGroups":[993],"nodeSelector":{"dedicated":"dev"},"tolerations":[{"key":"dedicated","operator":"Equal","value":"dev","effect":"NoSchedule"}]}}')"
assert_sandbox_argument "$classes" --sandbox-classes '"{\"device\":{\"extendedResources\":{\"example.com/dev\":1},\"nodeSelector\":{\"dedicated\":\"dev\"},\"supplementalGroups\":[993],\"tolerations\":[{\"effect\":\"NoSchedule\",\"key\":\"dedicated\",\"operator\":\"Equal\",\"value\":\"dev\"}]}}"'
for invalid in 'sandbox.classes={"Device":{}}' 'sandbox.classes={"device":{"seccompProfile":"Unconfined"}}' 'sandbox.classes={"device":{"extendedResources":{"dev":1}}}' 'sandbox.classes={"device":{"extendedResources":{"example.com/dev":0}}}' 'sandbox.classes={"device":{"supplementalGroups":[0]}}' 'sandbox.classes={"device":{"tolerations":[{"operator":"Invalid"}]}}'; do
  if helm template fixture "$chart" -f "$values" --set-json "$invalid" >/dev/null 2>&1; then
    echo "Invalid sandbox class unexpectedly rendered: $invalid" >&2
    exit 1
  fi
done
crds="$(helm show crds "$chart")"
rg -Fq "self.channels == ['code:*']" <<<"$crds"
rg -Fq 'required: [notifyChannel]' <<<"$crds"
rg -q '^                        notifyChannel:$' <<<"$crds"
rg -q "class: \{type: string, minLength: 1, maxLength: 63" <<<"$crds"
rg -q '^                sandboxClasses:$' <<<"$crds"
rg -q -F 'enum: [none, minimal, low, medium, high, xhigh, persistent]' <<<"$crds"
rg -q -F 'enum: [low, medium, high, max]' <<<"$crds"

helm show crds "$chart" | awk '
  /^kind: CustomResourceDefinition$/ { workflow=0; inSpec=0; schedule=0; reporting=0 }
  /^  name: workflows.execution.cody.so$/ { workflow=1 }
  workflow && /^            spec:$/ { inSpec=1 }
  /^            status:$/ { inSpec=0 }
  inSpec && /^                [a-zA-Z]+:$/ { schedule=($1=="schedule:") }
  schedule && /^                    [a-zA-Z]+:$/ { reporting=($1=="reporting:") }
  reporting && /^                        progress:$/ { getline; if ($0=="                          type: boolean") found++ }
  END { exit found!=1 }
'

helm show crds "$chart" | awk '
  /^kind: CustomResourceDefinition$/ { workflow=0; inSpec=0; github=0; reporting=0 }
  /^  name: workflows.execution.cody.so$/ { workflow=1 }
  workflow && /^            spec:$/ { inSpec=1 }
  /^            status:$/ { inSpec=0 }
  inSpec && /^                [a-zA-Z]+:$/ { github=($1=="github:") }
  github && /^                    [a-zA-Z]+:$/ { reporting=($1=="reporting:") }
  reporting && /^                        parallelFollowUp:$/ { getline; getline; if ($0=="                          type: boolean") found++ }
  END { exit found!=1 }
'

helm show crds "$chart" | awk '
  /^kind: CustomResourceDefinition$/ { workflow=0; inSpec=0; github=0; policy=0 }
  /^  name: workflows.execution.cody.so$/ { workflow=1 }
  workflow && /^            spec:$/ { inSpec=1 }
  /^            status:$/ { inSpec=0 }
  inSpec && /^                [a-zA-Z]+:$/ { github=($1=="github:") }
  github && /^                    [a-zA-Z]+:$/ { policy=($1=="policy:") }
  policy && /^                        skipIfNoRulesMatch:$/ { getline; getline; if ($0=="                          type: boolean") found++ }
  END { exit found!=1 }
'
