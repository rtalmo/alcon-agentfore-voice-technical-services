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
SRC="$ROOT/force-app/main/default"

q()  { sf data query --target-org "$TARGET_ORG" --query "$1" --json | python3 -c "import sys,json;r=json.load(sys.stdin)['result']['records'];print(r[0]['$2'] if r else '')"; }
log(){ printf '\n=== %s ===\n' "$*"; }
run(){ [[ "$PHASE" == "all" || "$PHASE" == "$1" ]]; }
need(){ [[ -n "$2" ]] || { echo "ERROR: could not resolve $1. See README prerequisites."; exit 1; }; }
# Placeholders are filled in place (the CLI only deploys files inside the project's package directory)
# and the template is always restored afterwards, so committed files stay generic.
RENDERED=()
render(){ # render <path relative to force-app/main/default>
  local f="$SRC/$1" bk="$ROOT/.render-backup/$1"
  mkdir -p "$(dirname "$bk")"; cp "$f" "$bk"; RENDERED+=("$1")
  python3 - "$f" <<'PY'
import os,sys
p=sys.argv[1]; s=open(p).read()
for k in ["AGENT_USER_USERNAME","AGENT_BOT_ID","VOICE_QUEUE_ID","VOICE_ROUTING_CONFIG_ID","SUPERVISOR_USERNAME","VOICE_QUEUE_DEVNAME"]:
    if f"__{k}__" in s:
        v=os.environ.get(k,"")
        if not v: sys.exit(f"missing value for {k}")
        s=s.replace(f"__{k}__",v)
open(p,"w").write(s)
PY
}
restore_all(){ for r in "${RENDERED[@]:-}"; do [[ -n "$r" && -f "$ROOT/.render-backup/$r" ]] && mv -f "$ROOT/.render-backup/$r" "$SRC/$r"; done; RENDERED=(); }
trap restore_all EXIT

# ---------------------------------------------------------------------------
if run 1 || run core; then
  log "Phase 1: core metadata (objects, fields, tab, Apex, permission sets, queue, group)"
  sf project deploy start --target-org "$TARGET_ORG" \
    --source-dir "$SRC/objects" --source-dir "$SRC/tabs" --source-dir "$SRC/classes" \
    --source-dir "$SRC/permissionsets" --source-dir "$SRC/queueRoutingConfigs" --source-dir "$SRC/queues" \
    --source-dir "$SRC/groups" \
    --test-level RunSpecifiedTests --tests Alcon_TechServicesTest --wait 30
fi

# ---------------------------------------------------------------------------
if run 2 || run access; then
  log "Phase 2: access"
  AGENT_USERNAME="${AGENT_USERNAME:-$(q "SELECT Username FROM User WHERE Profile.Name='Einstein Agent User' AND IsActive=true ORDER BY CreatedDate LIMIT 1" Username)}"
  need "Einstein Agent User" "$AGENT_USERNAME"
  sf org assign permset --target-org "$TARGET_ORG" --name Alcon_Voice_Agent_Access --on-behalf-of "$AGENT_USERNAME" || true
  for ps in Alcon_Voice_Agent_Access Alcon_FSE_Voice_Agent; do
    sf org assign permset --target-org "$TARGET_ORG" --name "$ps" --on-behalf-of "$REP_USERNAME" || true
  done
  # Voice-only steps: need native Salesforce Voice (Phone channel, voice queue, licence). If the org
  # doesn't have it yet, they are skipped with a warning - enable voice and re-run this phase.
  PHONE_CH=$(q "SELECT Id FROM ServiceChannel WHERE DeveloperName='sfdc_phone'" Id)
  VQ_ID=$(q "SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='$VOICE_QUEUE_DEVNAME'" Id)
  REP_ID=$(q "SELECT Id FROM User WHERE Username='$REP_USERNAME'" Id)
  need "rep user $REP_USERNAME" "$REP_ID"
  FG_ID=$(q "SELECT Id FROM Group WHERE Type='Regular' AND DeveloperName='Alcon_Field_Service_Engineering'" Id)
  sf data create record --target-org "$TARGET_ORG" --sobject GroupMember --values "GroupId=$FG_ID UserOrGroupId=$REP_ID" || true
  if [[ -z "$PHONE_CH" || -z "$VQ_ID" ]]; then
    echo "WARNING: Salesforce Voice not ready (Phone channel: ${PHONE_CH:-missing}, voice queue $VOICE_QUEUE_DEVNAME: ${VQ_ID:-missing})."
    echo "         Skipped: native Contact Center permission sets, Available - Voice status, rep voice-queue membership."
    echo "         Enable Salesforce Voice (README P4-P6), then re-run phase 2."
  else
    for ps in ContactCenterAdminNativeCCaaS ContactCenterAgentNativeCCaaS ContactCenterSupervisorNativeCCaaS; do
      sf org assign permset --target-org "$TARGET_ORG" --name "$ps" --on-behalf-of "$REP_USERNAME" || true
    done
    # "Available - Voice" needs the Phone channel, so it is deployed here rather than in phase 1.
    sf project deploy start --target-org "$TARGET_ORG" --source-dir "$SRC/servicePresenceStatuses" --wait 15
    # Presence-status access is a record, not part of the permission set file - and redeploying the
    # permission set removes it, so re-run this phase after any permission set deploy.
    PS_ID=$(q "SELECT Id FROM PermissionSet WHERE Name='Alcon_FSE_Voice_Agent'" Id)
    ST_ID=$(q "SELECT Id FROM ServicePresenceStatus WHERE DeveloperName='Alcon_Available_Voice'" Id)
    sf data create record --target-org "$TARGET_ORG" --sobject SetupEntityAccess --values "ParentId=$PS_ID SetupEntityId=$ST_ID" || true
    sf data create record --target-org "$TARGET_ORG" --sobject GroupMember --values "GroupId=$VQ_ID UserOrGroupId=$REP_ID" || true
  fi
