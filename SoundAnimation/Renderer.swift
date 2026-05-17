import SwiftUI
import MetalKit
import simd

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
    static func generateCylinder(baseRadius: Float, length: Float, radialSegments: Int, lengthSegments: Int) -> [SIMD3<Float>] {
        var vertices: [SIMD3<Float>] = []
        let halfLength = length / 2.0
        
        for i in 0..<lengthSegments {
            let z1 = -halfLength + (Float(i) / Float(lengthSegments)) * length
            let z2 = -halfLength + (Float(i + 1) / Float(lengthSegments)) * length
            
            for j in 0...radialSegments {
                let theta = Float(j) * 2.0 * .pi / Float(radialSegments)
                let cosTheta = cos(theta)
                let sinTheta = sin(theta)
                
                vertices.append(SIMD3<Float>(baseRadius * cosTheta, baseRadius * sinTheta, z1))
                vertices.append(SIMD3<Float>(baseRadius * cosTheta, baseRadius * sinTheta, z2))
            }
        }
        return vertices
    }
}

// MARK: - Metal Setup
struct Uniforms {
    var modelViewProjectionMatrix: simd_float4x4
    var time: Float
    var lengthWaveAmp: Float
    var lengthWaveFreq: Float
    var radialBumps: Float
    var tubeLength: Float
    var globalScale: Float
    
    // UPDATED: Perfect 1:1 match with your new Metal layout parameters
    var chaosComplexity: Float
    var chaosSpeed: Float
    var chaosLayerMix: Float
}

class Renderer: NSObject, MTKViewDelegate {
    var device: MTLDevice!
    var commandQueue: MTLCommandQueue!
    var pipelineState: MTLRenderPipelineState!
    var vertexBuffer: MTLBuffer!
    var vertexCount: Int = 0
    var startDate = Date()
    
    var dragRotationX: Float = 0
    var dragRotationY: Float = 0
    var waveAmp: Float = 0.11560847
    var waveFreq: Float = 6.8333335
    var radialBumps: Float = 4.0
    var tubeLength: Float = 1.0
    var globalScale: Float = 1.0
    
    // NEW: Local pipeline states for the organic chaos math
    var chaosComplexity: Float = 1.3174603
    var chaosSpeed: Float = 1.0
    var chaosLayerMix: Float = 0.35978836
    
//    chaosLayerMix: 0.35978836
//    chaosComplexity: 1.3174603
//    chaosSpeed: 1.0
//    tubeLength: 1.0
//    globalScale: 1.0
//    waveAmp: 0.11560847
//    waveFreq: 6.8333335
//    radialBumps: 4.0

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
        
        let vertices = TubeGenerator.generateCylinder(baseRadius: 0.6, length: 0.5, radialSegments: 900, lengthSegments: 900)
        self.vertexCount = vertices.count
        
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
            chaosLayerMix: chaosLayerMix
        )

        renderEncoder.setRenderPipelineState(pipelineState)
        renderEncoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        renderEncoder.setTriangleFillMode(.lines)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertexCount)
        
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
}

// MARK: - SwiftUI Bridge
struct MetalTubeView: UIViewRepresentable {
    var rotationX: Float
    var rotationY: Float
    var waveAmp: Float
    var waveFreq: Float
    var radialBumps: Float
    var tubeLength: Float
    var globalScale: Float
    
    // NEW: Bridge parameters
    var chaosComplexity: Float
    var chaosSpeed: Float
    var chaosLayerMix: Float
    
    class Coordinator { var renderer: Renderer? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    
    func makeUIView(context: Context) -> MTKView {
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
    
    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.dragRotationX = rotationX
        context.coordinator.renderer?.dragRotationY = rotationY
        context.coordinator.renderer?.waveAmp = waveAmp
        context.coordinator.renderer?.waveFreq = waveFreq
        context.coordinator.renderer?.radialBumps = radialBumps
        context.coordinator.renderer?.tubeLength = tubeLength
        context.coordinator.renderer?.globalScale = globalScale
        
        // Feed the real-time adjustments smoothly into the live frame buffer loop
        context.coordinator.renderer?.chaosComplexity = chaosComplexity
        context.coordinator.renderer?.chaosSpeed = chaosSpeed
        context.coordinator.renderer?.chaosLayerMix = chaosLayerMix
    }
}

#Preview {
    ContentView()
}
