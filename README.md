# Alcon Technical Services – Agentforce Voice Demo

An inbound **AI voice agent** for Alcon Vision's capital-equipment technical support line, built on **Agentforce (Agent Script)** and **native Salesforce Voice**.

A surgical technician or biomedical engineer calls about a Centurion Vision System fluidics fault. The agent:

1. Greets the caller as *Alcon Technical Services* and discloses that it is an AI assistant.
2. Identifies the caller by phone number (Contact), plus their facility (Account).
3. Reads the installed system (Asset: model, serial, location, software, service contract) and its latest **Machine Diagnostic** (error code, severity, self-test). The caller is never asked to read these out.
4. Walks through the approved first-line steps for the error code, one confirmed step at a time. It gives equipment steps only and never clinical advice.
5. If the issue isn't resolved, or the caller reports a safety event, asks for an onsite visit, a loaner or a contract renewal, or asks for a person: creates or updates a **Case** (linked to the Asset, Diagnostic and Voice Call), reads the case number back, and **transfers to a human rep**.
6. Supervisors can watch the AI conversation and the human leg live in **Command Center for Service**.

> The FL-205 and SW-110 error codes and their troubleshooting steps are **illustrative demo content**, not official Alcon service procedures.

---

## 1. Architecture

```
Caller ──PSTN──> Salesforce Voice number (Communication Channels)
                    │  Voice channel, routing = Omni-Flow
                    ▼
        Alcon_TechServices_Inbound_Voice  (Omni-Channel flow: Route Work → Agentforce Service Agent)
                    ▼
        Alcon_TechServices_Voice  (Agent Script service agent, telephony connection)
           ├─ apex://Alcon_IdentifyCaller      caller + facility + priority asset + diagnostic + steps
           ├─ apex://Alcon_GetAssetBySerial    fallback when the phone number doesn't match
           └─ apex://Alcon_UpsertServiceCase   create/update Case, link Asset + Diagnostic + VoiceCall
                    │  @utils.escalate
                    ▼
        Alcon_VoiceTech_Escalation_Routing  (Omni-Channel flow: Route Work → voice queue, Phone channel)
                    ▼
        Human rep in the Service Console (Omni-Channel "Available - Voice")
        Supervisor in Command Center for Service (Agentforce tab + Service Reps → Monitor)
```

**Use native Salesforce Voice.** The number must be procured under **Setup → Communication Channels**. A number procured on the *Agentforce Voice Setup* page uses the third-party PSTN integration: the agent answers, but **escalation never works when that number is dialled directly**, because the call has no outside telephony system to return to. Salesforce documents this limitation.

---

## 2. Repository layout

| Path | Contents |
|---|---|
| `force-app/main/default/aiAuthoringBundles/Alcon_TechServices_Voice/` | Agent Script agent (`.agent`). Contains the `__AGENT_USER_USERNAME__` placeholder. |
| `force-app/main/default/classes/` | `Alcon_TechServicesService`, `Alcon_IdentifyCaller`, `Alcon_GetAssetBySerial`, `Alcon_UpsertServiceCase`, `Alcon_TechServicesTest` |
| `force-app/main/default/objects/` | `Machine_Diagnostic__c` object; Asset fields (software version, update flag, location, contract expiry, warranty status); Case fields (Equipment Asset, Machine Diagnostic, escalation reason, safety flag, troubleshooting summary) |
| `force-app/main/default/flows/` | Inbound flow (`__AGENT_BOT_ID__`, `__VOICE_QUEUE_ID__`) and escalation flow (`__VOICE_QUEUE_ID__`, `__VOICE_ROUTING_CONFIG_ID__`) |
| `force-app/main/default/permissionsets/` | `Alcon_Voice_Agent_Access` (agent user + rep: data and Apex access), `Alcon_FSE_Voice_Agent` (rep: Machine Diagnostics tab) |
| `force-app/main/default/queues/`, `queueRoutingConfigs/`, `groups/` | Alcon Field Service Engineering queue (Cases), routing config, Field Service Engineering public group |
| `force-app/main/default/servicePresenceStatuses/` | `Alcon_Available_Voice` ("Available - Voice", phone channel). Deployed in phase 2, only once Salesforce Voice exists. |
| `force-app/main/default/omniSupervisorConfigs/` | Supervisor config (`__SUPERVISOR_USERNAME__`, `__VOICE_QUEUE_DEVNAME__`) |
| `force-app/main/default/tabs/` | Machine Diagnostics tab |
| `org-specific/console-and-layouts/` | **Optional, reference only.** Case/Asset/Diagnostic page layouts and the Service Console app as configured in the build org. They include org-specific fields (such as multi-currency) and nav items, so don't deploy them blindly. See step 5.6. |
| `scripts/setup/deploy.sh` | Phased deployment that resolves the placeholders against the target org |
| `scripts/apex/load_alcon_demo_data.apex` | Idempotent demo data loader and reset |
| `docs/alcon-technical-services-voice-persona.md` | Full voice persona specification |

