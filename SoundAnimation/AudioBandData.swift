@preconcurrency import AVFoundation
import Accelerate
import UIKit

// MARK: - Configuration

public struct AudioAnalyzerConfiguration: Sendable {
    public var fftSize: Int = 4096
    public var hopSize: Int = 512
    public var windowType: WindowType = .blackmanHarris
    
    public enum WindowType: Sendable {
        case hann, blackmanHarris, flatTop
    }
    
    public var minDB: Float = -65.0
    public var maxDB: Float =   0.0
    
    public var kickSmoothing:   Float = 0.60
    public var snareSmoothing:  Float = 0.55
    public var hiHatSmoothing:  Float = 0.45
    public var bassSmoothing:   Float = 0.30
    public var guitarSmoothing: Float = 0.25
    public var pianoSmoothing:  Float = 0.25
    public var vocalSmoothing:  Float = 0.22
    public var padSmoothing:    Float = 0.18
    
    public var onsetThresholdMultiplier: Float = 1.15
    public var micNoiseGate: Float = 0.35
    
    public init() {}
}

// MARK: - Instrument Band Definitions

public enum InstrumentBands {
    public static let kickSub:        Range<Int> = 2..<8
    public static let kickBody:       Range<Int> = 8..<19
    public static let snareBody:      Range<Int> = 19..<47
    public static let snareCrack:     Range<Int> = 140..<280
    public static let snareAir:       Range<Int> = 650..<930
    public static let hiHatClosed:    Range<Int> = 750..<1400
    public static let hiHatOpen:      Range<Int> = 930..<1870
    public static let cymbalBell:     Range<Int> = 550..<750
    public static let bassRoot:       Range<Int> = 4..<19
    public static let bassMids:       Range<Int> = 19..<56
    public static let bassPresence:   Range<Int> = 56..<93
    public static let guitarLow:      Range<Int> = 19..<75
    public static let guitarBody:     Range<Int> = 75..<187
    public static let guitarCrunch:   Range<Int> = 187..<374
    public static let guitarAir:      Range<Int> = 374..<650
    public static let pianoLow:       Range<Int> = 4..<28
    public static let pianoMid:       Range<Int> = 28..<187
    public static let pianoHigh:      Range<Int> = 187..<930
    public static let vocalBody:      Range<Int> = 28..<93
    public static let vocalPresence:  Range<Int> = 280..<550
    public static let vocalSibilance: Range<Int> = 650..<930
    public static let padSub:         Range<Int> = 2..<14
    public static let padBody:        Range<Int> = 14..<187
    public static let padShimmer:     Range<Int> = 374..<930
}

// MARK: - Output Data Models

public struct InstrumentReading: Equatable, Sendable {
    public var level:   Float
    public var rawDB:   Float
    public var flux:    Float
    public var peak:    Float
    public var peakAge: Int
    
    public static let zero = InstrumentReading(level: 0, rawDB: -90, flux: 0, peak: 0, peakAge: 0)
}

public struct AudioAnalysisFrame: Sendable {
    public var dbfsSpectrum:       [Float]
    public var normalizedSpectrum: [Float]
    public var barkBands:          [Float]
    public var eqBands:            [Float]
    
    public var kick:   InstrumentReading
    public var snare:  InstrumentReading
    public var hiHat:  InstrumentReading
    public var bass:   InstrumentReading
    public var guitar: InstrumentReading
    public var piano:  InstrumentReading
    public var vocals: InstrumentReading
    public var pads:   InstrumentReading
    
    public var kickOnset:  Bool
    public var snareOnset: Bool
    public var hiHatOnset: Bool
    
    public var rmsLoudness:      Float
    public var peakFrequency:    Float
    public var spectralCentroid: Float
    public var spectralFlatness: Float
    public var zeroCrossingRate: Float
    public var drumEnvelope: Float
    
