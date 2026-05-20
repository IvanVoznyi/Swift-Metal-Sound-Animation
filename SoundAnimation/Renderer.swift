import SwiftUI
import MetalKit
import simd
import Accelerate

#if os(macOS)
typealias MetalViewRepresentable = NSViewRepresentable
#else
typealias MetalViewRepresentable = UIViewRepresentable
#endif

// MARK: - SwiftUI Bridge
struct MetalTubeView: MetalViewRepresentable {
    var rotationX: Float = 0.0
    var rotationY: Float = 0.0
    var waveAmp: Float = 0.11560847
    var waveFreq: Float = 6.8333335
    var radialBumps: Float = 4.0
    var tubeLength: Float = 0.5
    var globalScale: Float = 1.8488095
    
    var chaosComplexity: Float = 1.3174603
    var chaosSpeed: Float = 1.0
    var chaosLayerMix: Float = 0.35978836
    
    var audioSensitivity: Float = 1.50
    var bassEnergy: Float = 0.0
    var midEnergy: Float = 0.0
    var trebleEnergy: Float = 0.0
    var drumsEnergy: Float = 0.0
    
    var colorPrimary: Color = Color(red: 0.7, green: 0.6, blue: 1.0)
    var colorSecondary: Color = Color(red: 1.0, green: 0.8, blue: 0.7)
    var backgroundColor: Color = Color.black

    class Coordinator { var renderer: Renderer? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    
#if os(macOS)
    func makeNSView(context: Context) -> MTKView {
        return setupMTKView(context: context)
    }
    
    func updateNSView(_ nsView: MTKView, context: Context) {
        updateRenderer(nsView, context: context)
    }
#else
    func makeUIView(context: Context) -> MTKView {
        return setupMTKView(context: context)
    }
    
    func updateUIView(_ uiView: MTKView, context: Context) {
        updateRenderer(uiView, context: context)
    }
#endif
    
    private func setupMTKView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.device = MTLCreateSystemDefaultDevice()
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.preferredFramesPerSecond = 60
        mtkView.clearColor = backgroundColor.mtlClearColor
        
        if let renderer = Renderer(metalView: mtkView) {
            mtkView.delegate = renderer
            context.coordinator.renderer = renderer
        }
        return mtkView
    }
    
    private func updateRenderer(_ view: MTKView, context: Context) {
        if let renderer = context.coordinator.renderer {
            renderer.dragRotationX = rotationX
            renderer.dragRotationY = rotationY
            renderer.waveAmp = waveAmp
            renderer.waveFreq = waveFreq
            renderer.radialBumps = radialBumps
            renderer.tubeLength = tubeLength
            renderer.globalScale = globalScale
            
            renderer.chaosComplexity = chaosComplexity
            renderer.chaosSpeed = chaosSpeed
            renderer.chaosLayerMix = chaosLayerMix
            
            renderer.colorPrimary = colorPrimary.simd3
            renderer.colorSecondary = colorSecondary.simd3
            
            renderer.audioSensitivity = audioSensitivity
            renderer.derivedBass = bassEnergy
            renderer.derivedMids = midEnergy
            renderer.derivedTreble = trebleEnergy
            renderer.derivedDrums = drumsEnergy
        }
    }
}

// MARK: - 3D Math & Geometry
struct MatrixMath {
    
    /// Creates a perspective projection matrix.
    static func perspective(fovRadians: Float, aspectRatio: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let yScale = 1.0 / tan(fovRadians * 0.5)
        let xScale = yScale / aspectRatio
        let depthRange = farZ - nearZ
        
        return simd_float4x4(
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, farZ / depthRange, 1),
            SIMD4<Float>(0, 0, -(farZ * nearZ) / depthRange, 0)
        )
    }
    
    /// Creates a rotation matrix around an arbitrary 3D axis.
    static func rotation(angleRadians: Float, axis: SIMD3<Float>) -> simd_float4x4 {
        let cosine = cos(angleRadians)
        let sine = sin(angleRadians)
        let oneMinusCosine = 1.0 - cosine
        
        let normalizedAxis = normalize(axis)
        let axisX = normalizedAxis.x
        let axisY = normalizedAxis.y
        let axisZ = normalizedAxis.z
        
        return simd_float4x4(
            SIMD4<Float>(cosine + axisX * axisX * oneMinusCosine,
                         axisX * axisY * oneMinusCosine + axisZ * sine,
                         axisX * axisZ * oneMinusCosine - axisY * sine,
                         0),
            
            SIMD4<Float>(axisX * axisY * oneMinusCosine - axisZ * sine,
                         cosine + axisY * axisY * oneMinusCosine,
                         axisY * axisZ * oneMinusCosine + axisX * sine,
                         0),
            
            SIMD4<Float>(axisX * axisZ * oneMinusCosine + axisY * sine,
                         axisY * axisZ * oneMinusCosine - axisX * sine,
                         cosine + axisZ * axisZ * oneMinusCosine,
                         0),
            
            SIMD4<Float>(0, 0, 0, 1)
        )
    }
}

