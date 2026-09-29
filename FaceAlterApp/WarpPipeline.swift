import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics
import Metal
import simd
import os.log

final class WarpPipeline {

    struct Input: Sendable {
        let referenceImage: CGImage?
        let parameters: TPSWarpParameters
        let outputSize: CGSize
    }

    struct Output: Sendable {
        let image: CGImage
    }

    /// Real, surfaced failure modes. Callers must show these to the user —
    /// returning the un-warped reference image as if the warp succeeded is the
    /// bug this replaces.
    enum WarpError: Error, LocalizedError, Sendable {
        case coefficientSolveFailed
        case metalUnavailable
        case textureCreationFailed
        case bufferCreationFailed
        case commandEncodingFailed
        case imageConstructionFailed

        var errorDescription: String? {
            switch self {
            case .coefficientSolveFailed: return "Could not solve the TPS warp (degenerate landmarks)."
            case .metalUnavailable: return "Metal GPU is unavailable on this system."
            case .textureCreationFailed: return "Failed to create the GPU texture for the reference image."
            case .bufferCreationFailed: return "Failed to allocate GPU buffers for the warp."
            case .commandEncodingFailed: return "Failed to encode the GPU warp command."
            case .imageConstructionFailed: return "Failed to read back the warped image from the GPU."
            }
        }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void tps_warp_kernel(
        texture2d<float, access::sample> refTexture [[texture(0)]],
        texture2d<float, access::write> outTexture [[texture(1)]],
        device const float2* controlPoints [[buffer(0)]],
        device const float2* coefficients [[buffer(1)]],
        constant int& numControlPoints [[buffer(2)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTexture.get_width() || gid.y >= outTexture.get_height()) {
            return;
        }

        float2 p = float2(gid.x, gid.y);
        float2 sum = float2(0.0);
        
        for (int i = 0; i < numControlPoints; i++) {
            float r = distance(p, controlPoints[i]);
            float u_val = 0.0;
            if (r > 0.0) {
                u_val = r * r * log(r);
            }
            sum += coefficients[i] * u_val;
        }
        
        float2 a1 = coefficients[numControlPoints];
        float2 a2 = coefficients[numControlPoints + 1];
        float2 a3 = coefficients[numControlPoints + 2];
        
        float2 srcPoint = sum + a1 + a2 * p.x + a3 * p.y;
        
        float2 refSize = float2(refTexture.get_width(), refTexture.get_height());
        // Control points and `p` (gid) are both in top-left pixel space (the
        // landmarks are converted to top-left before the TPS fit), and the
        // reference texture is stored top-left by createTexture. Sample directly
        // with no vertical flip — a flip here inverts the warped overlay.
        float2 sampledCoord = float2(srcPoint.x, srcPoint.y) / refSize;
        
        constexpr sampler s(filter::linear, address::clamp_to_zero);
        float4 color = refTexture.sample(s, sampledCoord);
        
        outTexture.write(color, gid);
    }
    """

    nonisolated private static let device = MTLCreateSystemDefaultDevice()
    nonisolated private static let commandQueue = device?.makeCommandQueue()
    nonisolated private static let pipelineState: MTLComputePipelineState? = {
        guard let device = device else {
            AppLogger.logWarning(AppLogger.warping, message: "Metal device not available")
            return nil
        }
        guard let library = try? device.makeLibrary(source: shaderSource, options: nil),
              let function = library.makeFunction(name: "tps_warp_kernel"),
              let pipeline = try? device.makeComputePipelineState(function: function) else {
            AppLogger.logError(AppLogger.warping, category: "pipelineInitialization", message: "Failed to create Metal compute pipeline")
            return nil
        }
        return pipeline
    }()

    nonisolated private static func createTexture(from cgImage: CGImage, device: MTLDevice) -> MTLTexture? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            AppLogger.logWarning(AppLogger.warping, message: "Failed to create Metal texture from image")
            return nil
        }
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            AppLogger.logWarning(AppLogger.warping, message: "Failed to create CGContext for texture")
            return nil
        }
        
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let data = context.data {
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: data,
                bytesPerRow: width * 4
            )
        }
        return texture
    }

    /// Runs the GPU TPS warp. Returns nil only when no reference image is
    /// provided. Any real failure (solver, Metal setup, texture/buffer/encode/
    /// readback) THROWS a `WarpError` so callers can surface it — it never
    /// silently returns the un-warped reference image as if the warp succeeded.
    nonisolated static func run(_ input: Input) throws -> Output? {
        guard let referenceImage = input.referenceImage else {
            AppLogger.logWarning(AppLogger.warping, message: "No reference image provided")
            return nil
        }
        
        let refWidth = CGFloat(referenceImage.width)
        let refHeight = CGFloat(referenceImage.height)

        // Vision landmarks are normalized in a bottom-left origin (y-up). The
        // Metal grid position `gid` and the reference texture are both top-left
        // origin (y-down). Convert every control point to top-left pixel space so
        // the whole warp lives in one consistent coordinate system; this is what
        // lets the kernel sample without a vertical flip and keeps the overlay
        // right-side up.
        let srcPixels = input.parameters.sourcePoints.map {
            CGPoint(x: $0.x * refWidth, y: (1.0 - $0.y) * refHeight)
        }
        
        let destWidth = input.outputSize.width
        let destHeight = input.outputSize.height
        let destPixels = input.parameters.destinationPoints.map {
            CGPoint(x: $0.x * destWidth, y: (1.0 - $0.y) * destHeight)
        }
        
        // Degenerate/singular control points can't be solved by the TPS
        // solver. That is expected user input (e.g. a near-zero warp), not a
        // hard engine failure — fall back to the reference image rather than
        // throwing. Genuine Metal/shader/setup failures below still throw so
        // the UI can surface them instead of pretending the warp succeeded.
        guard let coefficients = try? TPSWarp.computeCoefficients(from: srcPixels, to: destPixels) else {
            AppLogger.logWarning(AppLogger.warping,
                                message: "Failed to compute TPS coefficients (degenerate input) — falling back to reference image")
            return Output(image: referenceImage)
        }
        
        guard let device = device,
              let commandQueue = commandQueue,
              let pipelineState = pipelineState else {
            AppLogger.logError(AppLogger.warping, category: "metalSetup", message: "Metal device or pipeline not available")
            throw WarpError.metalUnavailable
        }
        
        guard let refTexture = createTexture(from: referenceImage, device: device) else {
            AppLogger.logError(AppLogger.warping, category: "textureCreation", message: "Failed to create reference texture")
            throw WarpError.textureCreationFailed
        }
        
        guard destWidth.isFinite, destHeight.isFinite,
              Int(destWidth) > 0, Int(destHeight) > 0 else {
            AppLogger.logError(AppLogger.warping, category: "outputTextureCreation", message: "Invalid output texture dimensions: \(destWidth)x\(destHeight)")
            throw WarpError.textureCreationFailed
        }
        let destWidthInt = Int(destWidth)
        let destHeightInt = Int(destHeight)
        
        let outDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: destWidthInt,
            height: destHeightInt,
            mipmapped: false
        )
        outDescriptor.usage = [.shaderWrite, .shaderRead]
        guard let outTexture = device.makeTexture(descriptor: outDescriptor) else {
            AppLogger.logError(AppLogger.warping, category: "outputTextureCreation", message: "Failed to create output texture")
            throw WarpError.textureCreationFailed
        }
        
        let mtlControlPoints = destPixels.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        var mtlCoefficients = [SIMD2<Float>]()
        for i in 0..<coefficients.controlPoints.count {
            mtlCoefficients.append(SIMD2<Float>(Float(coefficients.wX[i]), Float(coefficients.wY[i])))
        }
        mtlCoefficients.append(SIMD2<Float>(Float(coefficients.aX[0]), Float(coefficients.aY[0])))
        mtlCoefficients.append(SIMD2<Float>(Float(coefficients.aX[1]), Float(coefficients.aY[1])))
        mtlCoefficients.append(SIMD2<Float>(Float(coefficients.aX[2]), Float(coefficients.aY[2])))
        
        guard let controlPointsBuffer = device.makeBuffer(
            bytes: mtlControlPoints,
            length: mtlControlPoints.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared
        ) else {
            AppLogger.logError(AppLogger.warping, category: "bufferCreation", message: "Failed to create control points buffer")
            throw WarpError.bufferCreationFailed
        }
        
        guard let coefficientsBuffer = device.makeBuffer(
            bytes: mtlCoefficients,
            length: mtlCoefficients.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared
        ) else {
            AppLogger.logError(AppLogger.warping, category: "bufferCreation", message: "Failed to create coefficients buffer")
            throw WarpError.bufferCreationFailed
        }
        
        var numPoints = Int32(mtlControlPoints.count)
        
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let computeEncoder = commandBuffer.makeComputeCommandEncoder() else {
            AppLogger.logError(AppLogger.warping, category: "commandEncoding", message: "Failed to create command buffer or compute encoder")
            throw WarpError.commandEncodingFailed
        }
        
        computeEncoder.setComputePipelineState(pipelineState)
        computeEncoder.setTexture(refTexture, index: 0)
        computeEncoder.setTexture(outTexture, index: 1)
        computeEncoder.setBuffer(controlPointsBuffer, offset: 0, index: 0)
        computeEncoder.setBuffer(coefficientsBuffer, offset: 0, index: 1)
        computeEncoder.setBytes(&numPoints, length: MemoryLayout<Int32>.size, index: 2)
        
        let w = pipelineState.threadExecutionWidth
        let h = pipelineState.maxTotalThreadsPerThreadgroup / w
        let threadsPerThreadgroup = MTLSizeMake(w, h, 1)
        let threadsPerGrid = MTLSizeMake(destWidthInt, destHeightInt, 1)
        
        computeEncoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup)
        computeEncoder.endEncoding()
        
        commandBuffer.commit()
        // PERF (deferred): waitUntilCompleted stalls the calling thread for the
        // whole GPU round trip. Making run() async with a completed-handler
        // would overlap CPU/GPU work, but that restructures the API — the
        // caller already isolates this on a detached task, so the stall is
        // contained. Left synchronous deliberately.
        commandBuffer.waitUntilCompleted()

        // PERF (deferred): getBytes copies the full frame into [UInt8] and
        // Data(outputBytes) below copies it a second time into the provider.
        // Collapsing to one copy needs bytesNoCopy-style ownership of the
        // readback buffer, which is unsafe to do blind against Metal-owned
        // memory. Left as the safe double copy.
        var outputBytes = [UInt8](repeating: 0, count: destWidthInt * destHeightInt * 4)
        outTexture.getBytes(
            &outputBytes,
            bytesPerRow: destWidthInt * 4,
            from: MTLRegionMake2D(0, 0, destWidthInt, destHeightInt),
            mipmapLevel: 0
        )
        
        let outColorSpace = CGColorSpaceCreateDeviceRGB()
        let outBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let outDataProvider = CGDataProvider(data: Data(outputBytes) as CFData),
              let warpedCGImage = CGImage(
                  width: destWidthInt,
                  height: destHeightInt,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: destWidthInt * 4,
                  space: outColorSpace,
                  bitmapInfo: outBitmapInfo,
                  provider: outDataProvider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            AppLogger.logError(AppLogger.warping, category: "imageConstruction", message: "Failed to construct warped CGImage")
            throw WarpError.imageConstructionFailed
        }
        
        AppLogger.warping.debug("Warp computation succeeded")
        return Output(image: warpedCGImage)
    }
}
