// MARK: - RealTimeAudioAnalyzer (Fixed)
import SwiftUI
import Combine

public final class RealTimeAudioAnalyzer: ObservableObject, AudioAnalyzerDelegate {
    
    @Published public var bassEnergy: Float = 0.0
    @Published public var midEnergy: Float = 0.0
    @Published public var trebleEnergy: Float = 0.0
    
    @Published public var isPlayingFile: Bool = false
    @Published public var currentFileName: String = "No Uploaded Track"
    
    private let analyzer = AudioAnalyzer()
    
    public init() {
        analyzer.delegate = self
    }
    
    // MARK: - File Playback Intents
    
    public func loadAudioFile(url: URL) {
        // Reset state
        stopMonitoring()
        
        do {
            try analyzer.loadAudioFile(url: url)
        } catch {
            print("Failed to load audio file: \(error)")
        }
    }
    
    public func playAudioFile() {
        stopMonitoring()
        analyzer.play()
    }
    
    public func pauseAudioFile() {
        analyzer.pause()
    }
    
    // MARK: - Microphone Intents
    
    public func startMonitoring() {
        analyzer.pause()
    }
    
    public func stopMonitoring() {
    }
    
    // MARK: - AudioAnalyzerDelegate
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didUpdate bands: AudioBandData, frequencyData: [Float]) {
        self.bassEnergy = bands.bass
        self.midEnergy = bands.mids
        self.trebleEnergy = bands.treble
    }
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didChangePlaybackState isPlaying: Bool) {
        self.isPlayingFile = isPlaying && (analyzer.currentTrackName != "No Uploaded Track" && analyzer.currentTrackName != "Microphone Input")
    }
    
    public func audioAnalyzer(_ analyzer: AudioAnalyzer, didLoadTrack name: String) {
        self.currentFileName = name
    }
}
