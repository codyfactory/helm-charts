#!/usr/bin/env bash
set -euo pipefail
output=$(mktemp)
trap 'rm -f "$output"' EXIT
for archive in cody-execution-0.6.19.tgz cody-execution-0.6.26.tgz; do
  expected=$(awk -v file="/$archive" '/digest:/{d=$2} index($0,file){print d;exit}' index.yaml)
  echo "$expected  $archive" | shasum -a 256 -c -
  helm template demo "$archive" --namespace cody --include-crds \
    -f examples/lint-values.yaml -f examples/github-broker.yaml \
    --set accessBroker.caSecret=cody-broker-ca >"$output"
  uv run --quiet --with pyyaml==6.0.3 --with jsonschema==4.25.1 python - "$output" <<'PY'
import sys, yaml, jsonschema
with open(sys.argv[1]) as f:
    docs = [x for x in yaml.safe_load_all(f) if x]
schemas = {x["spec"]["names"]["kind"]: x["spec"]["versions"][0]["schema"]["openAPIV3Schema"]
           for x in docs if x["kind"] == "CustomResourceDefinition"}
with open("examples/first-review.yaml") as f:
    agent, workflow = yaml.safe_load_all(f)
for resource in (agent, workflow):
    schema = schemas[resource["kind"]]
    def strict(node):
        if "properties" in node:
            node["additionalProperties"] = False
            for child in node["properties"].values():
                strict(child)
    strict(schema["properties"]["spec"])
    jsonschema.Draft4Validator(schema).validate(resource)
assert workflow["spec"]["agent"] == agent["metadata"]["name"]
assert workflow["spec"]["github"]["repository"] == "example/application"
assert any(x["kind"] == "Service" and x["metadata"]["name"] == "demo-broker-github" for x in docs)
assert any(x["kind"] == "Agent" and x["spec"]["inference"] == agent["spec"]["inference"] for x in docs)
PY
  helm template demo "$archive" --namespace cody -f examples/lint-values.yaml -f examples/github-broker.yaml \
    --set 'gatewayURL=https://gateway.example.test,networkPolicy.toolDomains[0]=gateway.example.test' \
    -s templates/network-policy.yaml >"$output"
  test "$(rg -c 'matchName: "gateway.example.test"' "$output")" = 2
  rg -Fq 'serverNames: ["gateway.example.test"]' "$output"
done

uv run --quiet --with pyyaml==6.0.3 --with jsonschema==4.25.1 python - <<'PY'
import jsonschema
import yaml

with open("charts/cody-execution/crds/workflows.yaml") as f:
    spec = yaml.safe_load(f)["spec"]["versions"][0]["schema"]["openAPIV3Schema"]["properties"]["spec"]
with open("examples/first-review.yaml") as f:
    _, legacy = yaml.safe_load_all(f)
with open("examples/coordinated-review.yaml") as f:
    coordinated = yaml.safe_load(f)
validator = jsonschema.Draft4Validator(spec)
validator.validate(legacy["spec"])
validator.validate(coordinated["spec"])
github = spec["properties"]["github"]
assert any("has(self.agent) !=" in v["rule"] for v in spec["x-kubernetes-validations"])
assert any("has(self.on) != has(self.review)" in v["rule"] for v in github["x-kubernetes-validations"])
del coordinated["spec"]["github"]["review"]["agents"]["security-reviewer"]["skill"]
assert not validator.is_valid(coordinated["spec"])
PY