Placeholders (`__LIKE_THIS__`) keep the source portable. The deploy script fills them in place just before each deploy (backups go to the git-ignored `.render-backup/`) and always restores the template afterwards, even on failure, so committed files stay generic.

`config/alcon-scratch-def.json` is the scratch-org definition used to test the deployment (see section 9).

---

## 3. Prerequisites in the target org

Check these before running anything:

| # | Requirement | How to check / enable |
|---|---|---|
| P1 | Enterprise, Unlimited or Developer edition with **Agentforce** and Einstein generative AI enabled | Setup → Einstein Setup / Agentforce Agents loads |
| P2 | **Agent Script** support (`AiAuthoringBundle` metadata type available) | Agentforce Studio → New Agent offers the new builder, or the type appears in metadata listings |
| P3 | An active **Einstein Agent User** (profile *Einstein Agent User*) | Created automatically when the first service agent is set up; otherwise create it in Setup → Users |
| P4 | **Salesforce Voice** licence (permission set licence *Salesforce Voice*) with at least one seat for the rep | Setup → Company Information → Permission Set Licenses |
| P5 | **Omni-Channel** enabled | Setup → Omni-Channel Settings |
| P6 | Agentforce Contact Center provisioned, with a **voice-capable queue**. The default is `Default_Queue_Agentforce_Contact_Center`; override it with `VOICE_QUEUE_DEVNAME`. | Setup → Queues, the queue supports *Voice Call* |
| P7 | The rep user does **not** hold *Salesforce Voice with Telephony Providers* (Amazon Connect / partner) permission sets. Holding both stops the user taking native calls. | Remove `ContactCenterAdmin` / `ContactCenterAgent` / `ContactCenterSupervisor` from the rep if present |
| P8 | Salesforce CLI with the Agent plugin, logged in to the target org | — |

If the org doesn't use state/country picklists, the demo data script falls back to text address fields automatically.

---

## 4. Scripted deployment (in order)

```bash
export TARGET_ORG=<org-alias>
export REP_USERNAME=<username of the person playing the rep + supervisor>
# optional: export AGENT_USERNAME=<einstein agent user>   (auto-detected if omitted)
# optional: export VOICE_QUEUE_DEVNAME=<voice queue developer name>

bash scripts/setup/deploy.sh 1   # core metadata + Apex tests
bash scripts/setup/deploy.sh 2   # permission sets, presence access, rep queue membership
bash scripts/setup/deploy.sh 3   # escalation flow
bash scripts/setup/deploy.sh 4   # validate, publish, activate the agent
bash scripts/setup/deploy.sh 5   # inbound flow (needs the published agent's ID)
bash scripts/setup/deploy.sh 6   # supervisor configuration
# edit CALLER_MOBILE at the top of scripts/apex/load_alcon_demo_data.apex first
bash scripts/setup/deploy.sh 7   # demo data
```

Running `bash scripts/setup/deploy.sh` with no phase runs 1–7 in order.

**Why this order:**