    public var isPlaying:        Bool
    public var currentMode:      AudioAnalyzer.AudioMode
    public var currentTrackName: String
    
    public static let zero = AudioAnalysisFrame(
        dbfsSpectrum: [],
        normalizedSpectrum: [],
        barkBands: [Float](repeating: 0, count: 24),
        eqBands: [Float](repeating: 0, count: 16),
        kick: .zero,
        snare: .zero,
        hiHat: .zero,
        bass: .zero,
        guitar: .zero,
        piano: .zero,
        vocals: .zero,
        pads: .zero,
        kickOnset: false,
        snareOnset: false,
        hiHatOnset: false,
        rmsLoudness: -90,
        peakFrequency: 0,
        spectralCentroid: 0,
        spectralFlatness: 0,
        zeroCrossingRate: 0,
        drumEnvelope: 0,
        isPlaying: false,
        currentMode: .idle,
        currentTrackName: "No Track"
    )
}

// MARK: - Swift 6 Thread-Safe Audio Tap Processor

private final class AudioTapProcessor: @unchecked Sendable {
    private let fftSize: Int
    private let hopSize: Int
    private let halfSize: Int
    nonisolated(unsafe) private let fftSetup: OpaquePointer?
    
    // Pre-allocated raw C-pointers (Zero Swift Array overhead, no exclusivity crashes)
    nonisolated(unsafe) private let window: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let overlapBuffer: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let realOut: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let imagOut: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let imagIn: UnsafeMutablePointer<Float>
    
    // Pre-allocated calculation buffers (Zero memory allocation on the audio thread)
    nonisolated(unsafe) private let frameBuffer: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let windowedBuffer: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let localMagsBuffer: UnsafeMutablePointer<Float>
    
    nonisolated(unsafe) private var overlapWritePos: Int = 0
    
    private let lock = NSLock()
    nonisolated(unsafe) private var latestMagnitudes: [Float]
    nonisolated(unsafe) private var latestRawSamples: [Float]
    
    init(fftSize: Int, hopSize: Int, windowType: AudioAnalyzerConfiguration.WindowType) {
        self.fftSize = fftSize
        self.hopSize = hopSize
        self.halfSize = fftSize / 2
        
        // 1. Allocate raw memory
        self.window = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.overlapBuffer = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.realOut = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.imagOut = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.imagIn = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.frameBuffer = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.windowedBuffer = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        self.localMagsBuffer = UnsafeMutablePointer<Float>.allocate(capacity: halfSize)
        
        // 2. Initialize with zeros
        self.overlapBuffer.initialize(repeating: 0, count: fftSize)
        self.realOut.initialize(repeating: 0, count: fftSize)
        self.imagOut.initialize(repeating: 0, count: fftSize)
        self.imagIn.initialize(repeating: 0, count: fftSize)
        self.frameBuffer.initialize(repeating: 0, count: fftSize)
        self.windowedBuffer.initialize(repeating: 0, count: fftSize)
        self.localMagsBuffer.initialize(repeating: 0, count: halfSize)

        self.latestMagnitudes = [Float](repeating: 0, count: halfSize)
        self.latestRawSamples = []
        
        // 3. Generate Window
        var tempWindow = [Float](repeating: 0, count: fftSize)
        AudioAnalyzer.buildWindow(into: &tempWindow, type: windowType, size: fftSize)
        for i in 0..<fftSize { self.window[i] = tempWindow[i] }

        self.fftSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD)
    }
    
    deinit {
        if let setup = fftSetup { vDSP_DFT_DestroySetup(setup) }
    }
    
    nonisolated func processTap(_ buffer: AVAudioPCMBuffer) {
            guard let channelData = buffer.floatChannelData?[0] else { return }
            let incoming = min(Int(buffer.frameLength), hopSize)

            lock.lock()
            defer { lock.unlock() }

            // Store raw samples safely for the UI
            var incomingSlice = [Float](repeating: 0, count: incoming)
            memcpy(&incomingSlice, channelData, incoming * MemoryLayout<Float>.size)

            // Write into circular overlap buffer
            for i in 0..<incoming {
                overlapBuffer[overlapWritePos] = channelData[i]
                overlapWritePos = (overlapWritePos + 1) % fftSize
            }

            // Linearize the ring buffer into the frame buffer
            for i in 0..<fftSize {
                frameBuffer[i] = overlapBuffer[(overlapWritePos + i) % fftSize]
            }

            guard let setup = fftSetup else { return }

            // 🚀 Execute DSP Math directly on pointers (Clean, Fast, No Closures!)
            vDSP_vmul(frameBuffer, 1, window, 1, windowedBuffer, 1, vDSP_Length(fftSize))
            vDSP_DFT_Execute(setup, windowedBuffer, imagIn, realOut, imagOut)

            // Compute magnitudes
            var complex = DSPSplitComplex(realp: realOut, imagp: imagOut)
            vDSP_zvabs(&complex, 1, localMagsBuffer, 1, vDSP_Length(halfSize))

            // Normalise
            var norm = 2.0 / Float(fftSize)
            vDSP_vsmul(localMagsBuffer, 1, &norm, localMagsBuffer, 1, vDSP_Length(halfSize))

            // Safely copy the raw pointer data back into a Swift array for the Main Thread
            var finalMags = [Float](repeating: 0, count: halfSize)
            memcpy(&finalMags, localMagsBuffer, halfSize * MemoryLayout<Float>.size)

            // Assign protected state
            latestMagnitudes = finalMags
            latestRawSamples = incomingSlice
        }
    
    func fetchLatestData() -> (magnitudes: [Float], raw: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        return (latestMagnitudes, latestRawSamples)
    }
}

