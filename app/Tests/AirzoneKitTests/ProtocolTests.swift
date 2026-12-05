import Foundation
import Testing
@testable import AirzoneKit

@Test func encodeReadCommand() throws {
    #expect(String(decoding: try AirzoneProtocol.encode("info"), as: UTF8.self) == #"{"cmd":"info"}"#)
}

@Test(arguments: ["reset", "reset_network", "connect", "disconnect", "scan", "detect_system", "unlock"])
func forbiddenRefused(cmd: String) {
    #expect(throws: ProtocolError.forbidden(cmd)) { try AirzoneProtocol.encode(cmd) }
}

@Test func unknownRefused() {
    #expect(throws: ProtocolError.notValidated("set_setpoint")) { try AirzoneProtocol.encode("set_setpoint") }
}

@Test func decodeBuffer() {
    #expect(AirzoneProtocol.decodeBuffer(Data([0])) == nil)
    #expect(AirzoneProtocol.decodeBuffer(Data()) == nil)
    #expect(AirzoneProtocol.decodeBuffer(Data("  {\"a\":1}\n".utf8)) == #"{"a":1}"#)
    #expect(AirzoneProtocol.decodeBuffer(Data(repeating: 0x78, count: 600))?.count == 512)
}

@Test func parseStripsNewlines() throws {
    let dict = try AirzoneProtocol.parse("{\"status\":\n\"unlocked\"}\r\n")
    #expect(dict["status"] as? String == "unlocked")
}

@Test func assemblerJoinsFragments() {
    var a = ResponseAssembler()
    #expect(a.append(Data(#"{"zones":[{"t":"#.utf8)) == nil)
    #expect(a.append(Data(#"17.8,"n":"a}b"}]}"#.utf8)) == #"{"zones":[{"t":17.8,"n":"a}b"}]}"#)
    #expect(a.buffer.isEmpty)
}