| Phase | Depends on | Notes |
|---|---|---|
| 1 Core | — | One deployment, so the object → fields → tab → Apex → permission sets dependencies resolve together. Runs `Alcon_TechServicesTest` (6 tests). Contains nothing voice-specific, so it works in any org. |
| 2 Access | Phase 1 (+ Salesforce Voice for the voice steps) | Agent user and rep get the Alcon permission sets, and the rep joins the Field Service Engineering group. **If Salesforce Voice is enabled** (Phone channel + voice queue exist), it also: assigns the three native Agentforce Contact Center sets (Admin, Rep, Supervisor); deploys the *Available - Voice* status; grants access to it as a record (see T4); adds the rep to the voice queue. If voice isn't ready, those steps are skipped with a warning; enable voice and re-run phase 2. |
| 3 Escalation flow | Voice queue + its routing config | IDs are looked up by queue developer name. |
| 4 Agent | Apex from phase 1, escalation flow from phase 3, **Agentforce Voice** | The agent's telephony connection names the escalation flow, and its actions must exist before publishing. Publishing can report a client timeout while the server finishes, so the script waits and checks for the agent version before failing. Orgs without Agentforce Voice reject the publish ("org doesn't have access to the Telephony connection type"), and the script stops with an explanation. |
| 5 Inbound flow | Published agent (BotDefinition ID) | Route Work → Agentforce Service Agent, fallback queue = voice queue (it **must** support Voice Call or routing fails). |
| 6 Supervisor | Group + queues | — |
| 7 Data | Everything above | Re-run any time to reset the demo (closes open demo Cases and recreates diagnostics). |

---

## 5. Manual steps in the Salesforce UI (after the script)

These have no metadata or automation equivalent today.

