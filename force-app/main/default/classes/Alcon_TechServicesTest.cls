@IsTest
private class Alcon_TechServicesTest {
    @TestSetup static void setup() {
        Account acc = new Account(Name = 'Test ASC');
        insert acc;
        Contact c = new Contact(FirstName = 'Test', LastName = 'Tech', AccountId = acc.Id, MobilePhone = '(858) 555-0101');
        insert c;
        Asset ok = new Asset(Name = 'Centurion Vision System - OR 1', SerialNumber = '90001', AccountId = acc.Id, ContactId = c.Id,
                             Software_Version__c = '3.2.1', Service_Contract_Expiry__c = Date.today().addDays(200));
        Asset bad = new Asset(Name = 'Centurion Vision System - OR 2', SerialNumber = '90002', AccountId = acc.Id,
                              Software_Version__c = '3.2.1', Service_Contract_Expiry__c = Date.today().addDays(10));
        insert new List<Asset>{ok, bad};
        insert new List<Machine_Diagnostic__c>{
            new Machine_Diagnostic__c(Asset__c = ok.Id, Error_Code__c = 'None', Severity__c = 'None', Last_Self_Test_Result__c = 'Pass', Last_Self_Test_Timestamp__c = DateTime.now()),
            new Machine_Diagnostic__c(Asset__c = bad.Id, Error_Code__c = 'FL-205 Fluidics Manifold Pressure Fault', Severity__c = 'High', Last_Self_Test_Result__c = 'Fail', Last_Self_Test_Timestamp__c = DateTime.now())
        };
    }

    @IsTest static void identifiesCallerAndPrioritisesFault() {
        Alcon_IdentifyCaller.Input i = new Alcon_IdentifyCaller.Input();
        i.phoneNumber = '+1 858 555 0101';
        Alcon_IdentifyCaller.Output o = Alcon_IdentifyCaller.run(new List<Alcon_IdentifyCaller.Input>{i})[0];
        System.assertEquals(true, o.found);
        System.assertEquals([SELECT Name FROM Contact WHERE LastName = 'Tech' LIMIT 1].Name, o.contactName); // locale-independent
        System.assertEquals('9-0-0-0-2', o.serialSpoken);
        System.assert(o.errorCode.startsWith('FL-205'));
        System.assert(o.troubleshootingSteps.contains('Re-seat the fluidics manifold'));
        System.assertEquals('Expiring within 30 days', o.contractStatus);
        System.assert(o.otherEquipment.contains('90001'));
    }

    @IsTest static void unknownCaller() {
        Alcon_IdentifyCaller.Input i = new Alcon_IdentifyCaller.Input();
        i.phoneNumber = '2125550000';
        i.routableId = 'not-an-id';
        Alcon_IdentifyCaller.Output o = Alcon_IdentifyCaller.run(new List<Alcon_IdentifyCaller.Input>{i})[0];
        System.assertEquals(false, o.found);
        System.assertEquals(null, Alcon_TechServicesService.phoneFromRoutable(null));
    }

    @IsTest static void serialLookup() {
        Alcon_GetAssetBySerial.Input i = new Alcon_GetAssetBySerial.Input();
        i.serialNumber = '9 0 0 0 1';
        Alcon_IdentifyCaller.Output o = Alcon_GetAssetBySerial.run(new List<Alcon_GetAssetBySerial.Input>{i})[0];
        System.assertEquals(true, o.found);
        System.assertEquals('No active fault is reported on this system.', o.troubleshootingSteps);
        i.serialNumber = '11111';
        System.assertEquals(false, Alcon_GetAssetBySerial.run(new List<Alcon_GetAssetBySerial.Input>{i})[0].found);
    }

    @IsTest static void caseCreatedThenReused() {
        Asset bad = [SELECT Id, AccountId FROM Asset WHERE SerialNumber = '90002'];
        Contact c = [SELECT Id FROM Contact LIMIT 1];
        Alcon_UpsertServiceCase.Input i = new Alcon_UpsertServiceCase.Input();
        i.contactId = c.Id; i.accountId = bad.AccountId; i.assetId = bad.Id;
        i.escalationReason = 'fault still there'; i.troubleshootingSummary = 'Re-seated manifold, checked tubing, self-test failed';
        Alcon_UpsertServiceCase.Output o1 = Alcon_UpsertServiceCase.run(new List<Alcon_UpsertServiceCase.Input>{i})[0];
        System.assertEquals('High', o1.priority);
        i.safetyEvent = true; i.callerRequest = 'patient was affected';
        Alcon_UpsertServiceCase.Output o2 = Alcon_UpsertServiceCase.run(new List<Alcon_UpsertServiceCase.Input>{i})[0];
        System.assertEquals(o1.caseId, o2.caseId);
        Case k = [SELECT AssetId, Machine_Diagnostic__c, Machine_Diagnostic__r.Error_Code__c, Potential_Patient_Safety_Event__c, Escalation_Reason__c, Subject, Troubleshooting_Summary__c FROM Case WHERE Id = :o1.caseId];
        System.assertEquals(bad.Id, k.AssetId);
        System.assert(k.Machine_Diagnostic__r.Error_Code__c.startsWith('FL-205'));
        System.assert(k.Potential_Patient_Safety_Event__c);
        System.assertEquals('Safety or Complaint', k.Escalation_Reason__c);
        System.assert(k.Subject.startsWith('POTENTIAL SAFETY EVENT'));
        System.assert(k.Troubleshooting_Summary__c.contains('\n'));
    }

    @IsTest static void stepsAndReasons() {
        System.assert(Alcon_TechServicesService.stepsFor('SW-110 x').contains('Field Service Engineer'));
        System.assert(Alcon_TechServicesService.stepsFor('ZZ-1').contains('no approved'));
        Asset ok = [SELECT Id FROM Asset WHERE SerialNumber = '90001'];
        for (String r : new List<String>{'loaner please', 'onsite visit', 'renew contract', 'software update', 'something else', 'Contract Renewal'}) {
            Alcon_UpsertServiceCase.Input i = new Alcon_UpsertServiceCase.Input();
            i.assetId = ok.Id; i.escalationReason = r;
            Alcon_UpsertServiceCase.run(new List<Alcon_UpsertServiceCase.Input>{i});
        }
        System.assertEquals(1, [SELECT COUNT() FROM Case WHERE Equipment_Asset__c = :ok.Id]);
    }

    @IsTest static void callLinkIsSafe() {
        Case k = new Case(Subject = 't'); insert k;
        Contact c = [SELECT Id FROM Contact LIMIT 1];
        Alcon_TechServicesService.linkCurrentCall(k.Id, c.Id);
        Alcon_TechServicesService.linkCurrentCall(k.Id, null);
        System.assertNotEquals(null, k.Id);
    }
}
