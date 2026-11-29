import AudioToolbox
import AVFoundation

/// Stereo width by mid/side: 0 is mono (one earbud hears everything),
/// 1 leaves the song as it is, up to 2 spreads it wider.
///
/// AVAudioEngine has no width effect, so this is a small audio unit of our
/// own. The player only creates it the first time the width leaves 1.
final class StereoWidenerUnit: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: StereoWidenerUnit.code("wdnr"),
        componentManufacturer: StereoWidenerUnit.code("Plbx"),
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static var registered = false

    /// Registers the unit with the system once, before it is first made.
    static func register() {
        guard !registered else { return }
        registered = true
        AUAudioUnit.registerSubclass(StereoWidenerUnit.self, as: componentDescription,
                                     name: "Playbox: Stereo Width", version: 1)
    }

    private static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    /// Read on the audio thread; a plain Float is written and read whole.
    final class Width: @unchecked Sendable {
        var value: Float = 1
    }

    let width = Width()
    private var inputBus: AUAudioUnitBus
    private var outputBus: AUAudioUnitBus
    private var inputs: AUAudioUnitBusArray!
    private var outputs: AUAudioUnitBusArray!

    override init(componentDescription: AudioComponentDescription,
                  options: AudioComponentInstantiationOptions = []) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }

    override var internalRenderBlock: AUInternalRenderBlock {
        let width = self.width
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInputBlock else { return kAudioUnitErr_NoConnection }
            var flags = AudioUnitRenderActionFlags()
            // The song is pulled straight into the output buffers and
            // changed in place.
            let status = pullInputBlock(&flags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }
            let amount = width.value
            guard abs(amount - 1) > 0.001 else { return noErr }
            let buffers = UnsafeMutableAudioBufferListPointer(outputData)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let frames = Int(min(frameCount,
                                 buffers[0].mDataByteSize / UInt32(MemoryLayout<Float>.size),
                                 buffers[1].mDataByteSize / UInt32(MemoryLayout<Float>.size)))
            // Wider sides add loudness; trim so peaks don't clip.
            let trim: Float = amount > 1 ? 1 / (1 + (amount - 1) * 0.5) : 1
            for frame in 0..<frames {
                let l = left[frame], r = right[frame]
                let mid = (l + r) * 0.5
                let side = (l - r) * 0.5 * amount
                left[frame] = (mid + side) * trim
                right[frame] = (mid - side) * trim
            }
            return noErr
        }
    }
}
