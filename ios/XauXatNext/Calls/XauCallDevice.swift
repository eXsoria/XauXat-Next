// Adapted for Next from XauXat 370, 23 Dec 2026. See ios/NOTICE.md.
// Portions of the AVAudioEngine/RTCAudioDevice bridge are adapted from
// https://github.com/mstyura/RTCAudioDevice (MIT, Copyright 2022 Yury Yaroshevich).

import AVFoundation
import Foundation
import UIKit
@preconcurrency import WebRTC

/// WebRTC may request I/O before the peer is ready. Hardware I/O also
/// requires a current route grant from the call, issued after relay checks.
final class XauCallDevice: NSObject, RTCAudioDevice {
    static let shared = XauCallDevice()

    private struct AudioRoute: Equatable {
        struct Port: Equatable {
            let uid: String
            let dataSource: NSNumber?

            init(_ description: AVAudioSessionPortDescription) {
                uid = description.uid
                dataSource = description.selectedDataSource?.dataSourceID
            }
        }

        let inputs: [Port]
        let outputs: [Port]

        init(_ route: AVAudioSessionRouteDescription) {
            inputs = route.inputs.map(Port.init)
            outputs = route.outputs.map(Port.init)
        }
    }

    private let audioSession = AVAudioSession.sharedInstance()
    private let stateQueue = DispatchQueue(label: "pt.exsoria.xauxat.next.call.device")
    private var delegateStorage: RTCAudioDeviceDelegate?
    private var observers: [NSObjectProtocol] = []
    private var engineConfigurationObserver: NSObjectProtocol?
    private var audioEngine: AVAudioEngine?
    private var engineRoute: AudioRoute?
    private var audioSinkNode: AVAudioSinkNode?
    private var audioSourceNode: AVAudioSourceNode?
    private var shouldPlay = false
    private var shouldRecord = false
    private var interrupted = false
    private var input = XauCallInput()
    private var failure: (@MainActor () -> Void)?
    private var engineGeneration: UInt64?

    private var audioInputFormat: AVAudioFormat?
    private var audioOutputFormat: AVAudioFormat?
    private var cachedInputLatency: TimeInterval = 0
    private var cachedOutputLatency: TimeInterval = 0

    private var delegate: RTCAudioDeviceDelegate? {
        get { stateQueue.sync { delegateStorage } }
        set { stateQueue.sync { delegateStorage = newValue } }
    }

    private override init() {
        super.init()
    }

    @MainActor
    func activate(_ voice: XauCallVoice, muted: Bool, failure: @escaping @MainActor () -> Void) {
        stateQueue.sync {
            self.failure = failure
            input.activate(voice, muted: muted)
        }
        requestUpdate()
    }

    @MainActor
    func suspend() {
        stateQueue.sync {
            input.suspend()
            failure = nil
        }
        requestUpdate()
    }

    private func requestUpdate() {
        guard let delegate else { return }
        delegate.dispatchAsync { [weak self, weak delegate] in
            guard let self, let delegate, self.delegate === delegate else { return }
            self.updateEngine()
        }
    }

    private func accepts(_ generation: UInt64) -> Bool {
        stateQueue.sync { input.accepts(generation) }
    }

