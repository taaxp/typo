import Foundation
import AVFoundation
import Speech
import Observation

/// Live, on-device speech-to-text using the iOS/macOS 26 `SpeechAnalyzer` API.
///
/// Only the containing app can do this: iOS does not give keyboard extensions
/// microphone access, even with Full Access turned on.
@MainActor
@Observable
final class Dictation {
    enum State: Equatable { case idle, preparing, listening, failed(String) }

    private(set) var state: State = .idle
    /// Finalised text so far.
    private(set) var finalText = ""
    /// Text the recogniser may still revise.
    private(set) var volatileText = ""

    var transcript: String { (finalText + volatileText).trimmingCharacters(in: .whitespaces) }

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private let engine = AVAudioEngine()
    /// Bumped by every start() and stop(), so a start() suspended while preparing can
    /// tell that it was cancelled.
    private var generation = 0

    func toggle() async {
        if state == .listening { await stop() } else { await start() }
    }

    func reset() {
        finalText = ""
        volatileText = ""
        if case .failed = state { state = .idle }
    }

    func start() async {
        guard state != .listening, state != .preparing else { return }
        generation += 1
        let attempt = generation
        state = .preparing
        // Created along the way; handed to the properties only once nothing else is awaited,
        // so a stop() during preparation never misses them.
        var analyzer: SpeechAnalyzer?
        var builder: AsyncStream<AnalyzerInput>.Continuation?
        var results: Task<Void, Never>?
        var handedOver = false
        do {
            guard await Self.requestMicrophone() else {
                if isCurrent(attempt) { state = .failed("Allow microphone access for Typo in Settings to dictate.") }
                return
            }
            guard isCurrent(attempt) else { return }
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
                if isCurrent(attempt) { state = .failed("Dictation isn't available for your language yet.") }
                return
            }
            guard isCurrent(attempt) else { return }
            let transcriber = SpeechTranscriber(locale: locale,
                                                transcriptionOptions: [],
                                                reportingOptions: [.volatileResults],
                                                attributeOptions: [])
            // Downloads the on-device model the first time for this language.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                guard isCurrent(attempt) else { return }
                try await request.downloadAndInstall()
            }
            guard isCurrent(attempt) else { return }
            guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                if isCurrent(attempt) { state = .failed("No compatible audio format.") }
                return
            }
            guard isCurrent(attempt) else { return }
            let newAnalyzer = SpeechAnalyzer(modules: [transcriber])
            let (inputSequence, newBuilder) = AsyncStream.makeStream(of: AnalyzerInput.self)
            analyzer = newAnalyzer
            builder = newBuilder

            let newResults = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        await MainActor.run {
                            guard let self else { return }
                            if result.isFinal {
                                self.finalText += text
                                self.volatileText = ""
                            } else {
                                self.volatileText = text
                            }
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    await MainActor.run { self?.state = .failed(error.localizedDescription) }
                }
            }
            results = newResults

            try await newAnalyzer.start(inputSequence: inputSequence)
            // stop() ran (for example the sheet closed) while the analyser was starting.
            guard isCurrent(attempt) else {
                await abandon(analyzer: newAnalyzer, builder: newBuilder, results: newResults)
                return
            }
            self.analyzer = newAnalyzer
            self.transcriber = transcriber
            self.inputBuilder = newBuilder
            self.resultsTask = newResults
            handedOver = true
            try startEngine(feeding: newBuilder, analyzerFormat: analyzerFormat)
            state = .listening
        } catch {
            if !handedOver { await abandon(analyzer: analyzer, builder: builder, results: results) }
            guard isCurrent(attempt) else { return }
            await stop()
            state = .failed(error.localizedDescription)
        }
    }

    func stop() async {
        // Tells a start() still preparing that it has been cancelled.
        generation += 1
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        inputBuilder?.finish()
        inputBuilder = nil
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        await resultsTask?.value
        resultsTask = nil
        analyzer = nil
        transcriber = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        if state == .listening || state == .preparing { state = .idle }
    }

    /// False once stop() has run, or another start() has begun, since `attempt` started.
    private func isCurrent(_ attempt: Int) -> Bool {
        generation == attempt && state == .preparing
    }

    /// Tears down what a cancelled start() created before handing it over.
    private func abandon(analyzer: SpeechAnalyzer?, builder: AsyncStream<AnalyzerInput>.Continuation?,
                         results: Task<Void, Never>?) async {
        builder?.finish()
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        results?.cancel()
        #if os(iOS)
        if state != .listening {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    private func startEngine(feeding builder: AsyncStream<AnalyzerInput>.Continuation,
                             analyzerFormat: AVAudioFormat) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        let input = engine.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: micFormat, to: analyzerFormat) else {
            throw NSError(domain: "Typo.Dictation", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't convert microphone audio."])
        }
        Self.installTap(on: input, format: micFormat, converter: converter, analyzerFormat: analyzerFormat, builder: builder)
        engine.prepare()
        try engine.start()
    }

    /// Nonisolated so the tap closure isn't treated as main-actor code: Core Audio
    /// calls it on its own real-time thread.
    private nonisolated static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               converter: AVAudioConverter, analyzerFormat: AVAudioFormat,
                                               builder: AsyncStream<AnalyzerInput>.Continuation) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            if let converted = convert(buffer, with: converter, to: analyzerFormat) {
                builder.yield(AnalyzerInput(buffer: converted))
            }
        }
    }

    private nonisolated static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                            to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    private static func requestMicrophone() async -> Bool {
        #if os(iOS)
        return await AVAudioApplication.requestRecordPermission()
        #else
        return await AVCaptureDevice.requestAccess(for: .audio)
        #endif
    }
}
