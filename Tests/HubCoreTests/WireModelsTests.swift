import Foundation
import Testing

/// What the hub and the phone send each other, read by either side across versions.
@Suite("Wire models")
struct WireModelsTests {
    @Test func anOlderHubsInfoReadsWithoutTheNewFields() throws {
        let json = #"{"macName":"Mac","user":"them","version":"1.0","port":7420,"screenRecording":true,"accessibility":false,"clients":1}"#
        let info = try JSONDecoder().decode(HubInfo.self, from: Data(json.utf8))
        #expect(info.macName == "Mac")
        #expect(info.volume == nil)
        #expect(info.muted == nil)
        #expect(info.stayAwake == nil)
    }

    @Test func theMacsOwnOutputTravelsInTheHubEvent() throws {
        let info = HubInfo(macName: "Mac", user: "them", version: "1.0", tailscaleName: nil, tailscaleIP: nil, port: 7420,
                           screenRecording: true, accessibility: true, renewal: nil, clients: 1, volume: 0.25, muted: true)
        let back = try JSONDecoder().decode(HubInfo.self, from: JSONEncoder().encode(info))
        #expect(back.volume == 0.25)
        #expect(back.muted == true)
    }

    @Test func aKeyPressCarriesItsKeyCodeAndRepeat() throws {
        let press = ScreenInputParams(displayId: 1, action: .keyDown, modifiers: ["shift"], keyCode: 0x24, isRepeat: true)
        let back = try JSONDecoder().decode(ScreenInputParams.self, from: JSONEncoder().encode(press))
        #expect(back.action == .keyDown)
        #expect(back.keyCode == 0x24)
        #expect(back.isRepeat == true)
        #expect(back.modifiers == ["shift"])
        let system = ScreenInputParams(displayId: 1, action: .systemKey, systemKey: "volumeUp")
        #expect(try JSONDecoder().decode(ScreenInputParams.self, from: JSONEncoder().encode(system)).systemKey == "volumeUp")
    }

    @Test func anOlderPhonesInputReadsWithoutTheKeyFields() throws {
        let json = #"{"displayId":1,"action":"click","x":0.5,"y":0.5}"#
        let input = try JSONDecoder().decode(ScreenInputParams.self, from: Data(json.utf8))
        #expect(input.action == .click)
        #expect(input.keyCode == nil)
        #expect(input.isRepeat == nil)
        #expect(input.systemKey == nil)
    }
}