// MARK: - AudioAnalyzer Engine

@MainActor
public final class AudioAnalyzer {
    
    // ── Callbacks (Replacing Delegate) ─────────────────────────────────────────
    public var onUpdate: ((AudioAnalysisFrame) -> Void)?
    public var onPlaybackStateChange: ((Bool) -> Void)?
    public var onTrackLoaded: ((String) -> Void)?
    
    // ── Public Properties ──────────────────────────────────────────────────────
    public var configuration: AudioAnalyzerConfiguration
    public private(set) var isPlaying = false
    public private(set) var currentTrackName = "No Track"
    public private(set) var currentFrame = AudioAnalysisFrame.zero
    
    public enum AudioMode: Sendable, Equatable { case idle, filePlayback, microphone }
    public private(set) var currentMode: AudioMode = .idle
    
    // ── Engine Internals ───────────────────────────────────────────────────────
    nonisolated(unsafe) private var engine = AVAudioEngine()
    nonisolated(unsafe) private var playerNode = AVAudioPlayerNode()
    nonisolated(unsafe) private var analysisMixer = AVAudioMixerNode()
    private var audioFile: AVAudioFile?
    
    private let sampleRate: Float = 44100.0
    private let tapProcessor: AudioTapProcessor
    
    private var barkBandMap: [(range: Range<Int>, centerHz: Float)] = []
    private var prevMagnitudes: [Float]
    
    private var kickFluxHistory: [Float] = []
    private var snareFluxHistory: [Float] = []
    private var hiHatFluxHistory: [Float] = []
    private let fluxHistoryLen = 43
    
    private var sm = SmoothedState()
    private var peaks = PeakState()
    private var drumEnvelope: Float = 0.0
    private var framesSinceKick: Int = 100
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    
    public init(configuration: AudioAnalyzerConfiguration = AudioAnalyzerConfiguration()) {
        self.configuration = configuration
        
        let halfSize = configuration.fftSize / 2
        self.tapProcessor = AudioTapProcessor(fftSize: configuration.fftSize, hopSize: configuration.hopSize, windowType: configuration.windowType)
        
        self.prevMagnitudes = [Float](repeating: 0, count: halfSize)
        
        self.barkBandMap = AudioAnalyzer.buildBarkBandMap(fftSize: configuration.fftSize, sampleRate: sampleRate)
        
        setupEngine()
        startDisplayLink()
    }
    