    private func fail(_ generation: UInt64) {
        guard stateQueue.sync(execute: { input.fail(generation) }) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let callback = self.stateQueue.sync {
                self.input.generation == generation && self.input.failed ? self.failure : nil
            }
            callback?()
        }
    }

    private func shutdownEngine() {
        guard let audioEngine else { return }
        if let engineConfigurationObserver {
            NotificationCenter.default.removeObserver(engineConfigurationObserver)
            self.engineConfigurationObserver = nil
        }
        if audioEngine.isRunning { audioEngine.stop() }
        if let audioSinkNode {
            audioEngine.detach(audioSinkNode)
            self.audioSinkNode = nil
            delegate?.notifyAudioInputInterrupted()
        }
        if let audioSourceNode {
            audioEngine.detach(audioSourceNode)
            self.audioSourceNode = nil
            delegate?.notifyAudioOutputInterrupted()
        }
        self.audioEngine = nil
        engineRoute = nil
        audioInputFormat = nil
        audioOutputFormat = nil
    }

    // Every graph transition, including stopping or rebuilding after a
    // headset change, runs on the WebRTC delegate queue inside this boundary.
    private func updateEngine(reset: Bool = false) {
        let version = stateQueue.sync { input.generation }
        guard XauTryAudioGraph({
            if reset { self.shutdownEngine() }
            self.updateEngineGraph()
        }) else {
            _ = XauTryAudioGraph { self.shutdownEngine() }
            fail(engineGeneration ?? version)
            return
        }
    }

    private func updateEngineGraph() {
        let grant = stateQueue.sync { input }
        let shouldPlay = self.shouldPlay && grant.playing
        let shouldRecord = self.shouldRecord && grant.recording
        guard let delegate, (shouldPlay || shouldRecord), !interrupted, !grant.failed else {
            shutdownEngine()
            return
        }
        let rebuild = engineGeneration != grant.generation
        engineGeneration = grant.generation
        if rebuild { shutdownEngine() }

        if let engineRoute, engineRoute != AudioRoute(audioSession.currentRoute) {
            shutdownEngine()
        }

        if let audioEngine {
            let inputChanged = shouldRecord && audioSinkNode != nil && {
                let format = audioEngine.inputNode.outputFormat(forBus: 0)
                return audioInputFormat?.sampleRate != format.sampleRate
                    || audioInputFormat?.channelCount != min(2, format.channelCount)
            }()
            let outputChanged = shouldPlay && audioSourceNode != nil && {
                let format = audioEngine.outputNode.outputFormat(forBus: 0)
                return audioOutputFormat?.sampleRate != format.sampleRate
                    || audioOutputFormat?.channelCount != format.channelCount
            }()
            if inputChanged || outputChanged {
                shutdownEngine()
            }
        }

        let shouldUseVoiceProcessing = audioSession.xauxatSupportsVoiceProcessing
        if let audioEngine,
           audioEngine.outputNode.isVoiceProcessingEnabled != shouldUseVoiceProcessing {
            shutdownEngine()
        }

        let engine: AVAudioEngine
        if let audioEngine {
            engine = audioEngine
        } else {
            engine = AVAudioEngine()
            engine.isAutoShutdownEnabled = true
            do {
                if engine.outputNode.isVoiceProcessingEnabled != shouldUseVoiceProcessing {
                    try engine.outputNode.setVoiceProcessingEnabled(shouldUseVoiceProcessing)
                }
            } catch {
                fail(engineGeneration ?? grant.generation)
                return
            }
            engineConfigurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { [weak self, weak engine] _ in
                guard let self else { return }
                self.delegate?.dispatchAsync { [weak self, weak engine] in
                    guard let self, let engine, self.audioEngine === engine else { return }
                    self.updateEngine()
                }
            }
            self.audioEngine = engine
        }

        let ioUnit = engine.outputNode.auAudioUnit
        if ioUnit.isInputEnabled != shouldRecord || ioUnit.isOutputEnabled != shouldPlay {
            if engine.isRunning { engine.stop() }
            ioUnit.isInputEnabled = shouldRecord
            ioUnit.isOutputEnabled = shouldPlay
        }

        if shouldRecord {
            if audioSinkNode == nil {
                let inputFormat = engine.inputNode.outputFormat(forBus: 0)
                guard inputFormat.xauxatIsUsable else {
                    fail(engineGeneration ?? grant.generation)
                    return
                }
                let channels = inputFormat.xauxatWebRTCChannels
                guard let rtcRecordFormat = AVAudioFormat(
                    commonFormat: .pcmFormatInt16,
                    sampleRate: inputFormat.sampleRate,
                    channels: channels,
                    interleaved: true
                ), let converter = XauCallAudioConverter(from: inputFormat, to: rtcRecordFormat) else {
                    fail(engineGeneration ?? grant.generation)
                    return
                }

                // Any physical route change gets fresh conversion buffers.
                guard let capture: XauCallInput = stateQueue.sync(execute: {
                    guard input.accepts(grant.generation) else { return nil }
                    input.resetRoute()
                    return input
                }) else { return }
                let token = capture.generation
                engineGeneration = token
                let effect = capture.voice.effect
                let readyAt = CACurrentMediaTime() + 0.08
                let pitch: XauCallPitch?
                do {
                    if let cents = effect.pitch {
                        pitch = try XauCallPitch(format: inputFormat, pitch: cents)
                    } else {
                        guard effect.usesModel || effect == .natural else { fail(token); return }
                        pitch = nil
                    }
                } catch { fail(token); return }

                let deliverRecordedData = delegate.deliverRecordedData
                let background = XauAudioBackground(sampleRate: inputFormat.sampleRate)
                let stealth: XauCallStealth?
                if effect.usesModel {
                    stealth = XauCallStealth(format: inputFormat, channels: Int(channels)) { [weak self] generation, _ in
                        self?.fail(generation)
                    }
                    guard stealth != nil else { fail(token); return }
                } else {
                    stealth = nil
                }
                let render: RTCAudioDeviceRenderRecordedDataBlock = { [weak self] _, _, _, frames, output, context in
                    guard let context else { return kAudio_ParamError }
                    let pointer = context.assumingMemoryBound(to: UnsafePointer<AudioBufferList>.self).pointee
                    let result = converter.convert(frameCount: frames, from: pointer, to: output)
                    if result == noErr {
                        background.mix(output, frames: Int(frames), selection: capture.voice.ambience)
                    } else {
                        self?.fail(token)
                    }
                    if self?.accepts(token) != true {
                        for buffer in UnsafeMutableAudioBufferListPointer(output) {
                            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                        }
                    }
                    return result
                }
                let sink = AVAudioSinkNode { [weak self] timestamp, frames, inputData in
                    guard let self, frames > 0, self.accepts(token), CACurrentMediaTime() >= readyAt else { return noErr }
                    var flags: AudioUnitRenderActionFlags = []
                    if effect.usesModel {
                        guard var samples = stealth?.render(inputData, count: Int(frames), generation: token) else {
                            self.fail(token)
                            return noErr
                        }
                        background.mix(&samples, frames: Int(frames), selection: capture.voice.ambience)
                        guard self.accepts(token) else { return noErr }
                        return deliverRecordedData(&flags, timestamp, 1, frames, &samples, nil, nil)
                    }
                    var processed: UnsafePointer<AudioBufferList>
                    if let pitch {
                        guard let data = pitch.render(inputData, frames: frames) else {
                            self.fail(token)
                            return noErr
                        }
                        processed = UnsafePointer(data)
                    } else {
                        guard effect == .natural else { return noErr }
                        processed = inputData
                    }
                    guard self.accepts(token) else { return noErr }
                    return deliverRecordedData(&flags, timestamp, 1, frames, nil, &processed, render)
                }
                engine.attach(sink)
                engine.connect(engine.inputNode, to: sink, format: inputFormat)
                audioSinkNode = sink
                audioInputFormat = rtcRecordFormat
                cachedInputLatency = audioSession.inputLatency
                delegate.notifyAudioInputParametersChange()
            }
        } else if let audioSinkNode {
            engine.detach(audioSinkNode)
            self.audioSinkNode = nil
        }

        if shouldPlay {
            if audioSourceNode == nil {
                let outputFormat = engine.outputNode.outputFormat(forBus: 0)
                guard outputFormat.xauxatIsUsable,
                      let rtcPlayFormat = AVAudioFormat(
                        commonFormat: .pcmFormatInt16,
                        sampleRate: outputFormat.sampleRate,
                        channels: outputFormat.xauxatWebRTCChannels,
                        interleaved: true
                      ) else {
                    fail(engineGeneration ?? grant.generation)
                    return
                }
                engine.connect(engine.mainMixerNode, to: engine.outputNode, format: outputFormat)
                let getPlayoutData = delegate.getPlayoutData
                let source = AVAudioSourceNode(format: rtcPlayFormat) { silence, timestamp, frameCount, outputData in
                    var flags: AudioUnitRenderActionFlags = []
                    let result = getPlayoutData(&flags, timestamp, 0, frameCount, outputData)
                    silence.pointee = ObjCBool(flags.contains(.unitRenderAction_OutputIsSilence))
                    return result
                }
                engine.attach(source)
                let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: outputFormat.sampleRate, channels: rtcPlayFormat.channelCount)
                engine.connect(source, to: engine.mainMixerNode, format: sourceFormat)
                audioSourceNode = source
                audioOutputFormat = outputFormat
                cachedOutputLatency = audioSession.outputLatency
                delegate.notifyAudioOutputParametersChange()
            }
        } else if let audioSourceNode {
            engine.detach(audioSourceNode)
            self.audioSourceNode = nil
        }

        guard !engine.isRunning else { return }
        do {
            engine.prepare()
            try engine.start()
            engineRoute = AudioRoute(audioSession.currentRoute)
        } catch { fail(engineGeneration ?? grant.generation) }
    }

    private func subscribeToAudioSession() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: audioSession, queue: nil) { [weak self] note in
                guard let self,
                      let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType.uintValue) else { return }
                guard let delegate = self.delegate else { return }
                delegate.dispatchAsync { [weak self, weak delegate] in
                    guard let self, let delegate, self.delegate === delegate else { return }
                    self.interrupted = type == .began
                    self.updateEngine()
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: audioSession, queue: nil) { [weak self] _ in
                guard let self else { return }
                // The session can post route notifications without changing devices.
                self.delegate?.dispatchAsync { [weak self] in
                    self?.updateEngine()
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: audioSession, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.delegate?.dispatchAsync { [weak self] in
                    self?.updateEngine(reset: true)
                }
            }
        ]
    }

    private func unsubscribeFromAudioSession() {
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers = []
    }

    var deviceInputSampleRate: Double { audioInputFormat?.sampleRate ?? max(8_000, audioSession.sampleRate) }
    var inputIOBufferDuration: TimeInterval { max(0.005, audioSession.ioBufferDuration) }
    var inputNumberOfChannels: Int { Int(audioInputFormat?.channelCount ?? 1) }
    var inputLatency: TimeInterval { cachedInputLatency }
    var deviceOutputSampleRate: Double { audioOutputFormat?.sampleRate ?? max(8_000, audioSession.sampleRate) }
    var outputIOBufferDuration: TimeInterval { max(0.005, audioSession.ioBufferDuration) }
    var outputNumberOfChannels: Int { Int(audioOutputFormat?.xauxatWebRTCChannels ?? 1) }
    var outputLatency: TimeInterval { cachedOutputLatency }
    var isInitialized: Bool { delegate != nil }

    func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
        guard self.delegate == nil else { return false }
        self.delegate = delegate
        subscribeToAudioSession()
        return true
    }

    func terminateDevice() -> Bool {
        shouldPlay = false
        shouldRecord = false
        interrupted = false
        updateEngine()
        unsubscribeFromAudioSession()
        delegate = nil
        return true
    }

    var isPlayoutInitialized: Bool { isInitialized }
    func initializePlayout() -> Bool { isPlayoutInitialized }
    var isPlaying: Bool { shouldPlay }
    func startPlayout() -> Bool {
        shouldPlay = true
        updateEngine()
        return true
    }
    func stopPlayout() -> Bool {
        shouldPlay = false
        updateEngine()
        return true
    }

    var isRecordingInitialized: Bool { isInitialized }
    func initializeRecording() -> Bool { isRecordingInitialized }
    var isRecording: Bool { shouldRecord }
    func startRecording() -> Bool {
        shouldRecord = true
        updateEngine()
        return true
    }
    func stopRecording() -> Bool {
        shouldRecord = false
        updateEngine()
        return true
    }
}

