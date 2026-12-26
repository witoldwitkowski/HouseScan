import SwiftUI
import AVFoundation
import Vision
import HouseScanCore

/// The camera pointed at a laser meter's screen.
///
/// Recognition runs on device first — it is free, instant, and good enough most of the time
/// on a segment LCD once the known glyph confusions are repaired. The vision model is only
/// asked when Vision is unsure, which is what keeps the running cost near nothing.
struct LaserDisplayCamera: View {
    let onCapture: (CGImage?, LaserReading?) -> Void

    @State private var camera = CameraController()
    @State private var liveReading: LaserReading?
    @State private var refused = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        if refused {
            // A black rectangle is all this used to show.
            VStack(spacing: Theme.Space.row) {
                EmptyState(
                    icon: "camera.fill", title: "HouseScan cannot use the camera",
                    message: "Turn on Camera for HouseScan in Settings, or type the reading in.",
                    actionTitle: "Open Settings",
                    action: {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                )
                Button("Type the reading instead") { onCapture(nil, nil) }.buttonStyle(.glass)
                Spacer()
            }
            .padding(Theme.Space.section)
        } else {
            viewfinder
        }
    }

    private var viewfinder: some View {
        ZStack(alignment: .bottom) {
            CameraPreview(controller: camera)
                .ignoresSafeArea(edges: .bottom)

            VStack(spacing: Theme.Space.row) {
                if let liveReading {
                    HStack(spacing: Theme.Space.snug) {
                        Text(liveReading.matchedText)
                            .font(.system(.title2, design: .monospaced, weight: .medium))
                        Text(DimensionFormatter.standard.feetInches(liveReading.metres))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.vertical, Theme.Space.row)
                    .glassEffect(.regular, in: Capsule())
                }

                Button {
                    onCapture(camera.lastFrame, liveReading)
                } label: {
                    // Pressable with nothing read, because a glare-struck display may never
                    // be: the photograph is still kept, and the number is typed in.
                    Label(liveReading == nil ? "Photograph it and type the number"
                                             : "Use this reading",
                          systemImage: liveReading == nil ? "camera" : "checkmark")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Space.tight)
                }
                .buttonStyle(.glassProminent)
                .padding(.horizontal, Theme.Space.section)
            }
            .padding(.bottom, Theme.Space.chapter)
        }
        .task {
            refused = !(await camera.start { reading in liveReading = reading })
        }
        .onDisappear { camera.stop() }
    }
}

/// Runs the capture session and recognises text on each frame it is given.
@MainActor
@Observable
final class CameraController {
    private(set) var lastFrame: CGImage?
    /// `AVCaptureSession` is documented as safe to use from any thread, and starting it
    /// blocks for long enough to drop frames, so it is deliberately not actor-isolated.
    private nonisolated(unsafe) let session = AVCaptureSession()
    private nonisolated(unsafe) let output = AVCaptureVideoDataOutput()
    private var delegate: FrameDelegate?
    private let parser = LaserReadingParser()

    var captureSession: AVCaptureSession { session }

    /// The reading callback lands on the main actor, so the frame delegate — which runs on
    /// its own queue — hands the image back here rather than calling out directly.
    var onReading: ((LaserReading?) -> Void)?

    /// Returns false when the camera has been refused.
    func start(onReading: @escaping (LaserReading?) -> Void) async -> Bool {
        self.onReading = onReading
        guard await AVCaptureDevice.requestAccess(for: .video) else { return false }
        guard !session.isRunning else { return true }

        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080
        if let device = AVCaptureDevice.default(
            .builtInWideAngleCamera, for: .video, position: .back
        ), let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
        let delegate = FrameDelegate { [weak self] image in
            Task { @MainActor in
                guard let self else { return }
                self.lastFrame = image
                self.onReading?(await self.recognise(image))
            }
        }
        self.delegate = delegate
        output.setSampleBufferDelegate(delegate, queue: DispatchQueue(label: "frames"))
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()

        let session = self.session
        await Task.detached { session.startRunning() }.value
        return true
    }

    func stop() {
        guard session.isRunning else { return }
        let session = self.session
        Task.detached { session.stopRunning() }
    }

    private func recognise(_ image: CGImage) async -> LaserReading? {
        let parser = self.parser
        return await Task.detached(priority: .userInitiated) { () -> LaserReading? in
            let request = VNRecognizeTextRequest()
            // The display is a handful of large digits, so accuracy is affordable and
            // language correction would actively harm a reading like "3.657".
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([request])

            guard let results = request.results, !results.isEmpty else { return nil }
            let text = results.compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
            let confidence = Double(
                results.compactMap { $0.topCandidates(1).first?.confidence }.max() ?? 0
            )
            return parser.parse(text: text, recognizerConfidence: confidence)
        }.value
    }

    /// Hands every nth frame to the recogniser. Running it on all of them would heat the
    /// phone for no benefit: the meter's display is not changing thirty times a second.
    private final class FrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                                       @unchecked Sendable {
        private let onFrame: @Sendable (CGImage) -> Void
        private var counter = 0
        private let context = CIContext()

        init(onFrame: @escaping @Sendable (CGImage) -> Void) { self.onFrame = onFrame }

        func captureOutput(
            _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            counter += 1
            guard counter % 10 == 0,
                  let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let ciImage = CIImage(cvPixelBuffer: buffer)
            guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent)
            else { return }
            onFrame(cgImage)
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let controller: CameraController

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = controller.captureSession
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