class TubeGenerator {
    private static func circlePoints(radius: Float, segments: Int) -> [SIMD2<Float>] {
        let angleStep = 2.0 * Float.pi / Float(segments)
        
        // Build all angles at once, then batch-compute sin/cos via vForce
        let angles = (0..<segments).map { Float($0) * angleStep }
        let cosValues = vForce.cos(angles)           // SIMD batch — much faster than per-element cos()
        let sinValues = vForce.sin(angles)
        
        // Batch-multiply radius in one vDSP pass instead of per-element
        let xs = vDSP.multiply(radius, cosValues)
        let ys = vDSP.multiply(radius, sinValues)
        
        return (0..<segments).map { SIMD2<Float>(xs[$0], ys[$0]) }
    }
    
    static func generateMesh(baseRadius: Float, length: Float, radialSegments: Int, lengthSegments: Int) -> [SIMD3<Float>] {
        let points = circlePoints(radius: baseRadius, segments: radialSegments)
        
        let totalVertices = lengthSegments * radialSegments
        var vertices = [SIMD3<Float>](repeating: .zero, count: totalVertices)
        
        let halfLength = length / 2.0
        let zStep = length / Float(lengthSegments)
        
        vertices.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            
            // 1. Convert the memory pointer into a raw Integer.
            // Integers are strictly @Sendable, so the compiler stops panicking.
            let addressBits = Int(bitPattern: baseAddress)
            
            DispatchQueue.concurrentPerform(iterations: lengthSegments) { i in
                // 2. Re-create the pointer inside the thread from the integer
                guard let threadSafePointer = UnsafeMutablePointer<SIMD3<Float>>(bitPattern: addressBits) else { return }
                
                let z = -halfLength + Float(i) * zStep
                let base = i * radialSegments
                
                for j in 0..<radialSegments {
                    // 3. Write directly to memory using pointer arithmetic
                    threadSafePointer[base + j] = SIMD3<Float>(points[j].x, points[j].y, z)
                }
            }
        }
        return vertices
    }
    
    static func generateRings(baseRadius: Float, length: Float, radialSegments: Int, lengthSegments: Int) -> [SIMD3<Float>] {
        let points = circlePoints(radius: baseRadius, segments: radialSegments)
        let ringCount = lengthSegments + 1
        let totalVertices = ringCount * radialSegments * 2
        var vertices = [SIMD3<Float>](repeating: .zero, count: totalVertices)
        
        let halfLength = length / 2.0
        let zStep = length / Float(lengthSegments)
        
        vertices.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            
            // 1. Convert memory pointer to Sendable Int
            let addressBits = Int(bitPattern: baseAddress)
            
            DispatchQueue.concurrentPerform(iterations: ringCount) { i in
                // 2. Reconstruct pointer safely inside the thread
                guard let threadSafePointer = UnsafeMutablePointer<SIMD3<Float>>(bitPattern: addressBits) else { return }
                
                let z = -halfLength + Float(i) * zStep
                let base = i * radialSegments * 2
                
                // Avoid % inside the hot loop — handle wrap-around once, outside
                for j in 0..<(radialSegments - 1) {
                    let p1 = points[j]
                    let p2 = points[j + 1]
                    
                    // 3. Write directly to memory via our reconstructed pointer
                    threadSafePointer[base + j * 2]     = SIMD3<Float>(p1.x, p1.y, z)
                    threadSafePointer[base + j * 2 + 1] = SIMD3<Float>(p2.x, p2.y, z)
                }
                
                // Last segment wraps back to points[0]
                let last = radialSegments - 1
                let pLast = points[last]
                threadSafePointer[base + last * 2]     = SIMD3<Float>(pLast.x, pLast.y, z)
                threadSafePointer[base + last * 2 + 1] = SIMD3<Float>(points[0].x, points[0].y, z)
            }
        }
        return vertices
    }
}

struct Uniforms {
    var modelViewProjectionMatrix: simd_float4x4
    
    var time: Float
    var lengthWaveAmp: Float
    var lengthWaveFreq: Float
    var radialBumps: Float
    
    var tubeLength: Float
    var globalScale: Float
    var chaosComplexity: Float
    var chaosSpeed: Float
    
    var chaosLayerMix: Float
    
    // --- MEMORY ALIGNMENT PADDING ---
    // The floats above take up 36 bytes (9 * 4).
    // SIMD3<Float> requires a 16-byte boundary, so we need 12 bytes of padding
    // to push the next variable to exactly the 48-byte mark.
    private var _padding1: Float = 0
    private var _padding2: Float = 0
    private var _padding3: Float = 0
    