private final class XauAudioBackground {
    private var mixer: XauCallBackground
    init(sampleRate: Double) { mixer = XauCallBackground(sampleRate: sampleRate) }

    func mix(_ output: UnsafeMutablePointer<AudioBufferList>, frames: Int, selection: XauVoiceAmbience) {
        guard selection != .off, output.pointee.mNumberBuffers == 1 else { return }
        let buffer = output.pointee.mBuffers
        let channels = Int(buffer.mNumberChannels)
        guard (1...2).contains(channels), frames > 0, frames <= 8192,
              buffer.mDataByteSize >= frames * channels * MemoryLayout<Int16>.stride,
              let data = buffer.mData?.assumingMemoryBound(to: Int16.self) else { return }
        mixer.mix(UnsafeMutableBufferPointer(start: data, count: frames * channels),
                  channels: channels, selection: selection)
    }
}

private final class XauCallAudioConverter {
    private var converter: AudioConverterRef?

    init?(from: AVAudioFormat, to: AVAudioFormat) {
        guard from.sampleRate == to.sampleRate,
              AudioConverterNew(from.streamDescription, to.streamDescription, &converter) == noErr else {
            return nil
        }
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
    }

    func convert(
        frameCount: AVAudioFrameCount,
        from input: UnsafePointer<AudioBufferList>,
        to output: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        guard let converter else { return kAudio_ParamError }
        return AudioConverterConvertComplexBuffer(converter, frameCount, input, output)
    }
}

private extension AVAudioSession {
    var xauxatSupportsVoiceProcessing: Bool {
        category == .playAndRecord && (mode == .voiceChat || mode == .videoChat)
    }
}

private extension AVAudioFormat {
    // WebRTC uses mono or stereo PCM even when the hardware mixer has more channels.
    var xauxatWebRTCChannels: AVAudioChannelCount { min(2, channelCount) }

    var xauxatIsUsable: Bool {
        sampleRate > 0 && sampleRate.isFinite && channelCount > 0
    }
}
