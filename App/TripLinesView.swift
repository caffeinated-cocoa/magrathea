#if os(macOS)
import MapKit
import MetalKit

/// Draws the trips in neon, and a light at each place they went. Where lines meet they get no brighter, so the ones
/// around home never burn out to white.
final class TripLinesView: MTKView, MTKViewDelegate {
    /// A short straight piece of a line, in points.
    struct Piece: BitwiseCopyable {
        var a, b: SIMD2<Float>
        /// How strong it is at each end.
        var from, to: Float
        var width: Float
        /// 1 under the pointer.
        var hot: Float
    }

    struct Light: BitwiseCopyable {
        var at: SIMD2<Float>
        /// The glow, and the white middle.
        var radius, core: Float
        var light: Float
        /// 1 for a glow that's all white.
        var white: Float
    }

    var content: (() -> ([Piece], [Light]))?
    private let queue: any MTLCommandQueue
    private let linePipeline, lightPipeline: any MTLRenderPipelineState

    init?(covering frame: CGRect) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil) else { return nil }
        func pipeline(_ name: String, _ blend: MTLBlendOperation) -> (any MTLRenderPipelineState)? {
            let description = MTLRenderPipelineDescriptor()
            description.vertexFunction = library.makeFunction(name: name + "Vertex")
            description.fragmentFunction = library.makeFunction(name: name + "Fragment")
            let color = description.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.rgbBlendOperation = blend
            color.alphaBlendOperation = blend
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: description)
        }
        guard let line = pipeline("line", .max), let light = pipeline("light", .add) else { return nil }
        (self.queue, linePipeline, lightPipeline) = (queue, line, light)
        super.init(frame: frame, device: device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard bounds.width > 0, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let (pieces, lights) = content?() ?? ([], [])
        var size = SIMD2(Float(bounds.width), Float(bounds.height))
        func draw<T: BitwiseCopyable>(_ items: [T], with pipeline: any MTLRenderPipelineState) {
            guard !items.isEmpty, let buffer = items.withUnsafeBytes({ device?.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: items.count)
        }
        draw(pieces, with: linePipeline)
        draw(lights, with: lightPipeline)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// The shader can be compiled without opening a map.
    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    static float4 over(float4 top, float4 under) { return top + under * (1 - top.a); }
    static float4 paint(float3 color, float alpha) { return float4(color * alpha, alpha); }
    static float4 place(float2 p, float2 size) { return float4(p.x / size.x * 2 - 1, 1 - p.y / size.y * 2, 0, 1); }

    struct Piece { float2 a, b; float from, to, width, hot; };
    struct Gas { float4 position [[position]]; float2 at; float reach [[flat]]; float from [[flat]]; float to [[flat]]; float width [[flat]]; float hot [[flat]]; };

    vertex Gas lineVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                          const device Piece *pieces [[buffer(0)]], constant float2 &size [[buffer(1)]]) {
        Piece p = pieces[instance];
        float reach = length(p.b - p.a);
        float2 ahead = reach > 0.001 ? (p.b - p.a) / reach : float2(1, 0), across = float2(-ahead.y, ahead.x);
        float pad = 9 + p.width * 3 + p.hot * 6;
        float2 at = float2((id & 1) ? reach + pad : -pad, (id >> 1) ? pad : -pad);
        return { place(p.a + ahead * at.x + across * at.y, size), at, reach, p.from, p.to, p.width, p.hot };
    }

    // From the light around it to the gas inside, like an adventure's route.
    constant float3 halo_color = float3(0.16, 0.86, 0.0);
    constant float3 inner_color = float3(0.3, 1.0, 0.03);
    constant float3 line_color = float3(0.5, 1.0, 0.13);
    constant float3 center_color = float3(0.9, 1.0, 0.72);

    fragment float4 lineFragment(Gas in [[stage_in]]) {
        float along = clamp(in.at.x, 0.0, in.reach), away = length(float2(in.at.x - along, in.at.y));
        float power = mix(in.from, in.to, in.reach > 0.001 ? along / in.reach : 0.0);
        float width = in.width * (1 + 0.45 * in.hot), soft = max(fwidth(away), 0.35);
        float spread = 2.0 + in.width * 0.9 + 2.6 * in.hot;
        float halo = exp(-0.5 * away * away / (spread * spread)), inner = exp(-0.5 * away * away / (width * width * 0.6));
        // The halo mostly adds to what's under it, as light does.
        float4 color = float4(halo_color * halo * (0.32 + 0.3 * in.hot), halo * 0.12);
        color = over(paint(inner_color, inner * 0.55), color);
        color = over(paint(line_color, clamp((width * 0.5 - away) / soft + 0.5, 0.0, 1.0)), color);
        color = over(paint(center_color, clamp((width * 0.22 - away) / soft + 0.4, 0.0, 1.0) * mix(0.55, 0.95, in.hot)), color);
        return color * power;
    }

    struct Light { float2 at; float radius, core, light, white; };
    struct Bulb { float4 position [[position]]; float2 at; float radius [[flat]]; float core [[flat]]; float light [[flat]]; float white [[flat]]; };

    vertex Bulb lightVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                            const device Light *lights [[buffer(0)]], constant float2 &size [[buffer(1)]]) {
        Light l = lights[instance];
        float2 at = (float2(id & 1, id >> 1) * 2 - 1) * (l.radius + 1);
        return { place(l.at + at, size), at, l.radius, l.core, l.light, l.white };
    }

    fragment float4 lightFragment(Bulb in [[stage_in]]) {
        float away = length(in.at), r = away / in.radius;
        float glow = exp(-6.5 * r * r) * 0.95 + 0.2 * exp(-2.2 * r * r);
        glow *= smoothstep(1.0, 0.7, r);
        float3 tint = mix(float3(0.36, 1.0, 0.1), float3(0.85, 1.0, 0.75), in.white);
        float4 color = float4(tint * glow, glow * 0.45);
        color = over(paint(float3(1), clamp((in.core - away) / max(fwidth(away), 0.35) + 0.5, 0.0, 1.0) * 0.96), color);
        return color * in.light;
    }
    """
}
#endif
