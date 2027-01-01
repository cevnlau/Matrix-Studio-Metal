import Foundation
struct TraceSnapshot:Codable {
    var sheet:Sheet
    let values:[Int:[Float]]
    init(_ model:Sheet,_ frame:Frame){
        sheet=model
        sheet.groups=nil;sheet.plots=nil;sheet.traceReports=nil
        sheet.lossState=nil;sheet.validationBinding=nil;sheet.schedule=nil
        values=frame.values
    }
}
