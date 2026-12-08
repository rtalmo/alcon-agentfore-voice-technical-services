// =====================================================================
// Alcon Technical Services demo data - idempotent.
// Creates anything missing, resets demo state, closes open demo cases.
// Re-run before each demo to reset.
// EDIT THIS: the mobile number you will place test calls from.
String CALLER_MOBILE = '(858) 382-3365';
// =====================================================================
Date t = Date.today();

Account upsertAccount(String name, String phone, String city, String stateCode) {
    List<Account> found = [SELECT Id FROM Account WHERE Name = :name LIMIT 1];
    Account a = found.isEmpty() ? new Account(Name = name) : found[0];
    a.Phone = phone; a.Industry = 'Healthcare'; a.BillingCity = city;
    try { a.put('BillingCountryCode', 'US'); a.put('BillingStateCode', stateCode); }
    catch (Exception e) { a.BillingCountry = 'United States'; a.BillingState = stateCode; }
    upsert a;
    return a;
}
Contact upsertContact(String first, String last, Id accountId, String title, String phone, String mobile) {
    List<Contact> found = [SELECT Id FROM Contact WHERE FirstName = :first AND LastName = :last LIMIT 1];
    Contact c = found.isEmpty() ? new Contact(FirstName = first, LastName = last) : found[0];
    c.AccountId = accountId; c.Title = title;
    if (phone != null) c.Phone = phone;
    if (mobile != null) c.MobilePhone = mobile;
    upsert c;
    return c;
}
Asset upsertAsset(String serial, String name, Id accountId, Id contactId, String status, String location,
                  String sw, Boolean updateAvail, Integer contractDays, String warranty, Integer ageYears) {
    List<Asset> found = [SELECT Id FROM Asset WHERE SerialNumber = :serial LIMIT 1];
    Asset a = found.isEmpty() ? new Asset(SerialNumber = serial) : found[0];
    a.Name = name; a.AccountId = accountId; a.ContactId = contactId; a.Status = status;
    a.System_Location__c = location; a.Software_Version__c = sw; a.Software_Update_Available__c = updateAvail;
    a.Service_Contract_Expiry__c = Date.today().addDays(contractDays); a.Warranty_Status__c = warranty;
    a.InstallDate = Date.today().addYears(-ageYears);
    upsert a;
    return a;
}

Account mem = upsertAccount('Memorial Hospital ASC', '(617) 555-1001', 'Boston', 'MA');
Account pac = upsertAccount('Pacific Eye Surgery Center', '(415) 555-4000', 'San Francisco', 'CA');

Contact maria = upsertContact('Maria', 'Santos', mem.Id, 'Biomedical Engineer', '6175551001', CALLER_MOBILE);
Contact james = upsertContact('James', 'Okafor', mem.Id, 'Lead Surgical Technician', null, '4155553003');
Contact priya = upsertContact('Priya', 'Sharma', pac.Id, 'Surgical Technician', null, '4155554004');

Asset a1 = upsertAsset('48197', 'Centurion Vision System - OR 2', mem.Id, maria.Id, 'Fault - Fluidics', 'Operating Room 2', '3.2.1', false, 240, 'Active', 3);
Asset a2 = upsertAsset('48201', 'Centurion Vision System - OR 1', mem.Id, james.Id, 'Operational', 'Operating Room 1', '3.2.1', false, 300, 'Active', 2);
Asset a3 = upsertAsset('48205', 'Centurion Vision System - Backup', mem.Id, maria.Id, 'Service Contract Expiring', 'Equipment Bay', '3.2.1', false, 21, 'Expiring', 5);
Asset a4 = upsertAsset('48210', 'Centurion Vision System - OR A', pac.Id, priya.Id, 'Software Update Needed', 'Operating Room A', '3.1.4', true, 180, 'Active', 4);
List<Asset> assets = new List<Asset>{a1, a2, a3, a4};

delete [SELECT Id FROM Machine_Diagnostic__c WHERE Asset__c IN :assets];
DateTime morning = DateTime.newInstance(t, Time.newInstance(6, 42, 0, 0));
insert new List<Machine_Diagnostic__c>{
  new Machine_Diagnostic__c(Name='DIAG-48197 FL-205', Asset__c=a1.Id, Error_Code__c='FL-205 Fluidics Manifold Pressure Fault', Severity__c='High', Last_Self_Test_Result__c='Fail', Last_Self_Test_Timestamp__c=morning),
  new Machine_Diagnostic__c(Name='DIAG-48201 Self-Test OK', Asset__c=a2.Id, Error_Code__c='None', Severity__c='None', Last_Self_Test_Result__c='Pass', Last_Self_Test_Timestamp__c=morning.addMinutes(-20)),
  new Machine_Diagnostic__c(Name='DIAG-48205 Self-Test OK', Asset__c=a3.Id, Error_Code__c='None', Severity__c='None', Last_Self_Test_Result__c='Pass', Last_Self_Test_Timestamp__c=morning.addDays(-1)),
  new Machine_Diagnostic__c(Name='DIAG-48210 SW-110', Asset__c=a4.Id, Error_Code__c='SW-110 Software Update Available', Severity__c='Advisory', Last_Self_Test_Result__c='Pass', Last_Self_Test_Timestamp__c=morning.addMinutes(-5))
};

List<Case> openCases = [SELECT Id FROM Case WHERE Equipment_Asset__c IN :assets AND IsClosed = false];
for (Case c : openCases) c.Status = 'Closed';
update openCases;
System.debug('ALCON DEMO DATA LOADED');
