import SwiftUI
import Combine
import AVFoundation

@MainActor
public final class RealTimeAudioAnalyzer: ObservableObject {
    
    // MARK: - Published Visual Data
    @Published public var drumEnergy: Float = 0.0
    @Published public var bassEnergy: Float = 0.0
    @Published public var midEnergy: Float = 0.0
    @Published public var trebleEnergy: Float = 0.0
    @Published public var spectrumData: [Float] = []
    @Published public var eqBands: [Float] = []
    @Published public var currentFileName: String = "No Uploaded Track"
    
    // MARK: - State Management
    @Published public private(set) var activeMode: Mode = .idle
    
    public enum Mode {
        case idle
        case filePlayback
        case microphone
    }
    
    public var isPlayingFile: Bool { activeMode == .filePlayback }
    public var isMicrophoneActive: Bool { activeMode == .microphone }
    
    // MARK: - Private Properties
    private let analyzer = AudioAnalyzer()
    private var targetMode: Mode = .idle
    private let delegateProxy: AudioAnalyzerDelegateProxy
    
    // MARK: - Init
    public init() {
        let proxy = AudioAnalyzerDelegateProxy()
        self.delegateProxy = proxy
        analyzer.delegate = proxy
        proxy.target = self
    }
    
    // MARK: - File Playback
    public func loadAudioFile(url: URL) {
        stopAllAudio()
        
        do {
            try analyzer.loadAudioFile(url: url)
            targetMode = .filePlayback
            
            let filename = url.lastPathComponent
            currentFileName = filename
        } catch {
            print("Failed to load audio file: \(error)")
            targetMode = .idle
            activeMode = .idle
        }
    }
    
    public func playAudioFile() {
        guard currentFileName != "No Uploaded Track" else { return }
        
        if activeMode == .microphone {
            stopMicrophone()
        }
        
        targetMode = .filePlayback
        analyzer.play()
    }
    
    public func pauseAudioFile() {
        guard activeMode == .filePlayback else { return }
        analyzer.pause()
    }
    
    public func stopAudioFile() {
        guard activeMode == .filePlayback else { return }
        analyzer.stop()
    }
    
    // MARK: - Microphone
    public func startMicrophone() {
        if activeMode == .filePlayback {
            stopAudioFile()
        }
        
        targetMode = .microphone
        analyzer.startMicrophone()
    }
    
    public func stopMicrophone() {
        guard activeMode == .microphone else { return }
        analyzer.stopMicrophone()
    }
    
    // MARK: - Universal Routing
    public func stopAllAudio() {
        switch activeMode {
        case .filePlayback:
            analyzer.stop()
        case .microphone:
            analyzer.stopMicrophone()
        case .idle:
            break
        }
        targetMode = .idle
    }
    
    public func switchToFilePlayback(url: URL) {
        loadAudioFile(url: url)
        playAudioFile()
    }
    
    public func switchToMicrophone() {
        startMicrophone()
    }
    
    // MARK: - Internal Methods (called by proxy on main thread)
    internal func handleAudioUpdate(bands: AudioBandData, spectrum: [Float], eqBands: [Float]) {
        self.drumEnergy = bands.drums
        self.bassEnergy = bands.bass
        self.midEnergy = bands.mids
        self.trebleEnergy = bands.treble
        self.spectrumData = spectrum
        self.eqBands = eqBands
    }
    
    internal func handlePlaybackStateChange(isPlaying: Bool) {
        if isPlaying {
            self.activeMode = self.targetMode
        } else {
            self.activeMode = .idle
            self.drumEnergy = 0.0
            self.bassEnergy = 0.0
            self.midEnergy = 0.0
            self.trebleEnergy = 0.0
            self.spectrumData = []
            self.eqBands = []
        }
    }
    
    internal func handleTrackLoaded(name: String) {
        self.currentFileName = name
    }
}

private class AudioAnalyzerDelegateProxy: NSObject, AudioAnalyzerDelegate, @unchecked Sendable {
    weak var target: RealTimeAudioAnalyzer?
    
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didUpdate bands: AudioBandData, spectrum: [Float], eqBands: [Float]) {
        Task { @MainActor [weak self] in
            self?.target?.handleAudioUpdate(bands: bands, spectrum: spectrum, eqBands: eqBands)
        }
    }
    
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didChangePlaybackState isPlaying: Bool) {
        Task { @MainActor [weak self] in
            self?.target?.handlePlaybackStateChange(isPlaying: isPlaying)
        }
    }
    
    func audioAnalyzer(_ analyzer: AudioAnalyzer, didLoadTrack name: String) {
        Task { @MainActor [weak self] in
            self?.target?.handleTrackLoaded(name: name)
        }
    }
}