    // Now these will sit perfectly in memory where Metal expects them!
    var colorPrimary: SIMD3<Float>
    var colorSecondary: SIMD3<Float>
    
    init(modelViewProjectionMatrix: simd_float4x4,
         time: Float,
         lengthWaveAmp: Float,
         lengthWaveFreq: Float,
         radialBumps: Float,
         tubeLength: Float,
         globalScale: Float,
         chaosComplexity: Float,
         chaosSpeed: Float,
         chaosLayerMix: Float,
         colorPrimary: SIMD3<Float>,
         colorSecondary: SIMD3<Float>) {
        
        self.modelViewProjectionMatrix = modelViewProjectionMatrix
        self.time = time
        self.lengthWaveAmp = lengthWaveAmp
        self.lengthWaveFreq = lengthWaveFreq
        self.radialBumps = radialBumps
        self.tubeLength = tubeLength
        self.globalScale = globalScale
        self.chaosComplexity = chaosComplexity
        self.chaosSpeed = chaosSpeed
        self.chaosLayerMix = chaosLayerMix
        
        self.colorPrimary = colorPrimary
        self.colorSecondary = colorSecondary
        
        // Ensure padding is zeroed out
        self._padding1 = 0
        self._padding2 = 0
        self._padding3 = 0
    }
}

class Renderer: NSObject, MTKViewDelegate {
    var device: MTLDevice!
    var commandQueue: MTLCommandQueue!
    var pipelineState: MTLRenderPipelineState!
    
    var vertexBuffer: MTLBuffer!
    var vertexCount: Int = 0
    
    var ringsBuffer: MTLBuffer!
    var ringsVertexCount: Int = 0
    
    var startTime: CFTimeInterval = CACurrentMediaTime()

    var dragRotationX: Float = 0
    var dragRotationY: Float = 0
    var waveAmp: Float = 0.11560847
    var waveFreq: Float = 6.8333335
    var radialBumps: Float = 4.0
    var tubeLength: Float = 1.0
    var globalScale: Float = 1.0
    
    var chaosComplexity: Float = 1.3174603
    var chaosSpeed: Float = 1.0
    var chaosLayerMix: Float = 0.35978836
    
    var audioSensitivity: Float = 1.50
    var derivedBass: Float = 0.0
    var derivedMids: Float = 0.0
    var derivedTreble: Float = 0.0
    var derivedDrums: Float = 0.0
    
    var colorPrimary: SIMD3<Float> = SIMD3<Float>(0.7, 0.6, 1.0)
    var colorSecondary: SIMD3<Float> = SIMD3<Float>(1.0, 0.8, 0.7)

    private let baseTubeRadius: Float = 0.6
    private let baseTubeLength: Float = 0.5
    private let ringsRadialSegments: Int = 3350
    private let ringsLengthSegments: Int = 1450
    private let ringsDrawStart: Int = 0
    // Derived — computed once at class level, never again
    private lazy var ringsDrawCount: Int = { ringsLengthSegments / 2 }()
    private lazy var verticesPerRing: Int = { ringsRadialSegments * 2 }()
    
    init?(metalView: MTKView) {
        super.init()
        self.device = metalView.device
        self.commandQueue = device.makeCommandQueue()
        
        guard let library = device.makeDefaultLibrary(),
              let vertexFunction = library.makeFunction(name: "vertexMain"),
              let fragmentFunction = library.makeFunction(name: "fragmentMain") else { return nil }
        
        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float3
        vertexDescriptor.attributes[0].offset = 0
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<SIMD3<Float>>.stride
        
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.vertexDescriptor = vertexDescriptor
        pipelineDescriptor.colorAttachments[0].pixelFormat = metalView.colorPixelFormat
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
        pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        
        do { pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor) } catch { return nil }
        
        let vertices = TubeGenerator.generateMesh(
            baseRadius: baseTubeRadius,
            length: baseTubeLength,
            radialSegments: 350,
            lengthSegments: 450
        )
        self.vertexCount = vertices.count
        let cylinderSize = vertices.count * MemoryLayout<SIMD3<Float>>.stride
        self.vertexBuffer = device.makeBuffer(bytes: vertices, length: cylinderSize, options: .storageModeShared)
        
        let verticesRings = TubeGenerator.generateRings(
            baseRadius: baseTubeRadius,
            length: baseTubeLength,
            radialSegments: ringsRadialSegments,
            lengthSegments: ringsLengthSegments
        )
        self.ringsVertexCount = verticesRings.count
        let ringsSize = verticesRings.count * MemoryLayout<SIMD3<Float>>.stride
        self.ringsBuffer = device.makeBuffer(bytes: verticesRings, length: ringsSize, options: .storageModeShared)
        
