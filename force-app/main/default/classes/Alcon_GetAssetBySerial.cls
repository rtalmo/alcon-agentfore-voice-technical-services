public without sharing class Alcon_GetAssetBySerial {
    public class Input {
        @InvocableVariable(label='Serial Number' description='Serial number of the Alcon system as spoken by the caller' required=true)
        public String serialNumber;
    }
    @InvocableMethod(label='Alcon Get Equipment By Serial' description='Fallback lookup: returns the Alcon system, facility, latest diagnostic and approved steps for a serial number.')
    public static List<Alcon_IdentifyCaller.Output> run(List<Input> inputs) {
        List<Alcon_IdentifyCaller.Output> res = new List<Alcon_IdentifyCaller.Output>();
        for (Input i : inputs) res.add(Alcon_IdentifyCaller.toOutput(Alcon_TechServicesService.forSerial(i.serialNumber)));
        return res;
    }
}