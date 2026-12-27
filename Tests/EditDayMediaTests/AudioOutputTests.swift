import CoreAudio
import Testing
@testable import EditDayMedia

struct AudioOutputTests {
    /// The echo is taken out only where a microphone can hear the sound.
    @Test func headphonesAreNotHeardInTheRoom() {
        let headphones: UInt32 = 0x6864_706E, speakers: UInt32 = 0x6973_706B
        func heard(_ transport: UInt32, _ source: UInt32? = nil, _ terminals: [UInt32] = []) -> Bool {
            AudioOutput.isHeardInRoom(transport: transport, source: source, terminals: terminals)
        }
        #expect(heard(kAudioDeviceTransportTypeBuiltIn, speakers, [kAudioStreamTerminalTypeSpeaker]))
        #expect(heard(kAudioDeviceTransportTypeHDMI))
        #expect(heard(kAudioDeviceTransportTypeUSB))
        #expect(!heard(kAudioDeviceTransportTypeBuiltIn, headphones))
        #expect(!heard(kAudioDeviceTransportTypeBuiltIn, nil, [kAudioStreamTerminalTypeHeadphones]))
        #expect(!heard(kAudioDeviceTransportTypeBluetooth))
    }
}
