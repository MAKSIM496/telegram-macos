import XCTest
import Metal
@testable import CallVideoLayer

@available(macOS 10.15, *)
final class MetalOrientationProbe: XCTestCase {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/CallScreenShaders.metal")

    func testCompileShader() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["-sdk", "macosx", "metal", "-c", source.path, "-o", FileManager.default.temporaryDirectory.appendingPathComponent("call.air").path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    func testOrientation() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device on runner") }
        print("Metal GPU", device.name)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let library = try device.makeLibrary(source: String(contentsOf: source), options: nil)
        func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, _ bytes: [UInt8]) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = bytes.isEmpty ? .renderTarget : .shaderRead
            d.storageMode = .managed
            let t = try XCTUnwrap(device.makeTexture(descriptor: d))
            if !bytes.isEmpty {
                bytes.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bytes.count / h) }
            }
            return t
        }
        let y: [UInt8] = [20,50,80,110,140,170,200,230]
        let bgra: [UInt8] = y.flatMap { [$0,$0,$0,255] }
        let luma = try texture(.r8Unorm,4,2,y)
        let c = try texture(.r8Unorm,2,1,[128,128])
        let uv = try texture(.rg8Unorm,2,1,[128,128,128,128])
        let rgb = try texture(.bgra8Unorm,4,2,bgra)
        for (fn,inputs) in [("videoBGRAFragment",[rgb]),("videoBiPlanarFragment",[luma,uv]),("videoTriPlanarFragment",[luma,c,c])] {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = library.makeFunction(name: "mainVideoVertex")
            p.fragmentFunction = library.makeFunction(name: fn)
            p.colorAttachments[0].pixelFormat = .rgba8Unorm
            let state = try device.makeRenderPipelineState(descriptor: p)
            for turn in 0..<4 {
                for mask in Int32(0)..<4 {
                    let frame = try XCTUnwrap(CallVideoFrame(pixelLayout: .bgra(.init(width: 4,height: 2)), rotationAngle: Float(turn) * .pi / 2, mirrorDirection: .init(rawValue: mask)))
                    let image = try XCTUnwrap(frame.render(.bgra(bgra, stride: 16)))
                    let expected = try XCTUnwrap(image.pixels?.premultipliedRGBA)
                    let w = image.width, h = image.height
                    let target = try texture(.rgba8Unorm,w,h,[])
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = target
                    pass.colorAttachments[0].loadAction = .clear
                    pass.colorAttachments[0].storeAction = .store
                    let cmd = try XCTUnwrap(queue.makeCommandBuffer())
                    let encoder = try XCTUnwrap(cmd.makeRenderCommandEncoder(descriptor: pass))
                    encoder.setRenderPipelineState(state)
                    var rect = SIMD4<Float>(0,0,1,1), mirror = frame.mirrorAxes, angle = frame.rotationAngle, edge = SIMD2<Float>.zero
                    encoder.setVertexBytes(&rect,length:16,index:0)
                    encoder.setVertexBytes(&mirror,length:8,index:1)
                    encoder.setVertexBytes(&angle,length:4,index:2)
                    encoder.setVertexBytes(&edge,length:8,index:3)
                    for (i,t) in inputs.enumerated() { encoder.setFragmentTexture(t,index:i) }
                    encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6)
                    encoder.endEncoding()
                    if target.storageMode == .managed {
                        let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
                        blit.synchronize(resource: target)
                        blit.endEncoding()
                    }
                    cmd.commit()
                    cmd.waitUntilCompleted()
                    XCTAssertEqual(cmd.status,.completed)
                    var result = [UInt8](repeating:0,count:32)
                    result.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
                    for i in result.indices { XCTAssertLessThanOrEqual(abs(Int(result[i])-Int(expected[i])),2,"\(fn) turn \(turn) mask \(mask)") }
                }
            }
        }
        print("Metal orientation passed 48 cases")
    }
}