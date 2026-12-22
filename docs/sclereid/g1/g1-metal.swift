import Foundation
import Metal

func fail(_ message: String) -> Never {
    fputs("G1_METAL_FAIL: \(message)\n", stderr)
    exit(1)
}

let shader = """
#include <metal_stdlib>
using namespace metal;
kernel void fill(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    out[i] = 7 + 3 * i;
}
struct V { float4 pos [[position]]; };
vertex V vmain(uint vid [[vertex_id]]) {
    float2 p = vid == 0 ? float2(-1.0, -3.0) : (vid == 1 ? float2(3.0, 1.0) : float2(-1.0, 1.0));
    return V{ float4(p, 0.0, 1.0) };
}
fragment float4 fmain() {
    return float4(0.25, 0.5, 0.75, 1.0);
}
"""

guard let devices = MTLCopyAllDevices() as [MTLDevice]?, !devices.isEmpty else {
    fail("no Metal devices")
}
let defaultName = MTLCreateSystemDefaultDevice()?.name ?? "nil"
print("G1_METAL default=\(defaultName) devices=\(devices.count)")

var checked = 0
for device in devices {
    let unified = device.hasUnifiedMemory
    let storage: MTLStorageMode = unified ? .shared : .managed
    let bufferOptions: MTLResourceOptions = unified ? .storageModeShared : .storageModeManaged
    let metal3 = device.supportsFamily(.metal3)
    let counters = (device.counterSets ?? []).map { $0.name }.joined(separator: ",")
    print("G1_METAL_DEVICE name=\(device.name) lowPower=\(device.isLowPower) unified=\(unified) metal3=\(metal3) counters=[\(counters)]")

    guard let queue = device.makeCommandQueue() else { fail("command queue \(device.name)") }
    let library: MTLLibrary
    do { library = try device.makeLibrary(source: shader, options: nil) }
    catch { fail("compile shader \(device.name): \(error)") }
    guard let fill = library.makeFunction(name: "fill"), let vertex = library.makeFunction(name: "vmain"),
          let fragment = library.makeFunction(name: "fmain") else { fail("shader functions \(device.name)") }
    guard let computePipeline = try? device.makeComputePipelineState(function: fill) else {
        fail("compute pipeline \(device.name)")
    }
    guard let renderPipeline = try? device.makeRenderPipelineState(descriptor: {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = vertex
        d.fragmentFunction = fragment
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        return d
    }()) else { fail("render pipeline \(device.name)") }

    let count = 1024
    let outBuffer = device.makeBuffer(length: count * MemoryLayout<UInt32>.stride, options: bufferOptions)!
    guard let compute = queue.makeCommandBuffer(), let encoder = compute.makeComputeCommandEncoder() else {
        fail("compute encoder \(device.name)")
    }
    encoder.setComputePipelineState(computePipeline)
    encoder.setBuffer(outBuffer, offset: 0, index: 0)
    let width = min(computePipeline.threadExecutionWidth, count)
    encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
    encoder.endEncoding()
    if !unified, let blit = compute.makeBlitCommandEncoder() {
        blit.synchronize(resource: outBuffer)
        blit.endEncoding()
    }
    compute.commit()
    compute.waitUntilCompleted()
    guard compute.status == .completed else { fail("compute status \(device.name)") }
    let out = outBuffer.contents().bindMemory(to: UInt32.self, capacity: count)
    for i in 0..<count where out[i] != UInt32(7 + 3 * i) {
        fail("compute readback \(device.name) index=\(i) value=\(out[i])")
    }

    let size = 64
    let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
    texDesc.storageMode = storage
    texDesc.usage = [.renderTarget, .shaderRead]
    guard let texture = device.makeTexture(descriptor: texDesc) else { fail("texture \(device.name)") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    guard let render = queue.makeCommandBuffer(),
          let rp = render.makeRenderCommandEncoder(descriptor: pass) else { fail("render encoder \(device.name)") }
    rp.setRenderPipelineState(renderPipeline)
    rp.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    rp.endEncoding()
    let pixels = device.makeBuffer(length: size * size * 4, options: bufferOptions)!
    if let blit = render.makeBlitCommandEncoder() {
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: size, height: size, depth: 1),
                  to: pixels, destinationOffset: 0,
                  destinationBytesPerRow: size * 4, destinationBytesPerImage: size * size * 4)
        if !unified { blit.synchronize(resource: pixels) }
        blit.endEncoding()
    }
    render.commit()
    render.waitUntilCompleted()
    guard render.status == .completed else { fail("render status \(device.name)") }
    let bytes = pixels.contents().bindMemory(to: UInt8.self, capacity: size * size * 4)
    let off = (size / 2 * size + size / 2) * 4
    let pixel = [bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]]
    guard pixel == [191, 128, 64, 255] else { fail("render readback \(device.name) pixel=\(pixel)") }
    let elapsed = max(0, render.gpuEndTime - render.gpuStartTime) * 1000
    let ms = String(format: "%.4f", elapsed)
    print("G1_METAL_DEVICE_OK name=\(device.name) compute=\(count) render=\(pixel[0]) gpu_ms=\(ms) counters=\((device.counterSets ?? []).count)")
    checked += 1
}
print("G1_METAL_OK devices=\(checked)")