fi

# ---------------------------------------------------------------------------
if run 3 || run escalation; then
  log "Phase 3: escalation flow"
  export VOICE_QUEUE_ID=$(q "SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='$VOICE_QUEUE_DEVNAME'" Id)
  export VOICE_ROUTING_CONFIG_ID=$(q "SELECT QueueRoutingConfigId FROM Group WHERE Id='$VOICE_QUEUE_ID'" QueueRoutingConfigId)
  need "voice queue" "$VOICE_QUEUE_ID"; need "voice queue routing configuration" "$VOICE_ROUTING_CONFIG_ID"
  render flows/Alcon_VoiceTech_Escalation_Routing.flow-meta.xml
  sf project deploy start --target-org "$TARGET_ORG" --source-dir "$SRC/flows/Alcon_VoiceTech_Escalation_Routing.flow-meta.xml" --wait 15
  restore_all
fi

# ---------------------------------------------------------------------------
if run 4 || run agent; then
  log "Phase 4: publish and activate the agent"
  export AGENT_USER_USERNAME="${AGENT_USERNAME:-$(q "SELECT Username FROM User WHERE Profile.Name='Einstein Agent User' AND IsActive=true ORDER BY CreatedDate LIMIT 1" Username)}"
  need "Einstein Agent User" "$AGENT_USER_USERNAME"
  render aiAuthoringBundles/Alcon_TechServices_Voice/Alcon_TechServices_Voice.agent
  sf agent validate authoring-bundle --target-org "$TARGET_ORG" --api-name Alcon_TechServices_Voice
  if ! sf agent publish authoring-bundle --target-org "$TARGET_ORG" --api-name Alcon_TechServices_Voice; then
    # a client-side timeout can be reported while the server finishes publishing - check before failing
    sleep 30
    if [[ -z "$(q "SELECT Id FROM BotVersion WHERE BotDefinition.DeveloperName='Alcon_TechServices_Voice' LIMIT 1" Id)" ]]; then
      restore_all
      echo "ERROR: agent publish failed. If the error mentions the Telephony connection type or MessagingSession"
      echo "       variables, the org lacks Agentforce Voice / Salesforce Voice (README P1-P6)."
      exit 1
    fi
    echo "NOTE: publish reported an error but the agent version exists - continuing."
  fi
  restore_all
  sf agent activate --target-org "$TARGET_ORG" --api-name Alcon_TechServices_Voice
fi

# ---------------------------------------------------------------------------
if run 5 || run inbound; then
  log "Phase 5: inbound flow"
  export AGENT_BOT_ID=$(q "SELECT Id FROM BotDefinition WHERE DeveloperName='Alcon_TechServices_Voice'" Id)
  export VOICE_QUEUE_ID=$(q "SELECT Id FROM Group WHERE Type='Queue' AND DeveloperName='$VOICE_QUEUE_DEVNAME'" Id)
  need "published agent" "$AGENT_BOT_ID"; need "voice queue" "$VOICE_QUEUE_ID"
  render flows/Alcon_TechServices_Inbound_Voice.flow-meta.xml
  sf project deploy start --target-org "$TARGET_ORG" --source-dir "$SRC/flows/Alcon_TechServices_Inbound_Voice.flow-meta.xml" --wait 15
  restore_all
fi

# ---------------------------------------------------------------------------
if run 6 || run supervisor; then
  log "Phase 6: supervisor configuration"
  export SUPERVISOR_USERNAME="$REP_USERNAME" VOICE_QUEUE_DEVNAME
  render omniSupervisorConfigs/Alcon_Technical_Services_Supervisor.omniSupervisorConfig-meta.xml
  sf project deploy start --target-org "$TARGET_ORG" --source-dir "$SRC/omniSupervisorConfigs" --wait 15
  restore_all
fi

# ---------------------------------------------------------------------------
if run 7 || run data; then
  log "Phase 7: demo data"
  sf apex run --target-org "$TARGET_ORG" --file "$ROOT/scripts/apex/load_alcon_demo_data.apex"
fi

log "Done. Continue with the manual steps in README.md (section 5)."
