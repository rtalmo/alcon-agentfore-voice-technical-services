#!/usr/bin/env bash
# =============================================================================
# Alcon Technical Services - Agentforce Voice demo: fresh-org deployment
#
# Usage:
#   TARGET_ORG=<alias> REP_USERNAME=<user@org> bash scripts/setup/deploy.sh [phase]
#
# Phases (run in order; default = all):
#   1  core       data model, Apex, permission sets, queue, presence status, group
#   2  access     permission-set assignments, presence access, rep -> voice queue
#   3  escalation escalation Omni-Channel flow (needs the voice queue)
#   4  agent      publish + activate the Agent Script agent
#   5  inbound    inbound Omni-Channel flow (needs the published agent)
#   6  supervisor Omni supervisor configuration
#   7  data       demo records (edit CALLER_MOBILE in the Apex script first)
#
# Optional environment variables:
#   AGENT_USERNAME       Einstein Agent User the agent runs as (auto-detected if empty)
#   VOICE_QUEUE_DEVNAME  voice-capable queue for transfers
#                        (default: Default_Queue_Agentforce_Contact_Center)
# =============================================================================
set -euo pipefail

: "${TARGET_ORG:?Set TARGET_ORG to the target org alias}"
: "${REP_USERNAME:?Set REP_USERNAME to the user who will play the rep / supervisor}"
VOICE_QUEUE_DEVNAME="${VOICE_QUEUE_DEVNAME:-Default_Queue_Agentforce_Contact_Center}"
PHASE="${1:-all}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD="$ROOT/.build"
SRC="$ROOT/force-app/main/default"

q()  { sf data query --target-org "$TARGET_ORG" --query "$1" --json | python3 -c "import sys,json;r=json.load(sys.stdin)['result']['records'];print(r[0]['$2'] if r else '')"; }
log(){ printf '\n=== %s ===\n' "$*"; }
run(){ [[ "$PHASE" == "all" || "$PHASE" == "$1" ]]; }
need(){ [[ -n "$2" ]] || { echo "ERROR: could not resolve $1. See README prerequisites."; exit 1; }; }
render(){ # copy a source file into .build with placeholders substituted
  local rel="$1"; mkdir -p "$BUILD/$(dirname "$rel")"
  python3 - "$SRC/$rel" "$BUILD/$rel" <<'PY'
import os,sys
s=open(sys.argv[1]).read()
for k in ["AGENT_USER_USERNAME","AGENT_BOT_ID","VOICE_QUEUE_ID","VOICE_ROUTING_CONFIG_ID","SUPERVISOR_USERNAME","VOICE_QUEUE_DEVNAME"]:
    v=os.environ.get(k,"")
    if f"__{k}__" in s:
        if not v: sys.exit(f"missing value for {k}")
        s=s.replace(f"__{k}__",v)
open(sys.argv[2],"w").write(s)
PY
}

# ---------------------------------------------------------------------------
if run 1 || run core; then
  log "Phase 1: core metadata (objects, fields, tab, Apex, permission sets, queue, presence, group)"
  sf project deploy start --target-org "$TARGET_ORG" \
    --source-dir "$SRC/objects" --source-dir "$SRC/tabs" --source-dir "$SRC/classes" \
    --source-dir "$SRC/permissionsets" --source-dir "$SRC/queueRoutingConfigs" --source-dir "$SRC/queues" \
    --source-dir "$SRC/servicePresenceStatuses" --source-dir "$SRC/groups" \
    --test-level RunSpecifiedTests --tests Alcon_TechServicesTest --wait 30
fi

# ---------------------------------------------------------------------------
if run 2 || run access; then
  log "Phase 2: access"
  AGENT_USERNAME="${AGENT_USERNAME:-$(q "SELECT Username FROM User WHERE Profile.Name='Einstein Agent User' AND IsActive=true ORDER BY CreatedDate LIMIT 1" Username)}"
  need "Einstein Agent User" "$AGENT_USERNAME"
  sf org assign permset --target-org "$TARGET_ORG" --name Alcon_Voice_Agent_Access --on-behalf-of "$AGENT_USERNAME" || true
  for ps in Alcon_Voice_Agent_Access Alcon_FSE_Voice_Agent ContactCenterAdminNativeCCaaS ContactCenterAgentNativeCCaaS ContactCenterSupervisorNativeCCaaS; do
    sf org assign permset --target-org "$TARGET_ORG" --name "$ps" --on-behalf-of "$REP_USERNAME" || true
  done
  # Presence-status access must be granted as a record (it cannot live in the permission set file,
  # and redeploying the permission set removes it - re-run this phase after any permission set deploy).
  PS_ID=$(q "SELECT Id FROM PermissionSet WHERE Name='Alcon_FSE_Voice_Agent'" Id)
  ST_ID=$(q "SELECT Id FROM ServicePresenceStatus WHERE DeveloperName='Alcon_Available_Voice'" Id)
  sf data create record --target-org "$TARGET_ORG" --sobject SetupEntityAccess --values "ParentId=$PS_ID SetupEntityId=$ST_ID" || true
  REP_ID=$(q "SELECT Id FROM User WHERE Username='$REP_USERNAME'" Id)
  VQ_ID=$(q "SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='$VOICE_QUEUE_DEVNAME'" Id)
  need "voice queue $VOICE_QUEUE_DEVNAME" "$VQ_ID"
  FG_ID=$(q "SELECT Id FROM Group WHERE Type='Regular' AND DeveloperName='Alcon_Field_Service_Engineering'" Id)
  sf data create record --target-org "$TARGET_ORG" --sobject GroupMember --values "GroupId=$VQ_ID UserOrGroupId=$REP_ID" || true
  sf data create record --target-org "$TARGET_ORG" --sobject GroupMember --values "GroupId=$FG_ID UserOrGroupId=$REP_ID" || true