    deinit {
        displayLink?.invalidate()
        if engine.isRunning { engine.stop() }
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        playerNode.stop()
    }
    
    private func setupEngine() {
        if engine.isRunning { engine.stop() }
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.inputNode.removeTap(onBus: 0)
        
        engine = AVAudioEngine()
        engine.attach(playerNode)
        engine.attach(analysisMixer)
        
        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        engine.connect(playerNode, to: analysisMixer, format: stereoFormat)
        engine.connect(analysisMixer, to: engine.mainMixerNode, format: stereoFormat)
    }
    
    public func loadAudioFile(url: URL) throws {
        setupEngine()
        audioFile = try AVAudioFile(forReading: url)
        guard let file = audioFile else { return }
        currentTrackName = url.deletingPathExtension().lastPathComponent
        playerNode.scheduleFile(file, at: nil)
        onTrackLoaded?(currentTrackName)
    }
    
    public func play() {
        guard !isPlaying else { return }
        if currentMode == .microphone { setupEngine() }
        
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            
            if engine.isRunning { engine.stop() }
            engine.mainMixerNode.removeTap(onBus: 0)
            
            let format = engine.mainMixerNode.outputFormat(forBus: 0)
            let processor = self.tapProcessor
            
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(configuration.hopSize), format: format) { @Sendable buffer, _ in
                processor.processTap(buffer)
            }
            
            try engine.start()
            playerNode.play()
            
