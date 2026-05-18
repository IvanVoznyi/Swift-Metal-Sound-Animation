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
    
    // NEW: Bridge parameters
    var chaosComplexity: Float = 1.3174603
    var chaosSpeed: Float = 1.0
    var chaosLayerMix: Float = 0.35978836
    
    var colorPrimary: Color = Color(red: 0.7, green: 0.6, blue: 1.0)
    var colorSecondary: Color = Color(red: 1.0, green: 0.8, blue: 0.7)
    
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
        mtkView.clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        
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
        }
    }
}

// MARK: - 3D Math & Geometry
struct MatrixMath {
    static func perspective(fov: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fov * 0.5)
        let x = y / aspect
        let zRange = far - near
        return simd_float4x4(
            SIMD4<Float>(x, 0, 0, 0), SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, far / zRange, 1), SIMD4<Float>(0, 0, -(far * near) / zRange, 0)
        )
    }
    
    static func rotation(angle: Float, axis: SIMD3<Float>) -> simd_float4x4 {
        let c = cos(angle)
        let s = sin(angle)
        let a = normalize(axis)
        let x = a.x, y = a.y, z = a.z, mc = 1 - c
        return simd_float4x4(
            SIMD4<Float>(c + x*x*mc, x*y*mc + z*s, x*z*mc - y*s, 0),
            SIMD4<Float>(x*y*mc - z*s, c + y*y*mc, y*z*mc + x*s, 0),
            SIMD4<Float>(x*z*mc + y*s, y*z*mc - x*s, c + z*z*mc, 0),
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
        
        // Same count as old vertices.count / 2
        let totalVertices = lengthSegments * radialSegments
        var vertices = [SIMD3<Float>](repeating: .zero, count: totalVertices)
        
        let halfLength = length / 2.0
        let zStep = length / Float(lengthSegments)
        
        vertices.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: lengthSegments) { i in
                let z = -halfLength + Float(i) * zStep
                let base = i * radialSegments   // no *2
                
                for j in 0..<radialSegments {
                    buffer[base + j] = SIMD3<Float>(points[j].x, points[j].y, z)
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
            DispatchQueue.concurrentPerform(iterations: ringCount) { i in
                let z = -halfLength + Float(i) * zStep
                let base = i * radialSegments * 2
                
                // Avoid % inside the hot loop — handle wrap-around once, outside
                for j in 0..<(radialSegments - 1) {
                    let p1 = points[j]
                    let p2 = points[j + 1]
                    buffer[base + j * 2]     = SIMD3<Float>(p1.x, p1.y, z)
                    buffer[base + j * 2 + 1] = SIMD3<Float>(p2.x, p2.y, z)
                }
                // Last segment wraps back to points[0]
                let last = radialSegments - 1
                let pLast = points[last]
                buffer[base + last * 2]     = SIMD3<Float>(pLast.x, pLast.y, z)
                buffer[base + last * 2 + 1] = SIMD3<Float>(points[0].x, points[0].y, z)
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
    
    var startDate = Date()
    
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
    
    var colorPrimary: SIMD3<Float> = SIMD3<Float>(0.7, 0.6, 1.0)
    var colorSecondary: SIMD3<Float> = SIMD3<Float>(1.0, 0.8, 0.7)
    
    private let baseTubeRadius: Float = 0.6
    private let baseTubeLength: Float = 0.5
    private let ringsRadialSegments: Int = 4350
    private let ringsLengthSegments: Int = 2450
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
    
    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(), let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        
        let time = Float(Date().timeIntervalSince(startDate))
        let aspect = Float(view.bounds.width / view.bounds.height)
        let projection = MatrixMath.perspective(fov: .pi / 3, aspect: aspect, near: 0.1, far: 20.0)
        
        let dragRotX = MatrixMath.rotation(angle: dragRotationX, axis: SIMD3<Float>(0, 1, 0))
        let dragRotY = MatrixMath.rotation(angle: dragRotationY, axis: SIMD3<Float>(1, 0, 0))
        
        var modelView = dragRotY * dragRotX
        modelView.columns.3.z = 3.5
        
        var uniforms = Uniforms(
            modelViewProjectionMatrix: projection * modelView,
            time: time,
            lengthWaveAmp: waveAmp,
            lengthWaveFreq: waveFreq,
            radialBumps: radialBumps,
            tubeLength: tubeLength,
            globalScale: globalScale,
            chaosComplexity: chaosComplexity,
            chaosSpeed: chaosSpeed,
            chaosLayerMix: chaosLayerMix,
            colorPrimary: colorPrimary,
            colorSecondary: colorSecondary
        )
        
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
    /// Converts a SwiftUI Color into a SIMD3<Float> (RGB) for Metal shaders.
    var simd3: SIMD3<Float> {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        
        #if canImport(UIKit)
        // iOS, tvOS, visionOS
        UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: nil)
        
        #elseif canImport(AppKit)
        // macOS
        // Note: NSColor requires conversion to a standard RGB color space first
        let nsColor = NSColor(self).usingColorSpace(.deviceRGB) ?? NSColor(red: 0, green: 0, blue: 0, alpha: 1)
        nsColor.getRed(&red, green: &green, blue: &blue, alpha: nil)
        #endif
        
        return SIMD3<Float>(Float(red), Float(green), Float(blue))
    }
}

#Preview {
    ContentView()
}