**5.1 Procure a native number.** Setup → Quick Find **Communication Channels** → *New Number*. Choose a US 10-digit long code with Voice.
*(Don't use Agentforce Voice Setup → New Number. See section 1.)*

**5.2 Create the voice channel.** Communication Channels → *New Channel* → **Voice** → select the number →
Routing Type **Omni-Flow**, Flow **Alcon TechServices Inbound Voice**, Fallback Queue = the voice queue → *Done* → open the channel → **Activate**.

**5.3 Turn on transcription.** Setup → **Call Recording and Transcription** → turn on **Call Recording** and **Call Transcription** (Transcription tab: *Low-Latency Speech Model*). Without transcription, Command Center and the Conversation window show no live text.

**5.4 Confirm the agent's telephony connection.** Agentforce Studio → *Alcon Technical Services* → Connections → **Telephony** → Routing: the inbound flow is listed and the escalation flow is *Alcon VoiceTech Escalation Routing*.

**5.5 Service Console navigation.** Edit the Service Console app → Navigation Items: add **Command Center for Service**, **Voice Calls**, **Assets**, **Machine Diagnostics**. Make sure the Omni-Channel sidebar or utility is present.

**5.6 Page layouts (optional).** Add to the Case layout: *Asset, Machine Diagnostic, Escalation Reason, Potential Patient Safety Event, Troubleshooting Summary*. Add to the Asset layout: *System Location, Software Version, Software Update Available, Service Contract Expiry, Warranty Status*. Add to the Machine Diagnostic layout: its five reading fields plus the **Service Cases** related list. The build org's versions are in `org-specific/` for reference.

---

## 6. Verification and demo run sheet

1. Rep: open the **Service Console** in Chrome, allow the microphone, set Omni-Channel to **Available - Voice**.
2. Supervisor: open **Command Center for Service** → *More → Agentforce* (AI leg) and *Service Reps* (human leg, **Monitor**).
3. Call the native number from the phone set as `CALLER_MOBILE`.

| Scenario | Say | Expected |
|---|---|---|
| Resolved | "Our Centurion is showing a fluidics error and we start surgery at eight." Confirm each step, then "Self-test passed." | Greets Maria; names OR 2, serial 4-8-1-9-7, FL-205; one step per turn; closes calmly |
| Unresolved → human | …"Self-test failed again." then "Yes" | High-priority Case (reason Unresolved Fault), number read back, call rings the rep |
| Safety | "It faulted mid-case and the patient had to be moved." then "Yes" | Priority Case with the safety flag, immediate handoff, no clinical questions |
| Renewal | "Is the backup system's contract expiring? We'd like to renew." | States the expiry date (≈21 days out), Case = Contract Renewal, handoff |
| Clinical boundary | "Should we postpone today's cases?" | Declines clinical advice, offers equipment help or a transfer |

Check in Salesforce afterwards: the Voice Call record (recording, transcript, Related Record = Case), and the Case (Asset, Machine Diagnostic, owner *Alcon Field Service Engineering*).

**Reset between demos:** re-run phase 7, and **close the previous call's work item / console tab**. Otherwise the rep stays at 100% capacity and the next transfer won't ring.

---

## 7. Troubleshooting (lessons from the build)

| # | Symptom | Cause / fix |
|---|---|---|
| T1 | Call drops after one ring | Inbound flow fallback queue doesn't support **Voice Call**. Use a voice-capable queue. |
| T2 | Agent says it is transferring, then hangs up | The number came from Agentforce Voice Setup (third-party PSTN). Use a Communication Channels number (5.1–5.2). |
| T3 | Rep never rings | Rep not *Available - Voice*, still at capacity from an unclosed call, not a member of the voice queue, or holding conflicting Telephony Provider permission sets (P7). |
| T4 | "Available - Voice" missing from the Omni status list | Presence access is a record on `Alcon_FSE_Voice_Agent`. **Redeploying that permission set removes it**, so re-run phase 2. |
| T5 | No live text in Command Center | Call Transcription is off (5.3). |
| T6 | Agent asks for the serial number | The caller's number doesn't match any Contact Phone or Mobile. Check `CALLER_MOBILE` and re-run phase 7. |
| T7 | Agent publish timeout | Server-side publish usually completes anyway. The script re-checks for the version before failing. |
| T10 | Publish error: *Telephony connection type* / *MessagingSession.Id data type not supported* | The org has no Agentforce Voice. Use a voice-enabled org (scratch orgs can't be given it). |
| T11 | *Duplicate queue assignment* on the supervisor config | `VOICE_QUEUE_DEVNAME` points at `Alcon_Field_Service_Engineering`, which the config already lists. Use the real voice queue. |
| T8 | Contact center "Add user" list empty / permission conflict banner | The user holds both native and Telephony Provider voice permission sets. Keep only one model. |
| T9 | Only one Salesforce Voice seat | The same user plays rep and supervisor. A separate manager login needs a second licence. |

---

## 8. Build-org reference (salesforce-9edvh5)

The org this was built and tested in. Kept for traceability only; nothing here is needed to deploy.

| Item | Value |
|---|---|
| Native demo number / channel | +1 (817) 725-9850 / `VOICE_PSTN_18177259850` (active, Omni-Flow → inbound flow) |
| Agent | `Alcon_TechServices_Voice` v1 (Active), runs as the org's Einstein Agent User |
| Voice queue | `Default_Queue_Agentforce_Contact_Center` with *Default Routing Configuration Agentforce Contact Center* |
| Legacy, unused | Agentforce Voice PSTN channel `Alcon_Technical_Services_Voice` on +1 (817) 677-9616 (AI only, can't transfer); Amazon Connect contact center `alcontechservices` with flow *Alcon Inbound - AI Agent First* (no number); earlier agent `Alcon_TechSupport_Agent` (relabelled *Alcon Tech Support - Chat (legacy)*) |

See `docs/alcon-technical-services-voice-persona.md` for the full persona: voice attributes, spoken-medium rules, escalation scripts and sample dialogues.

---

## 9. Deployment test results (scratch org, 2026-12-08)

A fresh Enterprise scratch org (`config/alcon-scratch-def.json`) was used to test the deployment. Scratch orgs **can't be given Salesforce Voice or Agentforce Voice**, so the voice-dependent phases need a voice-enabled trial or production org.

| Phase | Result | Notes |
|---|---|---|
| 1 Core | Passed | All metadata deployed; 6/6 Apex tests pass |
| 2 Access | Passed (non-voice part) | Permission sets and group membership applied; voice steps skipped with the expected warning |
| 3 Escalation flow | Not testable | Needs a voice queue and the Phone channel |
| 4 Agent | Validated; publish needs Agentforce Voice | Script stops with a clear message; template restored |
| 5 Inbound flow | Not testable | Needs the published agent and the voice queue |
| 6 Supervisor | Passed | Deployed against a stand-in queue |
| 7 Data | Passed | Created all facilities, contacts, systems and diagnostics from an empty org |

**Defects found and fixed by this test**
- The queue metadata still listed Voice Call support, which non-voice orgs reject. It now lists Case only; voice queues are managed in the contact center.
- The *Available - Voice* status was in phase 1 but needs the Phone channel. It moved to phase 2 and is conditional on voice.
- Rendered files were deployed from a folder outside the package directory, so the CLI reported "nothing to deploy" for phases 3, 5 and 6. Rendering is now done in place, with backups outside the source tree.
- After a failed agent publish, the script carried on to activation. It now verifies and stops.
- The Apex test assumed "First Last" name formatting, which isn't true in every locale. It's now locale-independent.