            isPlaying = true
            currentMode = .filePlayback
            startDisplayLinkIfNeeded()
            onPlaybackStateChange?(true)
        } catch {
            print("[AudioAnalyzer] Playback error: \(error)")
        }
    }
    
    public func pause() {
        guard isPlaying && currentMode == .filePlayback else { return }
        isPlaying = false
        playerNode.pause()
        onPlaybackStateChange?(false)
    }
    
    public func stop() {
        isPlaying = false
        playerNode.stop()
        setupEngine()
        onPlaybackStateChange?(false)
    }
    
    public func startMicrophone() {
        setupEngine()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try session.setActive(true)
            
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
            engine.prepare()
            
            let inputNode = engine.inputNode
            let tapFormat = inputNode.outputFormat(forBus: 0)
            let processor = self.tapProcessor
            
            inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(configuration.hopSize), format: tapFormat) { @Sendable buffer, _ in
                processor.processTap(buffer)
            }
            
            try engine.start()
            isPlaying = true
            currentMode = .microphone
            startDisplayLinkIfNeeded()
            onPlaybackStateChange?(true)
        } catch {
            print("[AudioAnalyzer] Mic setup error: \(error)")
        }
    }
    
    public func stopMicrophone() {
        guard currentMode == .microphone else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isPlaying = false
        currentMode = .idle
        onPlaybackStateChange?(false)
    }
    
    // MARK: - Core Math
    
    private func toDB(_ mags: [Float]) -> [Float] {
        let count = vDSP_Length(mags.count)
        var floor: Float = 1e-7
        var clamped = [Float](repeating: 0, count: mags.count)
        vDSP_vthr(mags, 1, &floor, &clamped, 1, count)
        
        var one: Float = 1.0
        var result = [Float](repeating: 0, count: mags.count)
        vDSP_vdbcon(clamped, 1, &one, &result, 1, count, 1)
        
        var correction: Float = configuration.windowType == .blackmanHarris ? 8.9 : (configuration.windowType == .hann ? 6.0 : 0.0)
        vDSP_vsadd(result, 1, &correction, &result, 1, count)
        
        return result
    }
    
    private func normalise(_ dbfs: [Float]) -> [Float] {
        let count = vDSP_Length(dbfs.count)
        var result = [Float](repeating: 0, count: dbfs.count)
        
        var offset = abs(configuration.minDB)
        vDSP_vsadd(dbfs, 1, &offset, &result, 1, count)
        
        var scale = 1.0 / (configuration.maxDB - configuration.minDB)
        vDSP_vsmul(result, 1, &scale, &result, 1, count)
        
        var lo: Float = 0.0, hi: Float = 1.0
        vDSP_vclip(result, 1, &lo, &hi, &result, 1, count)
        return result
    }
    
    private func spectralFlux(current: [Float], range: Range<Int>) -> Float {
        guard prevMagnitudes.count == current.count else { return 0 }
        var flux: Float = 0
        for i in range {
            let diff = current[i] - prevMagnitudes[i]
            if diff > 0 { flux += diff }
        }
        return flux / Float(range.count)
    }
    
    private func isOnset(flux: Float, history: inout [Float]) -> Bool {
        history.append(flux)
        if history.count > fluxHistoryLen { history.removeFirst() }
        guard history.count > 4 else { return false }
        
        var mean: Float = 0
        vDSP_meanv(history, 1, &mean, vDSP_Length(history.count))
        
        var stdDev: Float = 0
        var varianceBuffer = history.map { ($0 - mean) * ($0 - mean) }
        vDSP_meanv(&varianceBuffer, 1, &stdDev, vDSP_Length(varianceBuffer.count))
        stdDev = sqrt(stdDev)
        
        let threshold = mean + configuration.onsetThresholdMultiplier * stdDev
        return flux > threshold && flux > 0.005
    }
    
    private func bandMean(_ norm: [Float], _ range: Range<Int>) -> Float {
        guard range.upperBound <= norm.count, !range.isEmpty else { return 0 }
        var result: Float = 0
        norm.withUnsafeBufferPointer { ptr in
            vDSP_meanv(ptr.baseAddress! + range.lowerBound, 1, &result, vDSP_Length(range.count))
        }
        return result
    }
    
    private func bandMax(_ norm: [Float], _ range: Range<Int>) -> Float {
        guard range.upperBound <= norm.count, !range.isEmpty else { return 0 }
        var result: Float = 0
        norm.withUnsafeBufferPointer { ptr in
            vDSP_maxv(ptr.baseAddress! + range.lowerBound, 1, &result, vDSP_Length(range.count))
        }
        return result
    }
    
    private func bandDB(_ dbfs: [Float], _ range: Range<Int>) -> Float {
        guard range.upperBound <= dbfs.count, !range.isEmpty else { return -90 }
        var result: Float = 0
        dbfs.withUnsafeBufferPointer { ptr in
            vDSP_meanv(ptr.baseAddress! + range.lowerBound, 1, &result, vDSP_Length(range.count))
        }
        return result
    }
    
    // MARK: - Update Pipeline
    
    private func analyzeAndPublish() {
        let (localMags, rawSamples) = tapProcessor.fetchLatestData()
        
        guard isPlaying, !localMags.isEmpty else {
            sm.decayAll(by: 0.92)
            currentFrame = buildFrame(dbfs: [Float](repeating: -90, count: configuration.fftSize/2), norm: [Float](repeating: 0, count: configuration.fftSize/2), mags: [Float](repeating: 0, count: configuration.fftSize/2), raw: [])
            onUpdate?(currentFrame)
            return
        }
        
        let dbfs = toDB(localMags)
        let norm = normalise(dbfs)
        
        let kickFlux  = spectralFlux(current: localMags, range: InstrumentBands.kickSub) + spectralFlux(current: localMags, range: InstrumentBands.kickBody)
        let snareFlux = spectralFlux(current: localMags, range: InstrumentBands.snareCrack) + spectralFlux(current: localMags, range: InstrumentBands.snareBody)
        let hiHatFlux = spectralFlux(current: localMags, range: InstrumentBands.hiHatClosed)
        
        prevMagnitudes = localMags
        
        let kickOnset  = isOnset(flux: kickFlux,  history: &kickFluxHistory)
        let snareOnset = isOnset(flux: snareFlux, history: &snareFluxHistory)
        let hiHatOnset = isOnset(flux: hiHatFlux, history: &hiHatFluxHistory)
        
        let isMic = (currentMode == .microphone)
        let gate: Float = isMic ? configuration.micNoiseGate : 0.0 // Zero gate for file playback
        
        // 🚀 Use bandMax to capture peak transients, making the visualizer aggressively bouncy
        let rawKick   = bandMax(norm, InstrumentBands.kickSub) * 0.6 + bandMax(norm, InstrumentBands.kickBody) * 0.4
        let rawSnare  = bandMax(norm, InstrumentBands.snareCrack) * 0.6 + bandMax(norm, InstrumentBands.snareBody) * 0.4
        let rawHiHat  = bandMax(norm, InstrumentBands.hiHatClosed) * 0.6 + bandMax(norm, InstrumentBands.hiHatOpen) * 0.4
        let rawBass   = bandMax(norm, InstrumentBands.bassRoot) * 0.7 + bandMax(norm, InstrumentBands.bassMids) * 0.3
        let rawGuitar = bandMax(norm, InstrumentBands.guitarBody) * 0.6 + bandMax(norm, InstrumentBands.guitarCrunch) * 0.4
        let rawPiano  = bandMax(norm, InstrumentBands.pianoMid) * 0.6 + bandMax(norm, InstrumentBands.pianoHigh) * 0.4
        let rawVocals = bandMax(norm, InstrumentBands.vocalPresence) * 0.6 + bandMax(norm, InstrumentBands.vocalBody) * 0.4
        let rawPads   = bandMax(norm, InstrumentBands.padBody) * 0.6 + bandMax(norm, InstrumentBands.padShimmer) * 0.4
        
        let cfg = configuration
        
        // 🚀 Correctly mutate the smoothed states using the new function
        sm.kick   = sm.smooth(current: sm.kick,   target: kickOnset ? 1.0 : max(rawKick - gate, 0), factor: kickOnset ? 0.9 : cfg.kickSmoothing)
        sm.snare  = sm.smooth(current: sm.snare,  target: max(rawSnare - gate, 0), factor: snareOnset ? 0.85 : cfg.snareSmoothing)
        sm.hiHat  = sm.smooth(current: sm.hiHat,  target: max(rawHiHat - gate, 0), factor: hiHatOnset ? 0.80 : cfg.hiHatSmoothing)
        sm.bass   = sm.smooth(current: sm.bass,   target: max(rawBass - gate, 0),  factor: cfg.bassSmoothing)
        sm.guitar = sm.smooth(current: sm.guitar, target: max(rawGuitar - gate, 0), factor: cfg.guitarSmoothing)
        sm.piano  = sm.smooth(current: sm.piano,  target: max(rawPiano - gate, 0), factor: cfg.pianoSmoothing)
        sm.vocals = sm.smooth(current: sm.vocals, target: max(rawVocals - gate, 0), factor: cfg.vocalSmoothing)
        sm.pads   = sm.smooth(current: sm.pads,   target: max(rawPads - gate, 0),  factor: cfg.padSmoothing)
        
        if kickOnset {
            framesSinceKick = 0
            drumEnvelope = 1.0
        } else {
            framesSinceKick += 1
        }
        
        if framesSinceKick < 25 {
            let sustainedBody = (sm.kick * sm.kick) * 0.95
            drumEnvelope = max(drumEnvelope * 0.85, sustainedBody)
        } else {
            drumEnvelope *= 0.70
        }
        
        if snareOnset {
            drumEnvelope = max(drumEnvelope, 0.65)
        }
        if drumEnvelope < 0.01 { drumEnvelope = 0.0 }
        
        currentFrame = buildFrame(dbfs: dbfs, norm: norm, mags: localMags, raw: rawSamples,
                                  kickFlux: kickFlux, snareFlux: snareFlux, hiHatFlux: hiHatFlux,
                                  kickOnset: kickOnset, snareOnset: snareOnset, hiHatOnset: hiHatOnset)
        onUpdate?(currentFrame)
    }
    
    private func buildFrame(dbfs: [Float], norm: [Float], mags: [Float], raw: [Float],
                            kickFlux: Float = 0, snareFlux: Float = 0, hiHatFlux: Float = 0,
                            kickOnset: Bool = false, snareOnset: Bool = false, hiHatOnset: Bool = false) -> AudioAnalysisFrame {
        
        var kick   = InstrumentReading(level: sm.kick,   rawDB: bandDB(dbfs, InstrumentBands.kickBody),   flux: kickFlux,  peak: peaks.kick,   peakAge: peaks.kickAge)
        var snare  = InstrumentReading(level: sm.snare,  rawDB: bandDB(dbfs, InstrumentBands.snareBody),  flux: snareFlux, peak: peaks.snare,  peakAge: peaks.snareAge)
        var hiHat  = InstrumentReading(level: sm.hiHat,  rawDB: bandDB(dbfs, InstrumentBands.hiHatClosed),flux: hiHatFlux, peak: peaks.hiHat,  peakAge: peaks.hiHatAge)
        var bass   = InstrumentReading(level: sm.bass,   rawDB: bandDB(dbfs, InstrumentBands.bassRoot),   flux: 0,         peak: peaks.bass,   peakAge: peaks.bassAge)
        var guitar = InstrumentReading(level: sm.guitar, rawDB: bandDB(dbfs, InstrumentBands.guitarBody), flux: 0,         peak: peaks.guitar, peakAge: peaks.guitarAge)
        var piano  = InstrumentReading(level: sm.piano,  rawDB: bandDB(dbfs, InstrumentBands.pianoMid),   flux: 0,         peak: peaks.piano,  peakAge: peaks.pianoAge)
        var vocals = InstrumentReading(level: sm.vocals, rawDB: bandDB(dbfs, InstrumentBands.vocalBody),  flux: 0,         peak: peaks.vocals, peakAge: peaks.vocalsAge)
        var pads   = InstrumentReading(level: sm.pads,   rawDB: bandDB(dbfs, InstrumentBands.padBody),    flux: 0,         peak: peaks.pads,   peakAge: peaks.padsAge)
        
        peaks.updatePeak(instrument: &kick);   peaks.updatePeak(instrument: &snare)
        peaks.updatePeak(instrument: &hiHat);  peaks.updatePeak(instrument: &bass)
        peaks.updatePeak(instrument: &guitar); peaks.updatePeak(instrument: &piano)
        peaks.updatePeak(instrument: &vocals); peaks.updatePeak(instrument: &pads)
        
        return AudioAnalysisFrame(
            dbfsSpectrum: dbfs,
            normalizedSpectrum: norm,
            barkBands: [],
            eqBands: [],
            kick: kick,
            snare: snare,
            hiHat: hiHat,
            bass: bass,
            guitar: guitar,
            piano: piano,
            vocals: vocals,
            pads: pads,
            kickOnset: kickOnset,
            snareOnset: snareOnset,
            hiHatOnset: hiHatOnset,
            rmsLoudness: 0,
            peakFrequency: 0,
            spectralCentroid: 0,
            spectralFlatness: 0,
            zeroCrossingRate: 0,
            drumEnvelope: drumEnvelope,
            isPlaying: isPlaying,
            currentMode: currentMode,
            currentTrackName: currentTrackName
        )
    }
    
    private func startDisplayLink() {
        let proxy = DisplayLinkProxy(target: self)
        displayLink = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick))
        displayLink?.add(to: .main, forMode: .common)
    }
    
    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        startDisplayLink()
    }
    
    fileprivate func tick() {
        analyzeAndPublish()
    }
    
    // MARK: - Static Maths (Window, A-Weighting, Bark)
    
    static func buildWindow(into buf: inout [Float], type: AudioAnalyzerConfiguration.WindowType, size: Int) {
        switch type {
        case .hann:
            vDSP_hann_window(&buf, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        case .blackmanHarris:
            let a: [Float] = [0.35875, 0.48829, 0.14128, 0.01168]
            let N = Float(size)
            for n in 0..<size {
                let x = 2.0 * .pi * Float(n) / N
                buf[n] = a[0] - a[1]*cos(x) + a[2]*cos(2*x) - a[3]*cos(3*x)
            }
        case .flatTop:
            let a: [Float] = [0.21557895, 0.41663158, 0.27726316, 0.08357895, 0.00694737]
            let N = Float(size)
            for n in 0..<size {
                let x = 2.0 * .pi * Float(n) / N
                buf[n] = a[0] - a[1]*cos(x) + a[2]*cos(2*x) - a[3]*cos(3*x) + a[4]*cos(4*x)
            }
        }
    }
    
    static func buildBarkBandMap(fftSize: Int, sampleRate: Float) -> [(range: Range<Int>, centerHz: Float)] {
        let binWidth = sampleRate / Float(fftSize)
        var bands: [(range: Range<Int>, centerHz: Float)] = []
        for b in 0..<24 {
            let lowHz  = 600.0 * sinh((Float(b) - 0.5) / 6.0)
            let highHz = 600.0 * sinh((Float(b) + 0.5) / 6.0)
            let lowBin  = max(0, Int(lowHz  / binWidth))
            let highBin = min(fftSize/2 - 1, Int(highHz / binWidth))
            if lowBin < highBin {
                bands.append((range: lowBin..<highBin, centerHz: 600.0 * sinh(Float(b) / 6.0)))
            }
        }
        return bands
    }
}