        let dataSize = vertices.count * MemoryLayout<SIMD3<Float>>.stride
        self.vertexBuffer = device.makeBuffer(bytes: vertices, length: dataSize, options: .storageModeShared)
    }
    
    private func buildUniforms(time: Float, projection: float4x4, modelView: float4x4) -> Uniforms {
        let bassImpact    = derivedBass    * audioSensitivity
        let drumsImpact   = derivedDrums   * audioSensitivity
        let midImpact     = derivedMids    * audioSensitivity
        let trebleImpact  = derivedTreble  * audioSensitivity
 
        let dynamicWaveAmp        = waveAmp       + (bassImpact * 0.22)
        let dynamicGlobalScale    = globalScale   * (1.0 + (drumsImpact * 0.5))
        let dynamicChaosMix       = (chaosLayerMix + (midImpact * 0.3)).clamped(to: 0...1)
        let dynamicChaosComplexity = chaosComplexity + (trebleImpact * 1.5)
        let dynamicChaosSpeed     = chaosSpeed    + (trebleImpact * 2.2)
 
        return Uniforms(
            modelViewProjectionMatrix: projection * modelView,
            time:              time,
            lengthWaveAmp:     dynamicWaveAmp,
            lengthWaveFreq:    waveFreq,
            radialBumps:       radialBumps,
            tubeLength:        tubeLength,
            globalScale:       dynamicGlobalScale,
            chaosComplexity:   dynamicChaosComplexity,
            chaosSpeed:        dynamicChaosSpeed,
            chaosLayerMix:     dynamicChaosMix,
            colorPrimary:      colorPrimary,
            colorSecondary:    colorSecondary
        )
    }
    
    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(), let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
    
        let time = Float(CACurrentMediaTime() - startTime)
        let aspect = Float(view.bounds.width / view.bounds.height)
        let projection = MatrixMath.perspective(fovRadians: .pi / 3, aspectRatio: aspect, nearZ: 0.1, farZ: 20.0)
        
        let dragRotX = MatrixMath.rotation(angleRadians: dragRotationX, axis: SIMD3<Float>(0, 1, 0))
        let dragRotY = MatrixMath.rotation(angleRadians: dragRotationY, axis: SIMD3<Float>(1, 0, 0))
        
        var modelView = dragRotY * dragRotX
        modelView.columns.3.z = 3.5
        
        var uniforms = buildUniforms(time: time, projection: projection, modelView: modelView)
        
        renderEncoder.setRenderPipelineState(pipelineState)
        
        // Let's create a layer tag indicator
        var layerType: Float = 0.0
        renderEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        
        // --- DRAW CALL 1: THE SILK SOLID FIGURE ---
        layerType = 0.0 // 0 means solid silk mesh layer
        renderEncoder.setFragmentBytes(&layerType, length: MemoryLayout<Float>.stride, index: 2)
        
        renderEncoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        renderEncoder.setTriangleFillMode(.fill) // Solid mesh layout
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertexCount)
        
        // --- DRAW CALL 2: THE HIGH-DENSITY HOOPS ---
        layerType = 1.0 // 1 means sharp wire loop layer
        renderEncoder.setFragmentBytes(&layerType, length: MemoryLayout<Float>.stride, index: 2)
        
        renderEncoder.setVertexBuffer(ringsBuffer, offset: 0, index: 0)
        
        renderEncoder.drawPrimitives(
            type: .line,
            vertexStart: ringsDrawStart * verticesPerRing,
            vertexCount: ringsDrawCount * verticesPerRing
        )
        // --- Close loop ---
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
    
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}

extension Color {
    
    // MARK: - Private Core Extraction
    
    /// Extracts the RGBA components safely across iOS and macOS.
    private var rgbaComponents: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        
        #if canImport(UIKit)
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #elseif canImport(AppKit)
        let nsColor = NSColor(self).usingColorSpace(.deviceRGB) ?? NSColor(red: 0, green: 0, blue: 0, alpha: 1)
        nsColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        
        return (r, g, b, a)
    }
    
    // MARK: - Public Metal Outputs
    
    /// Converts a SwiftUI Color into a SIMD3<Float> (RGB) for Metal shaders.
    var simd3: SIMD3<Float> {
        let components = self.rgbaComponents
        // We drop the alpha here since SIMD3 only needs RGB
        return SIMD3<Float>(Float(components.red), Float(components.green), Float(components.blue))
    }
    
    /// Converts a SwiftUI Color into an MTLClearColor for the Metal View background.
    var mtlClearColor: MTLClearColor {
        let components = self.rgbaComponents
        return MTLClearColor(red: Double(components.red),
                             green: Double(components.green),
                             blue: Double(components.blue),
                             alpha: Double(components.alpha))
    }
}

extension Float {
    func clamped(to range: ClosedRange<Float>) -> Float {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

#Preview {
    ContentView()
}
