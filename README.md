# Cody execution Helm charts

This is the canonical public chart source for Cody's customer execution plane. Cody hosts coordination and inference; customers install execution in their own Kubernetes cluster. No Cody laptop CLI, Apple account, package repository or GitHub Actions is needed.

Chart defaults pin execution build `0.7.7-dev.48986576889.1`, runtime release `0.6.0`, and delivery protocol 7. The control plane must already use protocol 7. See [UPGRADE.md](UPGRADE.md) for the breaking protocol change, CRD updates, and supported upgrade requirements.

## First installation checklist

[Read the quickstart](https://cody.so/docs/quickstart) and [check prerequisites](https://cody.so/docs/prerequisites) before registering. The examples cover [chart 0.6.19](cody-execution-0.6.19.tgz) and [chart 0.6.26](cody-execution-0.6.26.tgz). Install the version assigned by the portal. The source Chart.yaml version may differ from the published package.

- Reserve a fresh namespace, release name and explicit context. Coordinate cluster-wide CRDs. Allow release management, Secrets, RBAC, service accounts, workloads, services, Jobs, Cody objects and PVC inventory. Storage must provision the receipt claim (1 GiB) and sandbox workspaces (1 GiB each).
- Allow Kubernetes API access, DNS, outbound gateway HTTPS, registry pulls from ghcr.io and chart access via raw.githubusercontent.com. Check quota for the controller, hook and sandbox. Sandbox requests default to 100m CPU, 256 MiB memory and 1 GiB ephemeral storage. Review actual limits and scheduling settings with the platform owner.
- The initial test requires approval and available inference credits. For PR reviews also prepare the [GitHub broker](#github-broker) before installing. Supply the broker overlay after the private values. For an internal CA include the trust Secret name in `accessBroker.caSecret`. The broker certificate must cover the GitHub Service DNS name as well as the Kubernetes broker.
- After a successful test, adapt [the first reviewer](examples/first-review.yaml). Copy the runtime digest, model and endpoint from the installed onboarding Agent. Choose one authorized repository and a check name. Keep the check optional in branch protection. Confirm the default connector, broker TLS, source permissions and network enforcement. Reconcile both resources through GitOps in the installation namespace. Open a non-draft test PR and confirm the check on its current head.

Run `mise run test:first-review` to check the archive digest, render the broker and compare the sample resources against the packaged OpenAPI schemas. This local check excludes CEL evaluation, admission, network enforcement and real GitHub delivery.

## Independent chart releases

After source changes merge to main and Verify succeeds, Publish chart packages
an immutable patch version above the highest stable version in `index.yaml`.
A larger explicit version in Chart.yaml takes precedence over the automatic patch bump.
The publication commit changes only the new archive and index entry, so it does
not trigger another publication. Re-running the same verified source never repackages it; publication metadata can be completed on retry. Chart source in `charts/` keeps its baseline
version; the published archive receives its own version during packaging.
Chart publication preserves the existing image defaults. The publisher builds no images. Downstream GitOps policies determine when installations adopt a new chart.

Publication uses `CODY_RELEASE_APP_ID` and `CODY_RELEASE_APP_PRIVATE_KEY` with Contents write
and Actions read permissions on this repository. Verification and publication use the private runner.

## Install

Use an existing Linux amd64/arm64 Kubernetes cluster with persistent storage, Helm 4.3.1 and kubectl 1.37.2. In [Cody](https://app.cody.so), create an organization and installation, request inference approval and authorize/download that installation's private values. Keep the downloaded file private; it contains a long-lived installation key. Helm retains inline values in its release records.

```sh
helm repo add cody https://raw.githubusercontent.com/codyfactory/helm-charts/main
helm repo update
chmod 600 ./cody-values.yaml

# Replace these with the exact portal registration and chosen cluster.
export CODY_KUBECONFIG=/ABSOLUTE/PATH/TO/kubeconfig
export CODY_KUBE_CONTEXT=YOUR_CONTEXT
export CODY_NAMESPACE=YOUR_REGISTERED_NAMESPACE
export CODY_HELM_RELEASE=YOUR_REGISTERED_RELEASE
export CODY_CHART_VERSION=YOUR_PORTAL_CHART_VERSION

helm install "$CODY_HELM_RELEASE" cody/cody-execution \
  --version "$CODY_CHART_VERSION" \
  --kubeconfig "$CODY_KUBECONFIG" --kube-context "$CODY_KUBE_CONTEXT" \
  --namespace "$CODY_NAMESPACE" --create-namespace \
  --values ./cody-values.yaml --timeout 5m

kubectl --kubeconfig "$CODY_KUBECONFIG" --context "$CODY_KUBE_CONTEXT" \
  --namespace "$CODY_NAMESPACE" rollout status \
  "statefulset/${CODY_HELM_RELEASE}-execution-plane" --timeout=300s
```

**Fresh install omits `--wait` and `--atomic`.** Receipt initialization is a post-install hook; waiting for the uninitialized controller first would block that hook. The hook itself waits for completion. Return to the portal for actual readiness and the native first test. Inference requires separate Cody operator approval.

The namespace must have no retained PVCs when fresh initialization is requested. Helm needs permission to list PVCs and read Secrets; failed inventory is a refusal. A failed release is not a fresh namespace. Never delete/reinitialize receipt or Sandbox volumes to retry. Inspect Helm/Kubernetes status and diagnose explicitly.

## Credentials and ownership

- `installationToken` creates a Helm-owned `<release>-installation-token` Secret. Use **either** that inline value **or** `installationTokenSecret`, never both.
- An empty `runtimeTokenSecret` generates a local runtime/Attach key once in `<release>-runtime-auth`. Upgrades use Helm's live `lookup` and require that exact release-owned Secret and valid token. A missing or foreign Secret is an error, never a key-rotation fallback.
- For customer secret managers/GitOps, use `installationTokenSecret` and `runtimeTokenSecret`; see [existing-Secret values](examples/existing-secrets.yaml). Do not put plaintext in Git. Both Secrets need a `token` key. External runtime keys must be stable and shared by the execution plane and runtime.
- Offline `helm template` cannot reuse generated live runtime-token bytes. GitOps/offline rendering therefore requires external Secrets and already initialized storage (`receipts.initializeOnInstall: false`). Initial storage administration remains explicit.
- `onboarding.enabled` optionally creates Helm-owned `cody-onboarding-codex` Agent and `cody-onboarding` Workflow. They bind only `operator/onboarding/<installation>`. Normal Helm upgrades apply the customer's chosen values to them. Do not independently adopt same-named resources.
- Chart installation does not call a model, provision a cluster or grant inference approval.

See [UPGRADE.md](UPGRADE.md) for rotation, CRDs and preservation rules.

## Slack workspace default and channel overrides

This configuration requires the hosted and execution controllers implementing
workspace default/override routing. Upgrading CRD descriptions or applying these
examples with older controller binaries alone does not enable the routing change.
Deploy both updated controllers before combining a default and channel overrides.
The feature uses existing configuration and protocol fields. Apply the updated
Workflow CRD before the controllers: its status adds `slackSelectorHash` to retain
declaration provenance across restarts and Agent-only edits. No new Slack scopes,
native/customer image rebuild or receipt/session reset is required.

Use [slack-workspace-default.yaml](examples/slack-workspace-default.yaml) to route
otherwise-unmatched authorized channels to a local Agent. Add optional
[slack-channel-override.yaml](examples/slack-channel-override.yaml) Workflows for
specific channels. Each referenced Agent must exist in that installation's
namespace; keep image, harness, skills and AccessProfile configuration on the Agent.

The default and overrides may live in different execution installations under
the same Cody organization. For example, apply the default to UAE non-prod and
an exact channel override to North EU non-prod. Both sources must resolve the
same Slack workspace; omit `connectorRef` for the organization's default Slack
connection, or set the named connection explicitly. Agent names may be identical
across installations because each installation resolves its own local Agent.

For a new conversation the hosted control plane chooses the exact channel's
installation before the workspace default. Inside that installation, exact local
routes likewise precede its default. Declare only one default per workspace and
one exact override per channel; duplicate declarations at the winning specificity
are conflicts. A missing or unavailable winning Agent does not execute the default.

An existing thread keeps its installation owner. Each new command selects its
Agent from that installation's current routes, so a local route edit may change
the Agent and sandbox; native history is not transferred. A channel override in
another installation affects new conversations. Already admitted commands keep
their frozen configuration. Queueing and cron-session follow-ups retain their
existing behavior.

`channels: ["*"]` is a routing default, not a channel permission grant or DM
configuration. Under explicit source policy, only individually granted channels
or an existing workspace grant may execute. Source authorization and Slack app
access still apply to each mention. Helm does not create these customer Workflows
or grant sources automatically.

### Slack Code Channels

Use [one Workflow](examples/slack-code-channels.yaml) with `channels: ["code:*"]`
for manually created Code Channels in the resolved workspace. The selector must
stand alone. Keep ordinary channel IDs and the `*` default in separate Workflows.
Use a concrete channel ID for scheduled reports.

Upgrade both planes and [apply the CRD](UPGRADE.md) before using this selector.
Enable Code Channels in the Slack app, reauthorize its channel metadata scopes
and make sure the referenced Agent exists. Select the app when creating a
Code Channel, then mention it in each instruction. Top-level messages and
threaded mentions share the same retained session. Source grants still apply.

The first registration enables channel discovery for this workspace. Removing
the Workflow stops new Code Channel work. Discovery continues so those mentions
cannot reach an ordinary route.

To opt in to Slack question cards, enable Slack Interactivity on the
app and point its Request URL at the same `/slack/events` endpoint. Upgrade
the control plane, execution runner and Workflow CRD before setting
`spec.source.questionCards` on a `code:*` Workflow.

```yaml
source:
  provider: slack
  channels: ["code:*"]
  questionCards:
    renderer: buttons
    notifyChannel: true
```

Set `renderer: buttons` for standard Block Kit buttons. A single choice
submits immediately. For several questions, select a radio button for
each and press **Submit**. Omit `renderer` or set it to `native` to use
Slack's question block. Both accept tagged replies in the question thread.

Set `notifyChannel` to `false` for cards without a channel mention. Only
blocking questions can notify the channel. Omit `questionCards` to keep
text questions and tagged thread replies. A question without a set of
choices uses a tagged thread reply.

With a control plane, execution runner and sandbox runtime that support turn
controls, set `spec.source.turnControls: true` on a Codex Workflow using only
`channels: ["code:*"]`. This enables shared work history, answer receipts,
live steering and queue management for new turns. It is off by default and
independent of the question renderer. Use the app's existing Interactivity
endpoint for Code Channel commands as well. Upgrade the Workflow CRD before
enabling this option.

## Optional session access

By default anyone who can use a channel can prompt Cody. To restrict a
single Cody, use a group key from **Settings → Session access → Groups**
in that Agent's manifest.

```yaml
spec:
  sessionAccess:
    groupRef: "production-operators"
```

Omit `sessionAccess` to restore channel access. The permanent group key
accepts 1–63 lowercase letters or digits with internal hyphens. A missing
or empty group blocks human prompts. Automatic triggers still run. This
setting leaves Slack and GitHub visibility and workload `accessProfileRef`
permissions unchanged. Restrict who can edit the Agent.

Follow the [upgrade steps](UPGRADE.md#optional-session-access) before
enabling it. Verify the reported Agent and group in **Codys**.

## Codex reasoning effort

Use `spec.codex.reasoningEffort: persistent` for an Agent whose execution
plane, runtime image and inference model support Codex Persistent mode.
Upgrade the Agent CRD and those components before selecting it. An empty
`codex: {}` still selects `high`. Workspace retention is configured separately.

## Agent assets and controller access

Authentication is selected on each Agent skill/reference entry. Omit `auth` for
anonymous access, or select exactly one of `public: {}`, `secretRef: {name: ...}`,
`githubApp: {}` (or an explicit `connectorRef`), and `acrWorkloadIdentity: {}`.
GitHub App access requires the hosted tenant connector; it is separate from an
Agent's runtime/tool credentials. There are no global `sandbox.assetGitSecret`,
`sandbox.assetPullSecret` or source-to-Agent Helm mappings.

A referenced Secret must be in the Agent's namespace. Git Secrets contain
`config.json` with a `hosts` map: HTTPS uses `username`/`password`; SSH uses
`username`/`privateKey`/verified `knownHosts`. OCI Secrets use type
`kubernetes.io/dockerconfigjson` and key `.dockerconfigjson`. Supply real values
through your secret manager. The execution controller reads these Secrets; they
are not mounted into Agent or asset-init containers. Agent-write RBAC must be
restricted to people permitted to use the referenced credentials/connectors.

For ACR federation, configure both `assetAccess.azure.tenantID` and
`assetAccess.azure.clientID` and provision the matching Azure federated identity
for this namespace's `<release>-execution-plane` service account. Its audience
is `api://AzureADTokenExchange`; grant the identity the required repository pull
access. The chart projects the federation token only into the controller.
Missing/incomplete identity configuration fails; there is no anonymous fallback.

Asset versions prepare in the background; admission uses a complete ready
selection and checks current authorization. Agent status reports preparation
state. The separate `assetValidation.size` emptyDir defaults to `2Gi`; it does
not share receipt storage. `sandbox.storageClass` selects storage for newly
created Sandbox PVCs; an empty value uses the cluster's default StorageClass.

`sandbox.classes` defines named Sandbox pod shapes, keyed by class name:
`extendedResources`, `supplementalGroups`, `nodeSelector` and `tolerations`.
An AccessProfile grants classes with `spec.sandboxClasses`, and an Agent
requests one with `spec.sandbox.class` (this needs `accessProfileRef` and the
access broker). The chart renders `--sandbox-classes` only when classes are
set. The execution image must support that flag.

## Local verification

```sh
mise install
mise exec -- helm lint --strict charts/cody-execution --values examples/lint-values.yaml
mise exec -- bash tests/templates.sh
```

The example digests and token are synthetic lint fixtures. Real controller/native/storage acceptance runs in the core Cody repo against the exact checksum-verified package exported from this source. Source editing happens here; core stores only a test package, not an editable second chart.

## Manual publication

No Actions or Pages deployment is required. Authenticate Git through your usual GitHub credentials. Never overwrite any published version, tag or package. Select published execution, general and SRE images from the same [core image release](https://github.com/codyfactory/cody/blob/main/docs/image-releases.md) and verify anonymous amd64 and arm64 pulls.

Set a **new unused version** in `charts/cody-execution/Chart.yaml`. Pin `values.yaml`'s `image` and `onboarding.image` to the real public execution and general-runtime digests. Validate with actual production values (never commit private values). Then:

```sh
export CODY_CHART_VERSION=0.6.0
export CODY_CORE_COMMIT=EXACT_40_CHARACTER_CORE_COMMIT
export CODY_SRE_IMAGE=ghcr.io/codyfactory/cody-runtime-sre@sha256:b584cc7d73c2d96d437e79be5011f360eceedac12dba73b200ff107d106057ef

test ! -e "cody-execution-${CODY_CHART_VERSION}.tgz"
git diff --check
mise exec -- helm lint --strict charts/cody-execution --values examples/lint-values.yaml
mise exec -- bash tests/templates.sh
mise exec -- helm package charts/cody-execution --destination .
mise exec -- helm repo index . \
  --url https://raw.githubusercontent.com/codyfactory/helm-charts/main \
  --merge index.yaml
shasum -a 256 "cody-execution-${CODY_CHART_VERSION}.tgz"

git add charts/cody-execution index.yaml "cody-execution-${CODY_CHART_VERSION}.tgz"
git commit -m "Publish Cody execution chart ${CODY_CHART_VERSION}"
git push origin HEAD
# Merge that publication PR before tagging its exact main commit.
```

After merge, checkout/pull main and create the immutable `cody-execution-<version>` tag on the publication commit. Preserve all old packages/index entries. Verify anonymous acquisition with an empty Helm repository config before adding the supported release descriptor to core. The descriptor records package URL, byte size, SHA256, core commit, image digests, protocol, chart/runtime versions and explicitly tested transitions. Do not infer runtime version from chart version. Activate a descriptor after its package and images are published.

Only chart sources, generic CRDs, packages/index and public docs belong here. No credentials, kubeconfigs, private values, company tooling or application source.

### Access broker

`accessBroker.enabled` deploys the portable Kubernetes proxy; `accessBroker.azure.enabled` independently opts into the Azure issuer and defaults to false. Use matching execution, runtime and chart revisions. On upgrades, apply the updated CRDs from `charts/cody-execution/crds/` before updating Agents or creating AccessProfiles; Helm does not upgrade existing CRDs from the chart’s `crds/` directory. The brokers default to two replicas per enabled component. Merge does not deploy or grant access.

`accessBroker.replicas` applies to every enabled broker and accepts 1 or more. With one replica, agents lose that broker's access while its Pod is replaced after a node loss or eviction.

`accessBroker.topologySpreadConstraints` controls placement for each broker; the chart adds the matching `labelSelector`. By default it prefers one replica per node but still schedules when only one node is available. To require separate nodes, replace the list:

```yaml
accessBroker:
  replicas: 2
  topologySpreadConstraints:
    - maxSkew: 1
      topologyKey: kubernetes.io/hostname
      whenUnsatisfiable: DoNotSchedule
      matchLabelKeys: [pod-template-hash]
```

With `DoNotSchedule`, replicas stay Pending when there are not enough eligible nodes. Set an empty list to leave placement to the cluster's scheduler defaults.

Each Agent may reference one namespaced `AccessProfile`. Platform administrators manage the profile, Agent reference and all selected-identity grants through GitOps. Cody resolves object UIDs internally; Helm no longer accepts `accessBroker.identities`. A profile and its selected ServiceAccount must be in the Agent's namespace. A ServiceAccount can receive resource RoleBindings in other namespaces without a cross-namespace profile reference.

```yaml
apiVersion: execution.cody.so/v1alpha1
kind: AccessProfile
metadata:
  name: sre-reader
  namespace: default
spec:
  kubernetes:
    serviceAccountRef:
      name: sre-reader
  # Optional; enable accessBroker.azure.enabled separately:
  # azure:
  #   tenantID: "<tenant-id>"
  #   clientID: "<client-id>"
  #   allowedResources: [https://management.core.windows.net/, https://management.azure.com]
```

Add `accessProfileRef: {name: sre-reader}` to the existing Agent's `spec`. Profile readiness reports whether configuration and the selected ServiceAccount resolve; it does not prove Azure federation or resource permissions. Access-affecting profile changes revoke frozen access according to the execution controller's observation/renewal behavior; metadata changes do not switch the identity of an active turn. Previously issued Azure tokens retain their provider expiry.

[`examples/access-profile.yaml`](examples/access-profile.yaml) includes the profile and explicit scoped RBAC for release `cody` in namespace `default`: selected ServiceAccount resource reads and a named Kubernetes broker impersonation grant. [`examples/access-profile-azure-rbac.yaml`](examples/access-profile-azure-rbac.yaml) adds the optional Azure issuer's named ServiceAccount TokenRequest grant. Change release/namespace names together before applying. Azure federation and Azure resource roles must be configured separately. The chart never generates selected-ServiceAccount impersonation, TokenRequest or workload resource grants. It supplies only the runtime's system permissions, including TokenReview, Pod observation, namespace-wide ServiceAccount metadata reads (`get` for the controller, `get`/`watch` for brokers), and controller profile reads/status updates. An Agent reference alone cannot grant additional Kubernetes permissions.

#### Transport

Choose a transport explicitly when opting out of application TLS:

```yaml
accessBroker:
  enabled: true
  transport:
    mode: mesh  # tls (default), mesh, or plaintext
  networkPolicy:
    provider: external
    externalEnforcementConfigured: true
```

`mesh` and `plaintext` serve HTTP without Cody certificate Secrets. Mesh mode is a declaration that the installation owner supplies proxy injection, mutual TLS and peer policy; the chart does not install or verify a mesh. Plaintext is an explicit opt-out from transport encryption, so credentials are exposed to any party able to intercept the network path. Authentication, Pod binding and lease fencing remain enabled in all modes. Missing TLS credentials never cause automatic downgrade.

For company-provided TLS:

```yaml
accessBroker:
  enabled: true
  transport:
    mode: tls
  tlsSecret: broker-server-tls
  feedTLSSecret: broker-feed-tls
  caSecret: broker-ca
```

Provide `tlsSecret` with `tls.crt`/`tls.key` valid for `<release>-broker-kubernetes.<namespace>.svc.cluster.local` and each enabled broker, including `<release>-broker-github.<namespace>.svc.cluster.local` for GitHub and `<release>-broker-azure.<namespace>.svc.cluster.local` for Azure. `feedTLSSecret` covers `<release>-broker-feed.<namespace>.svc.cluster.local`. The CA Secret contains `ca.crt` trusting both servers at these internal Service DNS names. Per-leg overrides are available under `accessBroker.transport.sandboxToBroker.mode` and `.brokerToFeed.mode`. Configure certificates only for TLS legs.

Alternatively, if cert-manager is already installed, set `accessBroker.issuerRef: {name: platform-internal, kind: ClusterIssuer}` instead of `tlsSecret` and `feedTLSSecret`. The chart creates Certificates for the enabled TLS legs. The issuer must support the internal Service DNS names. `issuerRef` requires `caSecret` and fails at render time when it is missing; the chart does not infer CA trust from an issuer. Do not configure managed and existing TLS Secrets together. Roll the corresponding broker/controller workloads after certificate renewal so the listeners load the new key pair.

#### Sandbox and network setup

The chart creates a dedicated `<release>-sandbox` ServiceAccount with automatic token mounting disabled and no RBAC grants. The controller projects a Pod-bound token with audience `cody-sandbox-access` and requested lifetime 600 seconds into the trusted runtime, outside the harness identity. Broker-feed tokens use the separate configured audience (`cody-access-broker` by default). Every broker request performs TokenReview for the exact audience, allowed sandbox ServiceAccount and leased Pod UID. The runtime supplies kubeconfig and optional Azure CLI environment automatically. No client-signing CA, per-Pod identity Secret, manually entered UIDs or privileged sandbox ServiceAccount is required.

Select `accessBroker.networkPolicy.provider=cilium` with `networkPolicy.enabled=true` for chart-owned Cilium rules. For another CNI, `provider=external` requires `externalEnforcementConfigured=true`: the installation owner must first provide equivalent sandbox egress denial, DNS/resource allowlisting and broker-feed isolation. This declaration is a prerequisite, not evidence that the CNI enforces it. Existing NetworkPolicies must not grant bypass access because Kubernetes policy rules are additive. Apply the same checks when using a mesh.

The Kubernetes broker accepts only GET/HEAD requests and denies Secret reads in the sandbox namespace, including cluster-wide Secret enumeration. Write approval remains outside this slice. Authoritative Pod/ServiceAccount watches and periodic reads remain required. A feed interruption retains cached lease authorization only until its execution deadline; identity failures still deny access, and successors remain fenced until acknowledgement or expiry plus skew. Disabling or deleting a broker Deployment does not remove its outstanding fencing obligations.

Broker pods use non-root, restricted capabilities and read-only filesystems without fixed UID/fsGroup. This does not validate the whole installation on OpenShift: sandbox runtime requirements and CNI behavior still need acceptance. Projected-token deployment, mesh enforcement and plaintext deployment acceptance remain unverified. Use a controlled Agent turn to test allowed reads, denied operations, identity changes, lease expiry and feed outages before enabling shared workloads.

## GitHub broker

With chart-managed Cilium policy enabled, the source chart uses the exact HTTPS gateway hostname on port 443 for sandbox DNS, TLS and egress. Check the gateway against the portal before installing. Both published examples (0.6.19 and 0.6.26) allow api.cody.so by default. If your assigned gateway differs, include only its approved DNS hostname in `networkPolicy.toolDomains` for the gateway, preserving any existing approved entries. The older charts still allow api.cody.so. If that extra destination is unacceptable, use an externally enforced policy or wait for an updated assigned chart.

Enable `accessBroker.github.enabled` with the controller/runtime revision that adds
GitHub broker support. `examples/github-broker.yaml` shows the Cilium network and
TLS settings. `upstreamHosts` is an installation network allowlist populated from
the connector's trusted Git/API hosts; it grants no repository permissions. Keep
it synchronized with connector configuration. These hosts must not appear in
sandbox `networkPolicy.toolDomains`. External enforcement must supply equivalent
sandbox denial, broker-only feed access and restricted broker upstream egress.
On AKS, FQDN filtering requires Azure CNI Powered by Cilium and Advanced Container
Networking Services (ACNS); rendered manifests alone do not prove enforcement.

`examples/github-profile.yaml` provides reader and contributor AccessProfiles.
The capabilities are `contents` and `pull_requests`, each `read` or `write`,
`actions: read` and `checks: read`. Actions write and Checks write are unsupported
and reviews receive no implicit Actions or Checks permission.
GitHub-only profiles need no selected Kubernetes ServiceAccount. Azure still
requires its Kubernetes identity. Writes use standing administrator grants and
retain GitHub's native scope: apply branch protections/rulesets and inspect App
bypass settings when direct pushes or merges should be restricted. The broker
does not prompt for per-write approval or automatically approve pull requests.
GitHub installation tokens implicitly include repository metadata access. GitHub
may also expose public resources outside the selected repository IDs; the broker
retains that provider permission behavior. It separately denies credential-management
API endpoints so a caller cannot revoke a shared installation token.
Git requests check frozen repository IDs immediately before forwarding. GitHub
uses mutable repository paths, so a concurrent rename/slug-reuse race between
that check and the Git operation remains an accepted limitation; exact-scoped
tokens and per-request identity checks still apply.

Git smart HTTP remains streamed. Metadata API responses must be JSON
(`application/json` or `application/*+json`), at most 8 MiB and 64 levels deep.
The broker requests identity encoding, buffers the response before forwarding,
and recursively removes `temp_clone_token` and `download_url`. It removes API
`Location` headers and invalidated validators/digests from rewritten bodies.
Empty responses, HEAD and 204 remain supported. Selected GET operations stream
repository zip/tar archives, Actions run/job logs, Actions artifact zip downloads,
and release assets requested as `application/octet-stream`. The broker follows at
most five redirects under the same live lease and strips authentication from
redirected blob requests. It exposes neither signed redirect URLs nor download
credentials to the sandbox. Actual plain-text and GitHub diff/patch/raw media responses stream too, as does
HTML from the Markdown rendering endpoints. Negotiated raw contents/blob GETs
support binary bodies and managed download redirects. This includes
`application/vnd.github.raw+json; charset=utf-8`, which contains raw file bytes
despite its suffix. Ordinary JSON metadata, including directory listings returned
as `application/json`, remains bounded and sanitized; other
binary modes remain limited to the supported download operations.
API request bodies remain unchanged and are not parsed into a second permission
matrix. Include these response limits in native-client acceptance after upgrades.

Cody owns the supported public-GitHub download domains: `codeload.github.com`,
`*.githubusercontent.com` and `*.blob.core.windows.net`. No operator hostname
setting or download-host flag is supported. The broker and chart ship this policy
together; rotating Azure storage accounts need no per-account configuration.
Each `*.` matches one DNS label, not the domain itself or nested subdomains.
The chart uses DNS/FQDN `matchPattern` and TLS `serverNames` for these patterns,
consistent with [Cilium's DNS matching](https://docs.cilium.io/en/stable/security/policy/layer3/#dns-based)
and [SNI pattern semantics](https://github.com/cilium/cilium/blob/main/pkg/policy/api/l4.go).
Use a Cilium version with that SNI pattern support; rendering is not live enforcement proof.

Azure Blob Storage is shared infrastructure, not a GitHub-owned domain. Cody
follows only backend redirects from supported, authenticated GitHub API GETs,
without provider credentials on blob hops. These domains are broker-only network
allowances, never sandbox egress grants. Sandbox tool-domain overlap is rejected.
External enforcement must supply equivalent broker-only HTTPS policy and retain
sandbox denial before setting `externalEnforcementConfigured`. Existing connector
`upstreamHosts` configuration is unchanged. Additional enterprise download
backends require Cody policy support; there is no ad hoc hostname override.

Reviews require the broker too. Without a selected AccessProfile, an authorized
review lease grants repository-wide contents reads to both checkout preparation
and the harness. A selected profile replaces that default entirely; it must
include the review repository and contents read/write. Invalid or disjoint
profiles never fall back. Review publication remains pinned to its original head.

Provider tokens remain outside sandbox processes and may be shared across leases
with identical scopes. Each request still requires its own live lease and Pod
identity. Ending one lease does not revoke another lease's shared provider token.
Runtime images package `gh`; native clients receive a non-secret placeholder and
a runtime-owned public trust bundle, without changing the system trust store.

Roll out the matched controller, broker, runtime images and this chart together.
Do not enable GitHub-backed Agents/reviews until connector permissions, effective
CNI isolation and both supported harnesses have passed acceptance. Disable new
work and drain active leases before rolling back to revisions using direct review
checkout; never add a sandbox GitHub egress exception to repair a mixed rollout.

Local rendering and native-client fixtures do not establish live GitHub App,
branch-protection, model-harness or AKS Cilium/ACNS acceptance. Verify those in the
installation before treating the deployment as ready.

### Optional broker network enforcement

On Calico or another cluster without Cilium, explicitly set `accessBroker.networkPolicy.provider: none` and `networkPolicy.enabled: false` to run the broker without chart-enforced egress containment. Credential authorization and tenant checks remain enabled. This mode does not prevent sandbox bypass of the broker through other network paths. Defaults still require an enforcement choice; `external` continues to require confirmation of external enforcement. This unenforced mode is rejected when the tools broker is enabled: anonymous MCP endpoints require network isolation to prevent sandbox bypass.

Agent `agentsMD` accepts up to 65,536 characters. Skill names may contain colon-separated namespace segments, for example `alpheya:create-pr`; reference-input names retain their existing syntax.

## Package registry broker

The package-registry source candidate adds `accessBroker.packages.enabled` and
`AccessProfile.spec.packageRegistries`. Deploy matching controller, broker and
runtime images before enabling it. Apply the updated CRD first. The chart does
not install package-manager binaries into Agent images or provision upstream
credentials.

`examples/packages-broker.yaml` configures the dedicated broker and its Cilium
network policy. `upstreamHosts` is the installation firewall allowlist; profile
endpoint roots independently authorize each lease. Include every configured
registry/download host in that firewall list. GitHub Packages automatically adds
`pkg-npm.githubusercontent.com` as a redirect-only download host; operators do
not need to add it as an endpoint or firewall entry. The sandbox must not have direct
egress to these hosts; the chart rejects overlapping `networkPolicy.toolDomains`
when enforcement is enabled. External policies must provide equivalent isolation.

`examples/packages-profile.yaml` shows two registries with different credentials.
Each entry contains a unique `name`, nonoverlapping HTTPS `endpoints`, and exactly
one of `auth.anonymous: {}`, `auth.bearer.secretRef: {name, key}` or
`auth.basic: {secretRef: {name}, usernameKey, passwordKey}`. Use `anonymous` for
public registries, as in
[public-packages-profile.yaml](examples/public-packages-profile.yaml): the broker
sends no upstream credential and no Secret is needed. Every controller, broker and
Agent image must support anonymous access before a profile uses it; older images
reject the grant. All Secret references
resolve in the Agent namespace. Basic Secret values are the raw username and
password/PAT, not an already encoded Authorization header. Provision Secrets
separately through the operator's normal secret-management mechanism. Only the
controller reads them; package broker Pods receive neither Secret mounts nor
Secret-read RBAC.

The initial transport is download-only (GET/HEAD). It preserves original registry
URLs and lockfiles, including scoped package paths. Credentialed roots belong in
`endpoints`; custom credential-free CDN hosts belong in `downloadHosts` and the
installation firewall list. Download hosts are reachable only through redirects,
never directly through the sandbox forwarder. Redirects must stay within the
selected grant's endpoints or download hosts; credentials are stripped on crossing
origins and never restored later in that chain. Package publishing, automatic OAuth login and arbitrary CDN destinations
are unsupported. Add only verified endpoint roots; granting a hostname does not
restrict individual packages under that root. Upstream credential permissions
remain the package authorization boundary. Registry Secrets are reserved from
Agent `credentialRef`, including across Agents. Missing authentication keys mark
the profile unavailable.

The broker coalesces credential acquisition and caches it per lease and frozen
registry grant for up to 30 seconds, bounded by lease expiry. Same-UID Secret data
rotation becomes visible on the next acquisition; lease and Pod authorization
still run for every request. Native clients receive a non-secret
`NODE_AUTH_TOKEN` placeholder for existing `.npmrc` interpolation.

Private Go modules fetched from GitHub use the existing GitHub repository grant,
not a package-registry PAT. Grant every private dependency repository, configure
`GOPRIVATE` and related private-resolution settings, and supply the required Go
compiler and public dependency connectivity. A private Go module proxy is a
separate HTTP registry use case. Native-client fixture results are recorded in
the code repository; chart rendering alone does not establish live acceptance
for GitHub Packages, GitLab, npm or Azure Artifacts.

### MCP toolboxes

Enable the tools broker using [tools-broker.yaml](examples/tools-broker.yaml). Add the connection, frozen selector and availability policy inline in an Agent's selected AccessProfile, as in [tools-profile.yaml](examples/tools-profile.yaml). Secret data keys are header names and values are their values; provision these Secrets separately. Only the execution controller reads them. The dedicated tools broker receives credentials over the authenticated lease RPC and has no upstream Secret volume or Secret-read RBAC.

Enabling the tools broker requires explicit `accessBroker.tools.resources.requests` and `limits`, each with CPU and memory quantities. Disabled tools default to an empty resource object; enabling them without bounds fails chart validation. The example uses requests of 100m CPU/128Mi and limits of 1 CPU/512Mi to demonstrate the configuration, not a validated fleet capacity. Size these per replica against concurrent sessions, catalog sizes and measured memory/CPU; resource limits do not replace application concurrency limits.

`accessBroker.tools.maxScopes` defaults to 128 per broker process; `maxScopesPerLease` defaults to 64 and must not exceed it. A scope is a lease/pod/profile/toolbox connection, including pending setup and bounded cleanup, retained until its lease or upstream connection ends. These defaults let one lease occupy at most half of one replica's scope capacity; they are not a fleet fairness guarantee. ClientIP affinity can concentrate traffic on one replica. Tune both limits and CPU/memory resources from installation inventory and measured load. Exhaustion returns HTTP 429, audits a safe capacity class plus limit/usage and never becomes an authorization denial. A required toolbox failing setup on overload intentionally prevents model startup; an optional toolbox continues with a `capacity_exhausted` availability notice. Cody does not queue or replay a tool call to hide overload.

The profile specifies what a lease may use. Helm separately specifies what the broker can reach: external destinations require a host and port; internal destinations require a DNS host, namespace, pod labels and port. Add both when onboarding a server. Prefer fully qualified Service DNS names. Internal HTTP on port 8000 or 8080 does not alter sandbox-to-broker or broker-to-feed TLS; only that profile entry opts into plaintext. Use system trust for upstream HTTPS. The tools Service uses ClientIP affinity because MCP sessions live within a broker process. A restart loses those sessions: clients must initialize a fresh session and must not replay an ambiguously dispatched tool call.

When Cilium policy is enabled, the chart restricts broker destinations and rejects toolbox hosts in sandbox `networkPolicy.toolDomains`. The Helm overlap check compares configured hostname strings after case and trailing-dot normalization. It cannot discover CNAMEs, alternate Kubernetes Service names or other DNS aliases and is not a complete bypass check. Operators must inventory those aliases and must not allowlist them for sandbox access. Default-deny and destination ingress must also cover every alias and Service/pod-IP access to anonymous servers; verify denial by each route, not only the configured hostname. NetworkPolicy allows are additive: another broad policy can undo isolation. Verify the effective policy, including other namespaces and deployments. Cilium FQDN support on AKS requires the appropriate ACNS configuration.

The tools broker rejects `provider: none`, even if the external acknowledgement is set. For Calico or another CNI, set `accessBroker.networkPolicy.provider: external` and `externalEnforcementConfigured: true` only after installing equivalent sandbox egress, broker egress and destination ingress rules. [tools-destination-ingress.yaml](examples/tools-destination-ingress.yaml) is a standard Kubernetes NetworkPolicy usable with Calico for one internal destination; adapt the release and namespace labels. It is not a complete external-host policy. Installation owners must deny sandbox direct access on every destination port/IP, allow only the dedicated broker to anonymous services, restrict broker egress to configured destinations, and verify no overlapping policy widens these rules. Disabling the chart's Cilium policy does not establish this boundary.

Roll out toolbox support in stages, with no toolbox grants during the image upgrade:

1. Apply the matching updated AccessProfile CRD using the installation's GitOps process; Helm does not upgrade existing CRDs. Keep existing profiles free of `toolboxes` and keep `accessBroker.tools.enabled: false`.
2. Upgrade the execution image (controller and every existing broker Deployment) and the sandbox runtime image to the matching toolbox-capable release. Wait until every old controller and broker replica has terminated and the replacements have synchronized their lease snapshots. Existing profiles without toolbox entries retain their resolved revision. Use a runtime with Codex 0.160.0 or newer for the thread-scoped MCP readiness contract; do not assume an old runtime becomes compatible by updating the controller alone.
3. Configure and verify Cilium or the acknowledged external isolation rules, then enable the tools broker with its matching image and destination configuration. Wait for all tools broker replicas to be ready.
4. Only then add the first `toolboxes` entries to AccessProfiles and start acceptance turns. Do not combine the first grants with the rolling image upgrade: a toolbox-bearing feed must never reach an older broker. Older brokers ignore the new protobuf field, then reject a toolbox-only grant as invalid, rejecting the shared snapshot for their mode as well.

Before rollback, stop new toolbox work, remove toolbox grants, and let their leases end or fence. Confirm that toolbox grants and their retained tombstones are absent from the published snapshots before downgrading images or the CRD; removing profile YAML alone is insufficient. Preserve receipts and existing native session storage. Published release image digests must replace source-candidate pins; this chart does not publish those images or establish deployed acceptance.

Runtime setup is bounded to four concurrent discoveries and 60 seconds overall, including session cleanup. Each endpoint gets at most 30 seconds; larger inventories divide the setup budget across the required four-wide waves, reserving ten percent for scheduling overhead so early dead endpoints cannot consume every later endpoint’s attempt. `fail` prevents model startup when a server or an explicit tool is missing. `continue` exposes the available subset and gives the model an availability notice; a wholly unavailable server is retried on a subsequent turn. Revocation always fences access regardless of this policy. Keep server-specific routing guidance in the Agent's existing versioned skills or reference inputs.

### Review policy documents

With an engine release supporting document-based policy, a Workflow can select one
set of Markdown instructions and rules:

```yaml
spec:
  github:
    policy:
      set: engineering
      repository: example/engineering-policy
      mode: observe
```

`repository` is optional. Its contents must be accessible through the Workflow's
GitHub connection. Omitting `policy` imports no documents; omitting `mode` means
`enforce`. Each repository can assign a set to only one Workflow.

Documents use `.cody/policies/engineering/instructions/` and
`.cody/policies/engineering/rules/`. Repository policy is read from the PR base,
so edits take effect after merge. Observe reports findings and evaluation gaps
while passing the check. A source with no readable, valid current or fallback
revision requires action in both modes.

With an engine release supporting it, set `skipIfNoRulesMatch: true` on a
Workflow that only checks policy. When no rule matches the changed files and no
earlier finding is open, the check passes as "No rules selected" without starting
an agent. Omit it or use `false` on a Workflow that also owes a general review.
Install the updated Workflow CRD and a compatible control plane before setting
the field; an older CRD drops it and an older control plane ignores it.

Upgrade the execution CRD and engine together before selecting a set. Helm does
not upgrade existing CRDs automatically. Confirm the stored Workflow retains
`spec.github.policy` after the CRD upgrade.

### GitHub document path selection

With an engine release supporting codyfactory/docs#68, a GitHub Workflow can
limit reviews to matching files:

```yaml
paths:
  includePatterns: [requirements/**/*.md]
  excludePatterns: [requirements/**/execution.md, requirements/post-merge.md]
  onAllExcluded: pass
```

Set this under `spec.github.paths` (or `spec.githubWorkflow.paths` for an
ID-based source). Excludes override includes; omitted includes select all
paths. Existing `excludePrefixes` remain supported and also exclude matches.
Either side of a rename can require review. Only a complete, nonempty diff
with no qualifying paths completes the named check successfully without a
harness. The engine freezes the policy at admission.

Globs match the full case-sensitive repository-relative path: `*`, `?`, and
character classes operate within segments; a `**` segment matches zero or
more directories. Embedded double stars such as `docs/**.md` are rejected;
use `docs/**/*.md` for recursive Markdown matching. Brace alternatives and backslash escapes are unsupported.
The engine rejects malformed globs before admitting work. Each list allows
32 unique patterns, each at most 256 bytes.

Install the updated Workflow CRD and upgrade both planes before configuring
patterns. Helm upgrades do not update CRDs; follow [UPGRADE.md](UPGRADE.md).
Remove pattern-based configuration and settle admitted work before rolling
back to an engine that does not understand these fields.

## Sandbox placement and local storage

Chart `0.6.3` wires installation defaults through `sandbox.nodeSelector`, `sandbox.tolerations`, and `sandbox.resources.requests.ephemeral-storage` / `sandbox.resources.limits.ephemeral-storage`. The default execution and onboarding images are pinned to verified `ghcr.io/codyfactory` digests.

An Agent's present sandbox setting replaces its installation default as a whole,
including empty maps and lists. The chart's default selector and tolerations are empty.
The 1Gi ephemeral-storage request, 2Gi limit and 1Gi workspace size are unmeasured
starting values; size them against representative workloads and measured eviction
overshoot. Reviews, finding replies and scheduled fresh occurrences use bounded
`emptyDir`; conversational work and scheduled reuse retain their PVCs. Existing
PVC size and storage class remain fixed. See the
[storage and acceptance guide](https://github.com/codyfactory/cody/blob/feat/sandbox-policy/hack/planes/SANDBOX-STORAGE.md).

### Scheduled session controls

Set `spec.sandbox.continuity: reuse` to share one native conversation across cron
ticks. The optional `spec.schedule.session.ttl` starts at the first admitted
tick's nominal time. Without TTL, normal retention applies. A tick opens the
next session after expiry or retirement.

Omit `spec.schedule.reporting` to record outcomes without Slack publication.
Schedules with a destination show progress by default. Set
`spec.schedule.reporting.progress: false` to wait for the final result.

```yaml
reporting:
  progress: false
  slack:
    channelID: C0123456789
```

With progress disabled, the Agent can return one JSON object as its final
answer. Use a nonempty summary and an explicit boolean.

- `{"summary":"No change","publish":false}` keeps the run quiet.
- `{"summary":"Three pods failed","publish":true}` posts only the summary.

Plain text still publishes. A failed run, truncated result or invalid decision
cannot request silence. The Workflow controls the destination. Direct questions
still receive replies. The first visible result creates a parent and a threaded
reply. Later visible results update that parent and add replies.

Upgrade both planes and the Workflow CRD before setting `progress`. Older
versions can reject the field or post the full answer. Remove the field and
let admitted runs finish before a downgrade.

Set `continuity: fresh` for an independent sandbox on each occurrence. Each
reportable occurrence uses the same status-parent/result-thread presentation.
Fresh schedules cannot declare a session TTL or enable cron follow-ups.
The removed `reporting.slack.threads` setting is rejected.

Authorized mentions in a reusable cron thread join the current eligible session
and reply in their incoming thread. An older root can locate the same Workflow's
current session. With no eligible target, the configured ordinary Slack route
applies. Omitted `followUps` enables joins for reusable Slack schedules, and
`followUps: false` disables them. Pause stops ticks while enabled follow-ups
can continue in an eligible session.

This release requires a clean development installation and coordinated hosted,
execution and native runtime images. See [UPGRADE.md](UPGRADE.md#cron-hard-cutover).

## Workflow source status

Workflows report source authorization and conflicts through `status.sources`, `SourcesReady`, and the `SourcesReady`/`SourceReason` printer columns. See [the coordinated source-authorization upgrade](UPGRADE.md#organization-source-authorization) before using these fields or optional connector references.

## Release automation

PRs and main use `codyfactory-private`, pinned mise tools/actionlint, lint/template/schema/package tests and published-history checks. Existing archive bytes and index digests cannot be replaced or removed.

## Publication metadata

After publishing a verified chart, CI downloads its public archive, checks size and
SHA-256, and writes `publication.json` on the existing `cody-execution-VERSION`
GitHub release/tag. It records authored source, publication commit and verification
runs. Retrying metadata publication preserves the package bytes and source identity.
An already successful receipt keeps its original Verify/publisher attempt, so a
cancelled rerun cannot invalidate it. Incomplete or failed provenance can be repaired
for the same bytes. Metadata lookup targets one tag and includes draft releases.
Archive/index-only commits do not publish again.

Customers select a chart version through Helm or their GitOps configuration.
Preserve private values, Secrets and PVCs during upgrades.

## GitHub author exclusions

With an engine release supporting author exclusions, set
`spec.github.on.pullRequest.excludeAuthors: ["dependabot[bot]", "renovate[bot]"]`
on a Workflow. Exact logins compare case-insensitively against the PR author,
not the sender. An otherwise eligible matching review passes as not applicable
without running the review. Omit the field or use an empty list to retain normal
review behavior. Install the updated Workflow CRD and compatible control and
execution planes before enabling this policy. Upgrade the control plane first;
older control planes ignore the new receipt field.

## GitHub review blocking threshold

With an engine release supporting finding severity, set
`spec.github.reporting.blockingThreshold` on a Workflow to `critical`, `major` or
`minor`. It is the lowest finding severity that fails the Workflow's check. Omit it
to use `major`. A review is judged by the value that admitted it, so a change
applies from the next review of each pull request. Install the updated Workflow CRD
before setting the field; an older CRD drops it and the Workflow keeps `major`.

## GitHub parallel follow-up reviews

With an engine release supporting parallel follow-ups, set
`spec.github.reporting.parallelFollowUp: true` on a Workflow. After the first
review, each push is reviewed by parallel agents that read only what changed and
decide the open findings. Omit it or use `false` to review the whole pull request
again. Reviews requested with a command or GitHub's Re-run button always read the
whole pull request, and so do pushes that the follow-up cannot decide. Install the
updated Workflow CRD and compatible control and execution planes before setting the
field; an older CRD drops it and an older plane ignores it.