// MARK: - Display Link Proxy

@MainActor
private class DisplayLinkProxy {
    weak var target: AudioAnalyzer?
    init(target: AudioAnalyzer) { self.target = target }
    @objc func tick() { target?.tick() }
}

// MARK: - Internal State Helpers

private struct SmoothedState {
    var kick: Float = 0, snare: Float = 0, hiHat: Float = 0, bass: Float = 0
    var guitar: Float = 0, piano: Float = 0, vocals: Float = 0, pads: Float = 0

    mutating func decayAll(by factor: Float) {
        kick *= factor; snare *= factor; hiHat *= factor; bass *= factor
        guitar *= factor; piano *= factor; vocals *= factor; pads *= factor
    }
    
    // 🚀 NEW: Non-mutating pure function. Returns the calculated value.
    func smooth(current: Float, target: Float, factor: Float) -> Float {
        var next = current + (target - current) * factor
        if next < 0.001 { next = 0 } // Snap to zero only at the absolute bottom
        return next
    }
}

private struct PeakState {
    var kick: Float = 0; var kickAge: Int = 0
    var snare: Float = 0; var snareAge: Int = 0
    var hiHat: Float = 0; var hiHatAge: Int = 0
    var bass: Float = 0; var bassAge: Int = 0
    var guitar: Float = 0; var guitarAge: Int = 0
    var piano: Float = 0; var pianoAge: Int = 0
    var vocals: Float = 0; var vocalsAge: Int = 0
    var pads: Float = 0; var padsAge: Int = 0
    
    mutating func updatePeak(instrument: inout InstrumentReading) {
        if instrument.level >= instrument.peak {
            instrument.peak = instrument.level
            instrument.peakAge = 0
        } else {
            instrument.peakAge += 1
            if instrument.peakAge > 90 {
                instrument.peak = max(instrument.peak - 0.008, instrument.level)
            }
        }
    }
}
