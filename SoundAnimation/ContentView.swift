//
//  ContentView.swift
//  SoundAnimation
//
//  Created by Ivan Voznyi on 5/17/26.
//

import SwiftUI

// MARK: - App UI
struct ContentView: View {
    @State private var dragRotationX: Float = 0
    @State private var dragRotationY: Float = 0
    @State private var previousDragX: Float = 0
    @State private var previousDragY: Float = 0
    
    @State private var waveAmp: Float = 0.11560847
    @State private var waveFreq: Float = 6.8333335
    @State private var radialBumps: Float = 4.0
    @State private var tubeLength: Float = 0.5
    @State private var globalScale: Float = 1.8488095
    
    // NEW: Component states tied to the sliders
    @State private var chaosComplexity: Float = 1.3174603
    @State private var chaosSpeed: Float = 1.0
    @State private var chaosLayerMix: Float = 0.5 // Start partially mixed to see the effect immediately
    
    //    chaosLayerMix: 0.35978836
    //    chaosComplexity: 1.3174603
    //    chaosSpeed: 1.0
    //    tubeLength: 1.0
    //    globalScale: 1.0
    //    waveAmp: 0.11560847
    //    waveFreq: 6.8333335
    //    radialBumps: 4.0
    
    var body: some View {
        ZStack {
            Color(red: 0.08, green: 0.08, blue: 0.12).ignoresSafeArea()
            
            VStack(spacing: 0) {
                // 3D Engine Canvas Frame
                MetalTubeView(
                    rotationX: dragRotationX, rotationY: dragRotationY,
                    waveAmp: waveAmp, waveFreq: waveFreq, radialBumps: radialBumps,
                    tubeLength: tubeLength, globalScale: globalScale,
                    chaosComplexity: chaosComplexity, chaosSpeed: chaosSpeed, chaosLayerMix: chaosLayerMix
                )
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            self.dragRotationX = self.previousDragX + Float(value.translation.width) / 100.0
                            self.dragRotationY = self.previousDragY + Float(value.translation.height) / 100.0
                        }
                        .onEnded { _ in
                            self.previousDragX = self.dragRotationX
                            self.previousDragY = self.dragRotationY
                        }
                )
                
                // Controls Panel Layout
                ScrollView {
                    VStack(spacing: 8) {
                        Text("Interactive Vertex Displacement Engine")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.bottom, 4)
                        
                        Group {
                            HStack {
                                Text("Chaos Mix").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $chaosLayerMix, in: 0.0...1.0)
                            }
                            HStack {
                                Text("Chaos Density").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $chaosComplexity, in: 1.0...5.0)
                            }
                            HStack {
                                Text("Chaos Speed").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $chaosSpeed, in: 0.1...3.0)
                            }
                        }
                        .padding(.vertical, 2)
                        
                        Divider().background(Color.white.opacity(0.2)).padding(.vertical, 4)
                        
                        Group {
                            HStack {
                                Text("Tube Length").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $tubeLength, in: 1.0...12.0)
                            }
                            HStack {
                                Text("Global Scale").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $globalScale, in: 0.2...2.5)
                            }
                            HStack {
                                Text("Base Wave Amp").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $waveAmp, in: 0.0...0.4)
                            }
                            HStack {
                                Text("Base Wave Freq").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $waveFreq, in: 1.0...10.0)
                            }
                            HStack {
                                Text("Radial Ridges").foregroundColor(.white.opacity(0.7)).frame(width: 110, alignment: .leading)
                                Slider(value: $radialBumps, in: 0.0...12.0, step: 1.0)
                            }
                        }
                    }
                    .font(.footnote)
                    .padding()
                }
                .frame(maxHeight: 280)
                .background(Color.black.opacity(0.75))
                .onChange(of: [chaosLayerMix, chaosComplexity, chaosSpeed, tubeLength, globalScale, waveAmp, waveFreq, radialBumps]) { _,_ in
                    print("""
                                    --- CURRENT METRICS ---
                                    chaosLayerMix: \(chaosLayerMix)
                                    chaosComplexity: \(chaosComplexity)
                                    chaosSpeed: \(chaosSpeed)
                                    tubeLength: \(tubeLength)
                                    globalScale: \(globalScale)
                                    waveAmp: \(waveAmp)
                                    waveFreq: \(waveFreq)
                                    radialBumps: \(radialBumps)
                                    -----------------------
                                    """)
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
