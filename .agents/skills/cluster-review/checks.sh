#!/usr/bin/env bash
# Read-only Kubernetes checks for the last 24 hours. An empty section means nothing was found.
set -euo pipefail

since=$(jq -rn 'now - 86400 | floor | todate')

echo "## Nodes"
kubectl get nodes -o json | jq -r '.items[]
  | [.status.conditions[] | select((.type == "Ready") != (.status == "True")) | "\(.type)=\(.status)"] as $bad
  | "\(.metadata.name) \(.status.nodeInfo.kubeletVersion) \(if $bad == [] then "ok" else $bad | join(",") end)"'

echo "## Pods not Ready, or with a container that ended since $since"
kubectl get pods -A -o json | jq -r --arg since "$since" '.items[]
  | ([.status.conditions[]? | select(.type == "Ready") | .status][0]) as $ready
  | [.status.containerStatuses[]?, .status.initContainerStatuses[]?] as $containers
  | select((.status.phase != "Succeeded" and $ready != "True")
      or any($containers[]; (.lastState.terminated.finishedAt // "") > $since))
  | "\(.metadata.namespace)/\(.metadata.name) phase=\(.status.phase) ready=\($ready) "
    + ([$containers[] | select(.restartCount > 0 or .state.waiting)
        | "\(.name): restarts=\(.restartCount) waiting=\(.state.waiting.reason // "-") last=\(.lastState.terminated.reason // "-")@\(.lastState.terminated.finishedAt // "-")"]
       | join("; "))'

echo "## Failed Jobs"
kubectl get jobs -A -o json | jq -r '.items[]
  | (.status.conditions[]? | select(.type == "Failed" and .status == "True")) as $failed
  | "\(.metadata.namespace)/\(.metadata.name) \($failed.reason) \($failed.lastTransitionTime)"'

echo "## Argo CD Applications not Synced and Healthy, or with a condition"
kubectl get applications -n argocd -o json | jq -r '.items[]
  | [.status.conditions[]? | "\(.type): \(.message[0:200])"] as $conditions
  | select(.status.sync.status != "Synced" or .status.health.status != "Healthy" or $conditions != [])
  | "\(.metadata.name) \(.status.sync.status) \(.status.health.status) \($conditions | join("; "))"'

echo "## Warning Events by reason (the API server keeps them for about an hour)"
kubectl get events -A --field-selector type=Warning -o json | jq -r '
  [.items[] | {
    ns: .metadata.namespace, kind: .involvedObject.kind, name: .involvedObject.name, reason, message,
    count: (.count // .series.count // 1),
    last: (.lastTimestamp // .series.lastObservedTime // .eventTime // .metadata.creationTimestamp)
  }]
  | group_by([.ns, .kind, .reason])
  | map(sort_by(.last) | {count: (map(.count) | add), objects: (map(.name) | unique | length), newest: .[-1]})
  | sort_by(.newest.last) | reverse[]
  | "\(.newest.last) \(.count)x \(.objects) object(s) \(.newest.ns) \(.newest.kind)/\(.newest.name) \(.newest.reason): \(.newest.message | gsub("\\s+"; " ") | .[0:160])"'
