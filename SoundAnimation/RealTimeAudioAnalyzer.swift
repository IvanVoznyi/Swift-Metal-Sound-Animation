import SwiftUI
import Combine
import AVFoundation

// MARK: - Audio State (Single Source of Truth)

public struct AudioState: Equatable, Sendable {

    // ── Playback Meta ─────────────────────────────────────────────────────────
    public var mode:            RealTimeAudioAnalyzer.Mode = .idle
    public var currentFileName: String                     = "No Uploaded Track"

    // ── Per-Instrument Readings ───────────────────────────────────────────────
    public var kick:   InstrumentReading = .zero
    public var snare:  InstrumentReading = .zero
    public var hiHat:  InstrumentReading = .zero
    public var bass:   InstrumentReading = .zero
    public var guitar: InstrumentReading = .zero
    public var piano:  InstrumentReading = .zero
    public var vocals: InstrumentReading = .zero
    public var pads:   InstrumentReading = .zero

    // ── Onset Flags ───────────────────────────────────────────────────────────
    public var kickOnset:  Bool = false
    public var snareOnset: Bool = false
    public var hiHatOnset: Bool = false

    // ── Spectra ───────────────────────────────────────────────────────────────
    public var dbfsSpectrum:       [Float] = []
    public var normalizedSpectrum: [Float] = []
    public var barkBands:          [Float] = [Float](repeating: 0, count: 24)
    public var eqBands:            [Float] = [Float](repeating: 0, count: 16)

    // ── Perceptual / Musical Context ─────────────────────────────────────────
    public var rmsLoudness:      Float = -90.0
    public var peakFrequency:    Float = 0.0
    public var spectralCentroid: Float = 0.0
    public var spectralFlatness: Float = 0.0
    public var zeroCrossingRate: Float = 0.0
    public var drumEnvelope:     Float = 0.0

    // ── Convenience ───────────────────────────────────────────────────────────
    public var isPlaying:          Bool { mode != .idle }
    public var isPlayingFile:      Bool { mode == .filePlayback }
    public var isMicrophoneActive: Bool { mode == .microphone }

    // ── Equatable Shortcut (Skip heavy arrays at 60fps) ───────────────────────
    public static func == (lhs: AudioState, rhs: AudioState) -> Bool {
        lhs.mode             == rhs.mode             &&
        lhs.currentFileName  == rhs.currentFileName  &&
        lhs.kick             == rhs.kick             &&
        lhs.snare            == rhs.snare            &&
        lhs.hiHat            == rhs.hiHat            &&
        lhs.bass             == rhs.bass             &&
        lhs.guitar           == rhs.guitar           &&
        lhs.piano            == rhs.piano            &&
        lhs.vocals           == rhs.vocals           &&
        lhs.pads             == rhs.pads             &&
        lhs.kickOnset        == rhs.kickOnset        &&
        lhs.snareOnset       == rhs.snareOnset       &&
        lhs.hiHatOnset       == rhs.hiHatOnset       &&
        lhs.rmsLoudness      == rhs.rmsLoudness      &&
        lhs.peakFrequency    == rhs.peakFrequency    &&
        lhs.spectralCentroid == rhs.spectralCentroid &&
        lhs.spectralFlatness == rhs.spectralFlatness &&
        lhs.zeroCrossingRate == rhs.zeroCrossingRate &&
        lhs.drumEnvelope     == rhs.drumEnvelope
    }

    // Silence / reset
    public static let zero = AudioState()
}

// MARK: - Observable Object Wrapper

@MainActor
public final class RealTimeAudioAnalyzer: ObservableObject {
    
    public enum Mode: Equatable, Sendable { case idle, filePlayback, microphone }
    
    @Published public private(set) var state = AudioState.zero
    
    private let analyzer: AudioAnalyzer
    private var targetMode: Mode = .idle
    private var fileName: String = "No Uploaded Track"

    public init(configuration: AudioAnalyzerConfiguration = AudioAnalyzerConfiguration()) {
        self.analyzer = AudioAnalyzer(configuration: configuration)
        
        // ── Connect Closure Callbacks ──
        
        self.analyzer.onUpdate = { [weak self] frame in
            guard let self = self else { return }
            self.state = AudioState(
                mode: self.targetMode,
                currentFileName: self.fileName,
                kick: frame.kick,
                snare: frame.snare,
                hiHat: frame.hiHat,
                bass: frame.bass,
                guitar: frame.guitar,
                piano: frame.piano,
                vocals: frame.vocals,
                pads: frame.pads,
                kickOnset: frame.kickOnset,
                snareOnset: frame.snareOnset,
                hiHatOnset: frame.hiHatOnset,
                dbfsSpectrum: frame.dbfsSpectrum,
                normalizedSpectrum: frame.normalizedSpectrum,
                barkBands: frame.barkBands,
                eqBands: frame.eqBands,
                rmsLoudness: frame.rmsLoudness,
                peakFrequency: frame.peakFrequency,
                spectralCentroid: frame.spectralCentroid,
                spectralFlatness: frame.spectralFlatness,
                zeroCrossingRate: frame.zeroCrossingRate,
                drumEnvelope: frame.drumEnvelope
            )
        }
        
        self.analyzer.onPlaybackStateChange = { [weak self] isPlaying in
            guard let self = self else { return }
            if isPlaying {
                self.state.mode = self.targetMode
            } else {
                self.state = .zero
                self.state.currentFileName = self.fileName // Preserve track name
            }
        }
        
        self.analyzer.onTrackLoaded = { [weak self] name in
            self?.fileName = name
            self?.state.currentFileName = name
        }
    }

    // MARK: - Playback Routing Methods
    
    public func loadAudioFile(url: URL) {
        stopAllAudio()
        do {
            try analyzer.loadAudioFile(url: url)
            targetMode = .filePlayback
        } catch {
            print("[RealTimeAudioAnalyzer] Failed to load: \(error)")
            targetMode = .idle
        }
    }
    
    public func playAudioFile() {
        targetMode = .filePlayback
        analyzer.play()
    }
    
    public func pauseAudioFile() {
        analyzer.pause()
    }
    
    public func stopAudioFile() {
        analyzer.stop()
    }
    
    public func startMicrophone() {
        targetMode = .microphone
        analyzer.startMicrophone()
    }
    
    public func stopMicrophone() {
        analyzer.stopMicrophone()
    }
    
    public func switchToFilePlayback(url: URL) {
        loadAudioFile(url: url)
        playAudioFile()
    }
    
    public func switchToMicrophone() {
        startMicrophone()
    }

    public func stopAllAudio() {
        switch state.mode {
        case .filePlayback: analyzer.stop()
        case .microphone: analyzer.stopMicrophone()
        case .idle: break
        }
        targetMode = .idle
    }
}