fi

# ---------------------------------------------------------------------------
if run 3 || run escalation; then
  log "Phase 3: escalation flow"
  export VOICE_QUEUE_ID=$(q "SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='$VOICE_QUEUE_DEVNAME'" Id)
  export VOICE_ROUTING_CONFIG_ID=$(q "SELECT QueueRoutingConfigId FROM Group WHERE Id='$VOICE_QUEUE_ID'" QueueRoutingConfigId)
  need "voice queue" "$VOICE_QUEUE_ID"; need "voice queue routing configuration" "$VOICE_ROUTING_CONFIG_ID"
  render flows/Alcon_VoiceTech_Escalation_Routing.flow-meta.xml
  sf project deploy start --target-org "$TARGET_ORG" --source-dir "$BUILD/flows/Alcon_VoiceTech_Escalation_Routing.flow-meta.xml" --wait 15
fi

# ---------------------------------------------------------------------------
if run 4 || run agent; then
  log "Phase 4: publish and activate the agent"
  export AGENT_USER_USERNAME="${AGENT_USERNAME:-$(q "SELECT Username FROM User WHERE Profile.Name='Einstein Agent User' AND IsActive=true ORDER BY CreatedDate LIMIT 1" Username)}"
  need "Einstein Agent User" "$AGENT_USER_USERNAME"
  B="$SRC/aiAuthoringBundles/Alcon_TechServices_Voice/Alcon_TechServices_Voice.agent"
  # publish reads the bundle from force-app, so render the placeholder in place and always restore it
  cp "$B" "$B.template"
  restore_agent(){ [[ -f "$B.template" ]] && mv -f "$B.template" "$B"; }
  trap restore_agent EXIT
  python3 - "$B" <<'PY'
import os,sys
p=sys.argv[1]; s=open(p).read().replace("__AGENT_USER_USERNAME__", os.environ["AGENT_USER_USERNAME"]); open(p,"w").write(s)
PY
  sf agent validate authoring-bundle --target-org "$TARGET_ORG" --api-name Alcon_TechServices_Voice
  sf agent publish authoring-bundle --target-org "$TARGET_ORG" --api-name Alcon_TechServices_Voice || \
    echo "NOTE: publish can report a client timeout while the server finishes - confirm BotVersion 1 exists before continuing."
  restore_agent; trap - EXIT
  sf agent activate --target-org "$TARGET_ORG" --api-name Alcon_TechServices_Voice
fi

# ---------------------------------------------------------------------------
if run 5 || run inbound; then
  log "Phase 5: inbound flow"
  export AGENT_BOT_ID=$(q "SELECT Id FROM BotDefinition WHERE DeveloperName='Alcon_TechServices_Voice'" Id)
  export VOICE_QUEUE_ID=$(q "SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='$VOICE_QUEUE_DEVNAME'" Id)
  need "published agent" "$AGENT_BOT_ID"; need "voice queue" "$VOICE_QUEUE_ID"
  render flows/Alcon_TechServices_Inbound_Voice.flow-meta.xml
  sf project deploy start --target-org "$TARGET_ORG" --source-dir "$BUILD/flows/Alcon_TechServices_Inbound_Voice.flow-meta.xml" --wait 15
fi

# ---------------------------------------------------------------------------
if run 6 || run supervisor; then
  log "Phase 6: supervisor configuration"
  export SUPERVISOR_USERNAME="$REP_USERNAME" VOICE_QUEUE_DEVNAME
  render omniSupervisorConfigs/Alcon_Technical_Services_Supervisor.omniSupervisorConfig-meta.xml
  sf project deploy start --target-org "$TARGET_ORG" --source-dir "$BUILD/omniSupervisorConfigs" --wait 15
fi

# ---------------------------------------------------------------------------
if run 7 || run data; then
  log "Phase 7: demo data"
  sf apex run --target-org "$TARGET_ORG" --file "$ROOT/scripts/apex/load_alcon_demo_data.apex"
fi

log "Done. Continue with the manual steps in README.md (section 5)."
