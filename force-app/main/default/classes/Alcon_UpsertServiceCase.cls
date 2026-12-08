public without sharing class Alcon_UpsertServiceCase {
    public class Input {
        @InvocableVariable(label='Contact Id') public String contactId;
        @InvocableVariable(label='Facility Account Id') public String accountId;
        @InvocableVariable(label='Asset Id') public String assetId;
        @InvocableVariable(label='Escalation Reason' description='Unresolved Fault, Onsite Visit, Loaner Unit, Contract Renewal, Software Update, Safety or Complaint, or Caller Request')
        public String escalationReason;
        @InvocableVariable(label='Troubleshooting Summary' description='Steps attempted and their outcomes')
        public String troubleshootingSummary;
        @InvocableVariable(label='Potential Patient Safety Event' description='True if the caller reported anything that could be a patient-safety event or product complaint')
        public Boolean safetyEvent;
        @InvocableVariable(label='Caller Request' description='Short summary of what the caller said or asked for')
        public String callerRequest;
    }
    public class Output {
        @InvocableVariable public String caseId;
        @InvocableVariable public String caseNumber;
        @InvocableVariable public String caseNumberSpoken;
        @InvocableVariable public String priority;
    }
    @InvocableMethod(label='Alcon Create Or Update Service Case' description='Creates a service case for Field Service Engineering, or updates the open case for the same system, with full call context.')
    public static List<Output> run(List<Input> inputs) {
        List<Output> res = new List<Output>();
        for (Input i : inputs) {
            Case c = Alcon_TechServicesService.upsertCase(i.contactId, i.accountId, i.assetId, i.escalationReason,
                                                          i.troubleshootingSummary, i.safetyEvent, i.callerRequest);
            Output o = new Output();
            o.caseId = c.Id; o.caseNumber = c.CaseNumber; o.priority = c.Priority;
            o.caseNumberSpoken = Alcon_TechServicesService.spell(String.valueOf(Integer.valueOf(c.CaseNumber)));
            res.add(o);
        }
        return res;
    }
}