@Test func jsonTreeSortsKeys() throws {
    let node = JSONNode.build(try AirzoneProtocol.parse(#"{"b":1,"a":[true,null]}"#))
    #expect(node.children?.map(\.key) == ["a", "b"])
    #expect(node.children?.first?.children?.map(\.value) == ["true", "null"])
}

@Test func multipartFraming() throws {
    let frames = BLEFraming.multipart(#"{"cmd":"info"}"#)
    #expect(frames == [#"{"rx":1,"s":0,"f":1,"d":"eyJjbWQiOiJpbmZvIn0="}"#])
    let long = String(repeating: "a", count: 600)
    let parts = BLEFraming.multipart(long)
    #expect(parts.count == 2)
    #expect(parts[0].contains(#""s":0,"f":0"#) && parts[1].contains(#""s":1,"f":1"#))
    #expect(BLEFraming.frames(for: "x", bleVersion: 2) == ["x"])
}

@Test func requestPayloadsMatchAPK() throws {
    #expect(try AirzoneRequest.topology.payload() == #"{"cmd": "get_topology_info"}"#)
    #expect(try AirzoneRequest.paramList(systemID: 1, zoneID: 2, deviceType: "az_zone", type: "advanced").payload()
            == #"{"getparams": { "systemid":1, "device_type":"az_zone", "zoneid":2, "type": "advanced"} }"#)
    #expect(try AirzoneRequest.paramValues(systemID: 1, zoneID: 2, deviceType: "az_zone", params: ["a", "b"]).payload()
            == #"{"get": {"systemid": 1, "zoneid": 2, "device_type": "az_zone", "params": ["a","b"]} }"#)
    #expect(throws: ProtocolError.self) {
        try AirzoneRequest.paramValues(systemID: 1, zoneID: 0, deviceType: "x", params: Array(repeating: "p", count: 11)).payload()
    }
    #expect(throws: ProtocolError.self) {
        try AirzoneRequest.paramList(systemID: 1, zoneID: 0, deviceType: "x", type: "status").payload()
    }
}

@Test func setpointWriteIsRestricted() throws {
    let w = try ZoneSetpointWrite(systemID: 1, zoneID: 1, celsius: 18, allowed: 18...30)
    #expect(w.payload() == #"{"set": { "systemid":1, "zoneid":1, "device_type":"az_zone", "params": {"zona_tempconsigna_tempconsigna":"18"}} }"#)
    #expect(try ZoneSetpointWrite(systemID: 1, zoneID: 2, celsius: 21.5, allowed: 18...30).valueText == "21.5")
    #expect(throws: ProtocolError.self) { try ZoneSetpointWrite(systemID: 1, zoneID: 1, celsius: 31, allowed: 18...30) }
    #expect(throws: ProtocolError.self) { try ZoneSetpointWrite(systemID: 1, zoneID: 1, celsius: 18.3, allowed: 18...30) }
    #expect(throws: ProtocolError.self) { try ZoneSetpointWrite(systemID: 1, zoneID: 0, celsius: 20, allowed: 18...30) }
    #expect(throws: ProtocolError.self) { try ZoneSetpointWrite(systemID: 1, zoneID: 1, celsius: 17, allowed: 18...30) }
    #expect(try ZoneSetpointWrite(systemID: 1, zoneID: 1, celsius: 17, allowed: 18...30, restoring: 17).valueText == "17")
}

@Test func powerWritePayload() throws {
    #expect(try ZonePowerWrite(systemID: 1, zoneID: 3, on: false).payload()
            == #"{"set": { "systemid":1, "zoneid":3, "device_type":"az_zone", "params": {"zona_modooper_on":0}} }"#)
    #expect(throws: ProtocolError.self) { try ZonePowerWrite(systemID: 1, zoneID: 0, on: true) }
}

@Test func modeWriteIsRestrictedToReadList() throws {
    #expect(try ZoneModeWrite(systemID: 1, zoneID: 4, mode: .fan, available: [0, 3, 5, 6, 9]).payload()
            == #"{"set": { "systemid":1, "zoneid":4, "device_type":"az_zone", "params": {"zona_modooper_modo":3}} }"#)
    #expect(throws: ProtocolError.self) { try ZoneModeWrite(systemID: 1, zoneID: 4, mode: .cool, available: [0, 3, 5]) }
    #expect(throws: ProtocolError.self) { try ZoneModeWrite(systemID: 1, zoneID: 4, mode: .stop, available: [0, 3, 5]) }
    #expect(throws: ProtocolError.self) { try ZoneModeWrite(systemID: 1, zoneID: 0, mode: .heat, available: [5]) }
}

@Test func parseEmptyScheduleList() throws {
    let list = try #require(AirzoneScheduleList.parse(#"{"sched":[]}"#))
    #expect(list.schedules.isEmpty)
    #expect(AirzoneScheduleList.parse(#"{"other":1}"#) == nil)
}

@Test func parseWeeklySchedule() throws {
    let raw = #"""
    {"sched":[{"schedule_number":0,"name":"Morning","type":"week","prog_enabled":true,
      "zones":[{"systemid":1,"zone_numbers":[1,4]}],
      "conf":{"days":[0,1,2,3,4],"hour":7,"minutes":5,
              "exec":{"zona_modooper_on":1,"zona_tempconsigna_tempconsigna":"21","zona_modooper_modo":5}}}],
     "max_sched_num":24}
    """#
    let list = try #require(AirzoneScheduleList.parse(raw))
    #expect(list.maxCount == 24)
    let s = try #require(list.schedules.first)
    #expect(s.name == "Morning" && s.type == "week" && s.enabled == true)
    #expect(s.zones.map(\.zoneID) == [1, 4])
    #expect(s.daysLabel == "Weekdays" && s.timeLabel == "07:05")
    #expect(s.power == true && s.setpoint == 21 && s.mode == .heat)
}

@Test func scheduleWritePayload() throws {
    let w = try ScheduleWrite(number: 0, name: "Test", enabled: false,
                              zones: [.init(systemID: 1, zoneID: 4)], days: [5], hour: 3, minutes: 0,
                              power: false, setpoint: 19.5)
    let p = try w.payload()
    #expect(p.hasPrefix(#"{"mod_ws_sched":{"sched":{"#))
    #expect(p.contains(#""prog_enabled":false"#) && p.contains(#""zone_numbers":[4]"#))
    #expect(p.contains(#""zona_tempconsigna_tempconsigna":"19.5""#) && p.contains(#""days":[5]"#))
    #expect(try ScheduleDelete(number: 3).payload() == #"{"del_ws_sched":{"sched":{"schedule_number":3}}}"#)
    #expect(throws: ProtocolError.self) { try ScheduleWrite(number: 24, name: "x", enabled: false, zones: [.init(systemID: 1, zoneID: 1)], days: [0], hour: 0, minutes: 0, power: false) }
    #expect(throws: ProtocolError.self) { try ScheduleWrite(number: 0, name: "x", enabled: false, zones: [.init(systemID: 1, zoneID: 1)], days: [7], hour: 0, minutes: 0, power: false) }
}

@Test func scheduleToggleKeepsFields() throws {
    let raw = #"{"sched":[{"schedule_number":2,"name":"Evening","type":"week","prog_enabled":true,"zones":[{"systemid":1,"zone_numbers":[1,2]}],"conf":{"days":[0,6],"hour":19,"minutes":30,"exec":{"zona_modooper_on":1,"zona_tempconsigna_tempconsigna":"20.5","zona_modooper_modo":9}}}]}"#
    let list = try #require(AirzoneScheduleList.parse(raw))
    #expect(list.nextFreeNumber == 0)
    let s = try #require(list.schedules.first)
    #expect(s.isEditable)
    let p = try ScheduleWrite(s, enabled: false).payload()
    #expect(p.contains(#""prog_enabled":false"#) && p.contains(#""zona_tempconsigna_tempconsigna":"20.5""#))
    #expect(p.contains(#""zona_modooper_modo":9"#) && p.contains(#""zone_numbers":[1,2]"#) && p.contains(#""minutes":30"#))
}

@Test func parseIgnoresControlBytes() throws {
    let dict = try AirzoneProtocol.parse("{\"sched\":[{\"name\":\"Night off\u{1}\u{2}\u{3}\"}]}")
    let name = ((dict["sched"] as? [[String: Any]])?.first?["name"]) as? String
    #expect(name == "Night off")
}

@Test func scheduleListIgnoresControlBytes() throws {
    let raw = "{\"sched\":[{\"schedule_number\":0,\"name\":\"Night off\u{1}\u{2}\u{3}\",\"prog_enabled\":true,\"type\":\"week\",\"zones\":[{\"systemid\":1,\"zone_numbers\":[1,2,3,4]}],\"conf\":{\"hour\":3,\"minutes\":0,\"days\":[0,1,2,3,4,5,6],\"exec\":{\"zona_modooper_on\":0}}}]}"
    let s = try #require(AirzoneScheduleList.parse(raw)?.schedules.first)
    #expect(s.name == "Night off" && s.daysLabel == "Every day" && s.power == false && s.zones.count == 4)
}

@Test func localTimePayloadWinter() {
    let date = Date(timeIntervalSince1970: 1_796_518_260.5) // 2026-12-06T00:51:00.500Z
    let w = LocalTimeWrite(date: date, timeZone: TimeZone(identifier: "Europe/Paris")!)
    #expect(w.utcOffset == 60)
    #expect(w.payload() == #"{"set_local_time":{"utc_time":"2026-12-06T00:51:00.500Z","utc_offset":60,"local_time":"2026-12-06T01:51:00.500+01:00"}}"#)
}

@Test func localTimePayloadSummerAndNegative() {
    let summer = Date(timeIntervalSince1970: 1_783_000_000) // July 2026
    #expect(LocalTimeWrite(date: summer, timeZone: TimeZone(identifier: "Europe/Paris")!).utcOffset == 120)
    let ny = LocalTimeWrite(date: summer, timeZone: TimeZone(identifier: "America/New_York")!)
    #expect(ny.localTime.hasSuffix("-04:00"))
    #expect(ny.utcOffset == -240)
}
