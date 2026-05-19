import SwiftUI
import AVFAudio
import UniformTypeIdentifiers

struct ChaosEngineVisualizerView: View {
    @StateObject private var audioAnalyzer = RealTimeAudioAnalyzer()
    
    @State private var isMicActive = false
    @State private var sensitivity: Float = 0.15
    @State private var isFileImporterPresented = false
    
    // Configuration Bindings
    @State private var waveAmp: Float = 0.115
    @State private var waveFreq: Float = 6.83
    @State private var radialBumps: Float = 4.0
    @State private var tubeLength: Float = 0.5
    @State private var globalScale: Float = 1.2
    @State private var chaosComplexity: Float = 1.32
    @State private var chaosSpeed: Float = 1.0
    @State private var chaosLayerMix: Float = 0.36
    
    @State private var dragOffset = CGSize.zero
    @State private var lastDragOffset = CGSize.zero
    @State private var isHideControl: Bool = true
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            MetalTubeView(
                rotationX: Float(dragOffset.width) * 0.01,
                rotationY: Float(dragOffset.height) * 0.01,
                waveAmp: waveAmp,
                waveFreq: waveFreq,
                radialBumps: radialBumps,
                tubeLength: tubeLength,
                globalScale: globalScale,
                chaosComplexity: chaosComplexity,
                chaosSpeed: chaosSpeed,
                chaosLayerMix: chaosLayerMix,
                audioSensitivity: sensitivity,
                bassEnergy: audioAnalyzer.bassEnergy,
                midEnergy: audioAnalyzer.midEnergy,
                trebleEnergy: audioAnalyzer.trebleEnergy,
                drumsEnergy: audioAnalyzer.drumEnergy
            )
            .gesture(
                DragGesture()
                    .onChanged { gesture in
                        dragOffset = CGSize(
                            width: lastDragOffset.width + gesture.translation.width,
                            height: lastDragOffset.height + gesture.translation.height
                        )
                    }
                    .onEnded { _ in
                        lastDragOffset = dragOffset
                    }
            )
            .ignoresSafeArea()
            
            // Floating Glassmorphism Deck
            VStack {
                HStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading) {
                            Text("CHAOS ENGINE")
                                .font(.system(size: 16, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                            Text("SWIFT METAL AUDIO DYNAMICS")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.gray)
                        }
                        .onTapGesture {
                            isHideControl.toggle()
                        }
                        
                        if !isHideControl {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.white.opacity(0.1))
                                .frame(height: 1)
                            
                            // AUDIO FILE UPLOAD CONTROLS
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("AUDIO TRACK")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.cyan)
                                    Spacer()
                                    Button(action: {
                                        isFileImporterPresented = true
                                    }) {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.system(size: 14))
                                            .foregroundColor(.blue)
                                    }
                                }
                                
                                HStack(spacing: 12) {
                                    Button(action: {
                                        if audioAnalyzer.isPlayingFile {
                                            audioAnalyzer.pauseAudioFile()
                                        } else {
                                            // Switch to file mode and play
                                            if isMicActive {
                                                isMicActive = false
                                            }
                                            audioAnalyzer.playAudioFile()
                                        }
                                    }) {
                                        Image(systemName: audioAnalyzer.isPlayingFile ? "pause.fill" : "play.fill")
                                            .foregroundColor(.white)
                                            .frame(width: 28, height: 28)
                                            .background(Color.blue.opacity(0.8))
                                            .cornerRadius(6)
                                    }
                                    
                                    Text(audioAnalyzer.currentFileName)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.gray)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .fileImporter(isPresented: $isFileImporterPresented, allowedContentTypes: [.audio]) { result in
                                switch result {
                                case .success(let url):
                                    if url.startAccessingSecurityScopedResource() {
                                        // Switch to file mode
                                        if isMicActive {
                                            isMicActive = false
                                        }
                                        audioAnalyzer.switchToFilePlayback(url: url)
                                        url.stopAccessingSecurityScopedResource()
                                    }
                                case .failure(let error):
                                    print("File selection failed: \(error.localizedDescription)")
                                }
                            }
                            
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.white.opacity(0.1))
                                .frame(height: 1)
                            
                            // REAL-TIME MICROPHONE CONTROLS
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("MIC INPUT ACTIVE")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.cyan)
                                    Spacer()
                                    Toggle("", isOn: $isMicActive)
                                        .labelsHidden()
                                        .toggleStyle(SwitchToggleStyle(tint: .blue))
                                        .onChange(of: isMicActive) { _, active in
                                            if active {
                                                audioAnalyzer.switchToMicrophone()
                                                sensitivity = 1.1
                                            } else {
                                                audioAnalyzer.stopMicrophone()
                                                sensitivity = 0.1
                                            }
                                        }
                                }
                                
                                VStack(alignment: .leading) {
                                    HStack {
                                        Text("SENSITIVITY")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.gray)
                                        Spacer()
                                        Text(String(format: "%.2fx", sensitivity))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.cyan)
                                    }
                                    Slider(value: $sensitivity, in: 0...3, step: 0.05)
                                        .accentColor(.cyan)
                                }
                            }
                            
                            // Real-time visual frequency bands
                            HStack(spacing: 3) {
                                let barHeights: [Float] = [
                                    audioAnalyzer.bassEnergy * 80,
                                    audioAnalyzer.midEnergy * 100,
                                    audioAnalyzer.trebleEnergy * 140
                                ]
                                ForEach(0..<3) { idx in
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(idx == 0 ? Color.red : idx == 1 ? Color.purple : Color.cyan)
                                        .frame(width: 25, height: CGFloat(max(4, barHeights[idx])))
                                }
                            }
                            .frame(height: 35, alignment: .bottom)
                            
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.white.opacity(0.1))
                                .frame(height: 1)
                            
                            // Parameters sliders block
                            ScrollView(showsIndicators: false) {
                                VStack(spacing: 12) {
                                    customSlider(title: "WAVE AMP", value: $waveAmp, range: 0...0.5, format: "%.3f")
                                    customSlider(title: "WAVE FREQ", value: $waveFreq, range: 1...25, format: "%.2f")
                                    customSlider(title: "RADIAL BUMPS", value: $radialBumps, range: 1...24, format: "%.0f")
                                    customSlider(title: "CHAOS MIX", value: $chaosLayerMix, range: 0...1, format: "%.2f")
                                    customSlider(title: "COMPLEXITY", value: $chaosComplexity, range: 0.1...5, format: "%.2f")
                                    customSlider(title: "CHAOS SPEED", value: $chaosSpeed, range: 0...3, format: "%.2f")
                                }
                            }
                        }
                    }
                    .padding(18)
                    .frame(width: 300, height: isHideControl ? 50 : 500)
                    .background(Color.black.opacity(0.75).blur(radius: 0.5))
                    .cornerRadius(24)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )
                    .padding()
                }
                Spacer()
            }
            .allowsHitTesting(true)
        }
        .onDisappear {
            // Clean up when view disappears
            audioAnalyzer.stopAllAudio()
        }
    }
    
    private func customSlider(title: String, value: Binding<Float>, range: ClosedRange<Float>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.8))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.cyan)
            }
            Slider(value: value, in: range)
                .accentColor(.blue)
        }
    }
}

#Preview {
    ChaosEngineVisualizerView()
}
