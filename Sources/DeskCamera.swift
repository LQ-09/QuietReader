import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

enum DeskCamera {
    /// Test aid: lists discovered devices. Enumeration only; no session, no frames.
    static func describeDevices() -> String {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.deskViewCamera, .builtInWideAngleCamera, .continuityCamera, .external],
                                                   mediaType: .video, position: .unspecified).devices
        let desk = all.first { $0.deviceType == .deskViewCamera } ?? all.compactMap(\.companionDeskViewCamera).first
        func line(_ d: AVCaptureDevice) -> String {
            let f = d.formats.prefix(3).map { f -> String in
                let m = CMVideoFormatDescriptionGetDimensions(f.formatDescription); return "\(m.width)x\(m.height)"
            }.joined(separator: "/")
            return "\(d.localizedName) [\(d.deviceType.rawValue.replacingOccurrences(of: "AVCaptureDeviceType", with: ""))] \(f)"
        }
        return "auth=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) 发现\(all.count)台: " + all.map(line).joined(separator: "; ")
            + " | DeskView: " + (desk.map(line) ?? "无")
    }

    static func capture() async throws -> Data {
        try Task.checkCancellation()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                throw ReaderError("请在系统设置中允许 QuietReader 访问相机。")
            }
        default:
            throw ReaderError("请在系统设置中允许 QuietReader 访问相机。")
        }
        try Task.checkCancellation()

        let capture = DeskFrameCapture()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { capture.start($0) }
        } onCancel: {
            capture.cancel()
        }
    }
}

private final class DeskFrameCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "QuietReader.DeskFrame")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private var continuation: CheckedContinuation<Data, Error>?
    private var cancelled = false
    private var framesToSkip = 5
    private var receivedFrame = false

    func start(_ continuation: CheckedContinuation<Data, Error>) {
        queue.async {
            guard !self.cancelled else { continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            do {
                try self.configure()
                self.session.startRunning()
            } catch {
                self.finish(.failure(error))
                return
            }
            self.queue.asyncAfter(deadline: .now() + 5) {
                self.finish(.failure(ReaderError("桌上视角未返回画面。")))
            }
        }
    }

    private func configure() throws {
        let cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.deskViewCamera, .builtInWideAngleCamera, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
        // A discovery result may describe a regular camera. Only a Desk View device can be opened.
        let desk = cameras.first { $0.deviceType == .deskViewCamera }
            ?? cameras.compactMap(\.companionDeskViewCamera).first { $0.deviceType == .deskViewCamera }
        guard let desk else { throw ReaderError("当前找不到桌上视角镜头。未拍照。") }

        let input = try AVCaptureDeviceInput(device: desk)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { throw ReaderError("无法接入桌上视角镜头。") }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { throw ReaderError("无法读取桌上视角画面。") }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard continuation != nil, !receivedFrame, let buffer = sampleBuffer.imageBuffer else { return }
        if framesToSkip > 0 { framesToSkip -= 1; return }
        receivedFrame = true
        let result = Result { try Self.checkedJPEG(buffer) }
        // Stop the session after its output callback returns.
        queue.async { self.finish(result) }
    }

    private static func checkedJPEG(_ buffer: CVPixelBuffer) throws -> Data {
        let faces = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]).perform([faces])
        guard faces.results?.isEmpty == true else {
            throw ReaderError("桌面画面里检测到人脸。未发送。")
        }
        let image = CIImage(cvPixelBuffer: buffer)
        let scale = min(1, 1800 / max(image.extent.width, image.extent.height))
        let resized = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = CIContext().createCGImage(resized, from: resized.extent) else {
            throw ReaderError("无法读取桌面照片。")
        }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ReaderError("无法编码桌面照片。")
        }
        CGImageDestinationAddImage(encoder, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else { throw ReaderError("无法编码桌面照片。") }
        return data as Data
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            self.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        continuation.resume(with: result)
    }
}
