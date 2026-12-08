/**
 * Shared logic for the Alcon Technical Services voice agent.
 * Runs without sharing so the Einstein Agent User can read demo equipment data.
 */
public without sharing class Alcon_TechServicesService {

    public class EquipmentContext {
        public Boolean found = false;
        public String contactId, contactFirstName, contactName, facilityId, facilityName;
        public String assetId, model, serialNumber, serialSpoken, location, softwareVersion;
        public Boolean updateAvailable = false;
        public String contractExpiry, contractStatus;
        public Integer contractDaysRemaining;
        public String errorCode, severity, selfTestResult, selfTestTime;
        public String troubleshootingSteps, otherEquipment, briefing;
    }

    // ---------- approved first-line steps (operational only, no clinical advice) ----------
    public static String stepsFor(String errorCode) {
        String code = String.isBlank(errorCode) ? '' : errorCode.toUpperCase();
        if (code.startsWith('FL-205')) {
            return 'Step 1: Re-seat the fluidics manifold. Remove the fluidics cassette from the console and re-insert it firmly until it clicks into place. '
                 + 'Step 2: Check the tubing connections. Confirm the irrigation and aspiration lines are fully seated at the cassette and the handpiece, with no kinks or visible leaks. '
                 + 'Step 3: Re-run the system self-test from the console and wait for the result.';
        }
        if (code.startsWith('SW-')) {
            return 'No caller troubleshooting is required. Software updates are installed by an Alcon Field Service Engineer. Offer to open a case and connect the caller to schedule the update.';
        }
        if (code == '' || code == 'NONE') {
            return 'No active fault is reported on this system.';
        }
        return 'There are no approved caller steps for this error code. Open a case and connect the caller to Field Service Engineering.';
    }

    // ---------- caller resolution ----------
    public static String digits(String s) {
        return s == null ? '' : s.replaceAll('[^0-9]', '');
    }

    public static String last10(String s) {
        String d = digits(s);
        return d.length() > 10 ? d.substring(d.length() - 10) : d;
    }

    /** Resolve the caller's phone number from a VoiceCall or MessagingSession id. */
    public static String phoneFromRoutable(String routableId) {
        if (String.isBlank(routableId)) return null;
        Id rid;
        try { rid = Id.valueOf(routableId); } catch (Exception e) { return null; }
        String objName = rid.getSObjectType().getDescribe().getName();
        try {
            if (objName == 'VoiceCall') {
                List<SObject> r = Database.query('SELECT FromPhoneNumber FROM VoiceCall WHERE Id = :rid LIMIT 1');
                return r.isEmpty() ? null : (String) r[0].get('FromPhoneNumber');
            }
            if (objName == 'MessagingSession') {
                List<SObject> r = Database.query('SELECT MessagingEndUser.MessagingPlatformKey FROM MessagingSession WHERE Id = :rid LIMIT 1');
                if (r.isEmpty()) return null;
                SObject eu = r[0].getSObject('MessagingEndUser');
                return eu == null ? null : (String) eu.get('MessagingPlatformKey');
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Alcon caller resolution failed: ' + e.getMessage());
        }
        return null;
    }

    public static Contact findContact(String contactId, String phone) {
        if (String.isNotBlank(contactId)) {
            List<Contact> byId = [SELECT Id, FirstName, Name, AccountId, Account.Name FROM Contact WHERE Id = :contactId LIMIT 1];
            if (!byId.isEmpty()) return byId[0];
        }
        String target = last10(phone);
        if (target.length() < 7) return null;
        String tail = '%' + target.substring(target.length() - 4);
        for (Contact c : [SELECT Id, FirstName, Name, AccountId, Account.Name, Phone, MobilePhone
                          FROM Contact WHERE Phone LIKE :tail OR MobilePhone LIKE :tail LIMIT 200]) {
            if (last10(c.Phone) == target || last10(c.MobilePhone) == target) return c;
        }
        return null;
    }

    // ---------- equipment context ----------
    public static EquipmentContext forContact(Contact c) {
        EquipmentContext ctx = new EquipmentContext();
        if (c == null) {
            ctx.briefing = 'The caller could not be matched to a contact. Ask for the serial number of the system.';
            return ctx;
        }
        ctx.contactId = c.Id; ctx.contactFirstName = c.FirstName; ctx.contactName = c.Name;
        ctx.facilityId = c.AccountId; ctx.facilityName = c.Account == null ? null : c.Account.Name;

        List<Asset> assets = [SELECT Id, Name, SerialNumber, System_Location__c, Software_Version__c, Software_Update_Available__c,
                                     Service_Contract_Expiry__c, Warranty_Status__c, AccountId, Account.Name, ContactId
                              FROM Asset WHERE AccountId = :c.AccountId AND AccountId != null];
        if (assets.isEmpty()) {
            ctx.found = true;
            ctx.briefing = 'Caller ' + c.Name + ' at ' + ctx.facilityName + ' has no Alcon systems on record.';
            return ctx;
        }
        Map<Id, Machine_Diagnostic__c> diag = latestDiagnostics(assets);
        Asset best = pickPriorityAsset(assets, diag, c.Id);
        fill(ctx, best, diag.get(best.Id));
        List<String> others = new List<String>();
        for (Asset a : assets) if (a.Id != best.Id) others.add(a.Name + ' serial ' + a.SerialNumber + ' (' + summarize(a, diag.get(a.Id)) + ')');
        ctx.otherEquipment = others.isEmpty() ? 'None' : String.join(others, '; ');
        ctx.briefing = buildBriefing(ctx);
        return ctx;
    }

    public static EquipmentContext forSerial(String serial) {
        EquipmentContext ctx = new EquipmentContext();
        String s = digits(serial);
        List<Asset> assets = [SELECT Id, Name, SerialNumber, System_Location__c, Software_Version__c, Software_Update_Available__c,
                                     Service_Contract_Expiry__c, Warranty_Status__c, AccountId, Account.Name, ContactId,
                                     Contact.FirstName, Contact.Name
                              FROM Asset WHERE SerialNumber = :s LIMIT 1];
        if (assets.isEmpty()) {
            ctx.briefing = 'No Alcon system was found with serial number ' + spell(s) + '.';
            return ctx;
        }
        Asset a = assets[0];
        ctx.facilityId = a.AccountId; ctx.facilityName = a.Account == null ? null : a.Account.Name;
        ctx.contactId = a.ContactId;
        if (a.Contact != null) { ctx.contactFirstName = a.Contact.FirstName; ctx.contactName = a.Contact.Name; }
        fill(ctx, a, latestDiagnostics(assets).get(a.Id));
        ctx.otherEquipment = 'None';
        ctx.briefing = buildBriefing(ctx);
        return ctx;
    }

    static Map<Id, Machine_Diagnostic__c> latestDiagnostics(List<Asset> assets) {
        Map<Id, Machine_Diagnostic__c> m = new Map<Id, Machine_Diagnostic__c>();
        for (Machine_Diagnostic__c d : [SELECT Asset__c, Error_Code__c, Severity__c, Last_Self_Test_Result__c, Last_Self_Test_Timestamp__c
                                        FROM Machine_Diagnostic__c WHERE Asset__c IN :assets
                                        ORDER BY Last_Self_Test_Timestamp__c DESC NULLS LAST, CreatedDate DESC]) {
            if (!m.containsKey(d.Asset__c)) m.put(d.Asset__c, d);
        }
        return m;
    }

    static Boolean hasFault(Machine_Diagnostic__c d) {
        return d != null && String.isNotBlank(d.Error_Code__c) && d.Error_Code__c != 'None'
            && (d.Severity__c == 'High' || d.Severity__c == 'Critical' || d.Last_Self_Test_Result__c == 'Fail');
    }

    static Integer daysLeft(Asset a) {
        return a.Service_Contract_Expiry__c == null ? null : Date.today().daysBetween(a.Service_Contract_Expiry__c);
    }

    static Asset pickPriorityAsset(List<Asset> assets, Map<Id, Machine_Diagnostic__c> diag, Id contactId) {
        Asset best; Integer bestScore = -1;
        for (Asset a : assets) {
            Integer score = 0;
            if (hasFault(diag.get(a.Id))) score += 100;
            Integer dl = daysLeft(a);
            if (dl != null && dl <= 30) score += 40;
            if (a.Software_Update_Available__c == true) score += 20;
            if (a.ContactId == contactId) score += 5;
            if (score > bestScore) { best = a; bestScore = score; }
        }
        return best;
    }

    static void fill(EquipmentContext ctx, Asset a, Machine_Diagnostic__c d) {
        ctx.found = true;
        ctx.assetId = a.Id;
        ctx.model = a.Name.contains(' - ') ? a.Name.substringBefore(' - ') : a.Name;
        ctx.serialNumber = a.SerialNumber;
        ctx.serialSpoken = spell(a.SerialNumber);
        ctx.location = a.System_Location__c;
        ctx.softwareVersion = a.Software_Version__c;
        ctx.updateAvailable = a.Software_Update_Available__c == true;
        ctx.contractDaysRemaining = daysLeft(a);
        ctx.contractExpiry = a.Service_Contract_Expiry__c == null ? 'not on record'
            : DateTime.newInstance(a.Service_Contract_Expiry__c, Time.newInstance(12, 0, 0, 0)).format('MMMM d, yyyy');
        ctx.contractStatus = ctx.contractDaysRemaining == null ? 'Unknown'
            : (ctx.contractDaysRemaining < 0 ? 'Expired' : (ctx.contractDaysRemaining <= 30 ? 'Expiring within 30 days' : 'Active'));
        ctx.errorCode = d == null || String.isBlank(d.Error_Code__c) ? 'None' : d.Error_Code__c;
        ctx.severity = d == null ? 'None' : d.Severity__c;
        ctx.selfTestResult = d == null ? 'Not available' : d.Last_Self_Test_Result__c;
        ctx.selfTestTime = d == null || d.Last_Self_Test_Timestamp__c == null ? 'unknown time' : d.Last_Self_Test_Timestamp__c.format('h:mm a');
        ctx.troubleshootingSteps = stepsFor(ctx.errorCode);
    }

    static String summarize(Asset a, Machine_Diagnostic__c d) {
        List<String> p = new List<String>();
        p.add(hasFault(d) ? 'active fault ' + d.Error_Code__c : 'no active fault');
        Integer dl = daysLeft(a);
        if (dl != null && dl <= 30) p.add('service contract expires in ' + dl + ' days');
        if (a.Software_Update_Available__c == true) p.add('software update available');
        return String.join(p, ', ');
    }

    static String buildBriefing(EquipmentContext c) {
        String s = (c.contactName == null ? 'Unknown caller' : c.contactName) + ' at ' + c.facilityName + '. '
            + 'Priority system: ' + c.model + ', ' + c.location + ', serial ' + c.serialSpoken
            + ', software ' + c.softwareVersion + (c.updateAvailable ? ' (update available)' : '') + '. '
            + 'Latest diagnostic: ' + c.errorCode + ', severity ' + c.severity + ', last self-test ' + c.selfTestResult + ' at ' + c.selfTestTime + '. '
            + 'Service contract: ' + c.contractStatus + ', expires ' + c.contractExpiry + '.';
        return s;
    }

    public static String spell(String s) {
        if (String.isBlank(s)) return '';
        return String.join(s.split(''), '-');
    }

    // ---------- cases ----------
    public static Case upsertCase(String contactId, String accountId, String assetId, String reason,
                                  String summary, Boolean safety, String callerRequest) {
        Case c;
        if (String.isNotBlank(assetId)) {
            List<Case> open = [SELECT Id, CaseNumber, Subject, ContactId, Troubleshooting_Summary__c, Priority, Potential_Patient_Safety_Event__c FROM Case
                               WHERE Equipment_Asset__c = :assetId AND IsClosed = false ORDER BY CreatedDate DESC LIMIT 1];
            if (!open.isEmpty()) c = open[0];
        }
        Boolean isNew = c == null;
        if (isNew) c = new Case(Origin = 'Phone', Type = 'Problem', Status = 'New');
        if (String.isNotBlank(contactId)) c.ContactId = contactId;
        if (String.isNotBlank(accountId)) c.AccountId = accountId;
        if (String.isNotBlank(assetId)) {
            c.Equipment_Asset__c = assetId;
            c.AssetId = assetId;
            // link the diagnostic that drove this call (most recent reading for the system)
            List<Machine_Diagnostic__c> diag = [SELECT Id FROM Machine_Diagnostic__c WHERE Asset__c = :assetId
                                                ORDER BY Last_Self_Test_Timestamp__c DESC NULLS LAST, CreatedDate DESC LIMIT 1];
            if (!diag.isEmpty()) c.Machine_Diagnostic__c = diag[0].Id;
        }

        if (!isNew && c.Potential_Patient_Safety_Event__c == true) safety = true; // safety flag is sticky on an open case
        String safeReason = normalizeReason(reason, safety);
        c.Escalation_Reason__c = safeReason;
        if (safety == true) c.Potential_Patient_Safety_Event__c = true;
        c.Priority = (safety == true || safeReason == 'Unresolved Fault') ? 'High' : (isNew ? 'Medium' : c.Priority);
        c.Status = 'Escalated';

        String assetName = '';
        if (String.isNotBlank(assetId)) {
            List<Asset> a = [SELECT Name, SerialNumber FROM Asset WHERE Id = :assetId LIMIT 1];
            if (!a.isEmpty()) assetName = a[0].Name + ' (SN ' + a[0].SerialNumber + ')';
        }
        if (isNew) {
            c.Subject = (safety == true ? 'POTENTIAL SAFETY EVENT - ' : '') + safeReason + ' - ' + (assetName == '' ? 'Alcon equipment' : assetName);
        } else if (safety == true && c.Subject != null && !c.Subject.startsWith('POTENTIAL SAFETY EVENT')) {
            c.Subject = 'POTENTIAL SAFETY EVENT - ' + c.Subject;
        }
        String stamp = '[' + DateTime.now().format('yyyy-MM-dd HH:mm') + ' Voice agent] ';
        String entry = stamp + 'Reason: ' + safeReason + '. ' + (String.isBlank(callerRequest) ? '' : 'Caller said: ' + callerRequest + '. ')
                     + (String.isBlank(summary) ? '' : 'Troubleshooting: ' + summary);
        c.Troubleshooting_Summary__c = String.isBlank(c.Troubleshooting_Summary__c) ? entry : c.Troubleshooting_Summary__c + '\n' + entry;
        if (isNew) c.Description = entry;

        List<QueueSobject> q = [SELECT QueueId FROM QueueSobject WHERE SobjectType = 'Case'
                                AND Queue.DeveloperName = 'Alcon_Field_Service_Engineering' LIMIT 1];
        if (!q.isEmpty()) c.OwnerId = q[0].QueueId;
        upsert c;
        linkCurrentCall(c.Id, c.ContactId);
        return [SELECT Id, CaseNumber, Priority FROM Case WHERE Id = :c.Id];
    }

    /** Link the caller's live (or just-ended) voice call to the case so supervisors can jump from case to recording. */
    public static void linkCurrentCall(Id caseId, Id contactId) {
        if (contactId == null) return;
        try {
            Contact ct = [SELECT Phone, MobilePhone FROM Contact WHERE Id = :contactId];
            Set<String> nums = new Set<String>();
            if (String.isNotBlank(ct.Phone)) nums.add(last10(ct.Phone));
            if (String.isNotBlank(ct.MobilePhone)) nums.add(last10(ct.MobilePhone));
            if (nums.isEmpty()) return;
            DateTime since = DateTime.now().addMinutes(-60);
            List<SObject> calls = Database.query('SELECT Id, FromPhoneNumber, RelatedRecordId FROM VoiceCall WHERE CreatedDate >= :since ORDER BY CreatedDate DESC LIMIT 20');
            for (SObject v : calls) {
                if (nums.contains(last10((String) v.get('FromPhoneNumber')))) {
                    if (v.get('RelatedRecordId') == null) { v.put('RelatedRecordId', caseId); update v; }
                    return;
                }
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Alcon call link skipped: ' + e.getMessage());
        }
    }

    static String normalizeReason(String reason, Boolean safety) {
        if (safety == true) return 'Safety or Complaint';
        Set<String> allowed = new Set<String>{'Unresolved Fault','Onsite Visit','Loaner Unit','Contract Renewal','Software Update','Safety or Complaint','Caller Request'};
        if (String.isBlank(reason)) return 'Caller Request';
        for (String a : allowed) if (a.equalsIgnoreCase(reason.trim())) return a;
        String r = reason.toLowerCase();
        if (r.contains('safety') || r.contains('complaint') || r.contains('patient') || r.contains('injur')) return 'Safety or Complaint';
        if (r.contains('loaner') || r.contains('replace')) return 'Loaner Unit';
        if (r.contains('onsite') || r.contains('on-site') || r.contains('visit') || r.contains('engineer')) return 'Onsite Visit';
        if (r.contains('contract') || r.contains('renew') || r.contains('warranty')) return 'Contract Renewal';
        if (r.contains('software') || r.contains('update')) return 'Software Update';
        if (r.contains('fault') || r.contains('unresolved') || r.contains('error') || r.contains('fail')) return 'Unresolved Fault';
        return 'Caller Request';
    }
}
