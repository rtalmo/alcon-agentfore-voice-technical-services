public without sharing class Alcon_IdentifyCaller {
    public class Input {
        @InvocableVariable(label='Routable Id' description='VoiceCall or MessagingSession id for the current call')
        public String routableId;
        @InvocableVariable(label='Phone Number' description='Caller phone number if known')
        public String phoneNumber;
        @InvocableVariable(label='Contact Id' description='Contact id if already matched by the channel')
        public String contactId;
    }
    public class Output {
        @InvocableVariable public Boolean found;
        @InvocableVariable public String contactId;
        @InvocableVariable public String contactFirstName;
        @InvocableVariable public String contactName;
        @InvocableVariable public String facilityId;
        @InvocableVariable public String facilityName;
        @InvocableVariable public String assetId;
        @InvocableVariable public String model;
        @InvocableVariable public String serialSpoken;
        @InvocableVariable public String location;
        @InvocableVariable public String softwareVersion;
        @InvocableVariable public String contractStatus;
        @InvocableVariable public String contractExpiry;
        @InvocableVariable public String errorCode;
        @InvocableVariable public String severity;
        @InvocableVariable public String selfTestResult;
        @InvocableVariable public String troubleshootingSteps;
        @InvocableVariable public String otherEquipment;
        @InvocableVariable public String briefing;
    }
    @InvocableMethod(label='Alcon Identify Caller And Equipment' description='Identifies the caller by phone number and returns their facility, priority Alcon system, latest diagnostic, service contract status and approved troubleshooting steps.')
    public static List<Output> run(List<Input> inputs) {
        List<Output> res = new List<Output>();
        for (Input i : inputs) {
            String phone = String.isNotBlank(i.phoneNumber) ? i.phoneNumber : Alcon_TechServicesService.phoneFromRoutable(i.routableId);
            Contact c = Alcon_TechServicesService.findContact(i.contactId, phone);
            res.add(toOutput(Alcon_TechServicesService.forContact(c)));
        }
        return res;
    }
    public static Output toOutput(Alcon_TechServicesService.EquipmentContext x) {
        Output o = new Output();
        o.found = x.found; o.contactId = x.contactId; o.contactFirstName = x.contactFirstName; o.contactName = x.contactName;
        o.facilityId = x.facilityId; o.facilityName = x.facilityName; o.assetId = x.assetId; o.model = x.model;
        o.serialSpoken = x.serialSpoken; o.location = x.location; o.softwareVersion = x.softwareVersion;
        o.contractStatus = x.contractStatus; o.contractExpiry = x.contractExpiry; o.errorCode = x.errorCode;
        o.severity = x.severity; o.selfTestResult = x.selfTestResult; o.troubleshootingSteps = x.troubleshootingSteps;
        o.otherEquipment = x.otherEquipment; o.briefing = x.briefing;
        return o;
    }
}