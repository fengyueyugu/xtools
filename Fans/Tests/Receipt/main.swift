import AppKit

let epoch = Date(timeIntervalSince1970: 100)
func sample(_ rpm:Int, _ target:Int, _ mode:Int, model:String="Mac17,7") -> FanSnapshot {
    FanSnapshot(model:model,custom:true,fans:[FanReading(id:0,rpm:rpm,minimum:2300,maximum:7800,target:target,mode:mode,writable:true)])
}
var receipt = FanReceipt(model:"Mac17,7",fanIDs:[0],targets:[0:7800],minutes:1,now:epoch)
receipt.observe(sample(7800,7800,1,model:"Other"),now:epoch)
receipt.observe(sample(7800,7800,3),now:epoch)
precondition(receipt.targetReadAt == nil && receipt.speedReadAt == nil)
receipt.observe(sample(3200,7799,1),now:epoch.addingTimeInterval(1))
precondition(receipt.targetReadAt == epoch.addingTimeInterval(1) && receipt.speedReadAt == nil)
receipt.observe(sample(7750,7800,1),now:epoch.addingTimeInterval(3))
precondition(receipt.speedReadAt == epoch.addingTimeInterval(3))
var finished = receipt
finished.finish(status:0,output:"已确认恢复系统自动 [XTools:restored=0]",now:epoch.addingTimeInterval(60))
precondition(finished.state == .automatic && !finished.detail.contains("[XTools") && finished.completedAt != nil)
var unknown = receipt
unknown.finish(status:0,output:"")
precondition(unknown.state == .unconfirmed)
unknown.finish(status:1,output:"自动模式未获确认")
precondition(unknown.state == .unconfirmed)
unknown.finish(status:1,output:"User cancelled (-128)")
precondition(unknown.state == .cancelled)
unknown.finish(status:1,output:"写入失败；已确认恢复 [XTools:restored=0]")
precondition(unknown.state == .automatic && unknown.detail.contains("写入失败"))
let data=try JSONEncoder().encode(finished), decoded=try JSONDecoder().decode(FanReceipt.self,from:data)
precondition(decoded==finished)
print("Model-specific receipt: requested vs target read-back vs observed RPM; verified restoration, cancellation and unknown state passed")

func result(_ begin: String, _ end: String) -> FanReceipt {
    let json = "{\"start\":\(begin),\"end\":\(end),\"minimum\":48,\"maximum\":74,\"seconds\":60,\"samples\":3,\"missing\":0,\"trace\":[{\"seconds\":0,\"celsius\":70},{\"seconds\":60,\"celsius\":53}]}"
    var verify = receipt
    verify.finish(status:0,output:"[XTools:thermal]" + json + "[/XTools:thermal]\r已恢复 [XTools:restored=0]")
    precondition(verify.state == .automatic && !verify.detail.contains("thermal"))
    return verify
}
precondition(result("70","53").temperature?.changeDescription == "下降 17.0 °C")
precondition(result("48","52").temperature?.changeDescription == "上升 4.0 °C")
precondition(result("52.01","52").temperature?.changeDescription == "持平（按 0.1 °C）")
precondition(result("null","52").temperature?.difference == nil)
precondition(result("52","null").temperature?.difference == nil)
precondition(result("52","999").temperature == nil)
precondition(try! JSONDecoder().decode(FanReceipt.self,from:data).temperature == nil)
precondition(result("70","53").reportText.contains("下降 17.0 °C"))
func emptyReport(seconds: Double, start: Double?) -> FanTemperatureReport {
    FanTemperatureReport(start: start, end: nil, minimum: nil, maximum: nil, seconds: seconds,
                         samples: 0, missing: 2, trace: [])
}
precondition(!emptyReport(seconds: 1e20, start: nil).isSane)
precondition(emptyReport(seconds: 60, start: nil).isSane)
precondition(!emptyReport(seconds: 60, start: 53).isSane, "零个有效采样不能提供起始温度")
print("Temperature report: decline, increase, flat, missing and invalid readings, CR transport and old receipt decoding passed")
