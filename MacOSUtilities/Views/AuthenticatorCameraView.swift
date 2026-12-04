import AppKit
import AVFoundation
import SwiftUI

struct AuthenticatorCameraView: NSViewRepresentable {
    let onResult: (Result<String, Error>) -> Void

    func makeCoordinator() -> Scanner { Scanner(onResult: onResult) }

    func makeNSView(context: Context) -> NSView {
        let view = PreviewView()
        let preview = AVCaptureVideoPreviewLayer(session: context.coordinator.session)
        preview.videoGravity = .resizeAspectFill
        view.wantsLayer = true
        view.layer?.addSublayer(preview)
        view.preview = preview
        context.coordinator.start()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Scanner) {
        coordinator.stop()
    }

    private final class PreviewView: NSView {
        var preview: AVCaptureVideoPreviewLayer?

        override func layout() {
            super.layout()
            preview?.frame = bounds
        }
    }

    final class Scanner: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "MacOSUtilities.authenticator.camera")
        private let onResult: (Result<String, Error>) -> Void
        private var finished = false

        init(onResult: @escaping (Result<String, Error>) -> Void) {
            self.onResult = onResult
        }

        func start() {
            queue.async { [self] in
                do {
                    try configure()
                    session.startRunning()
                    if !session.isRunning { report(.failure(CameraError.unavailable)) }
                } catch {
                    report(.failure(error))
                }
            }
        }

        func stop() {
            finished = true
            queue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
        }

        private func configure() throws {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard let device = AVCaptureDevice.default(for: .video) else { throw CameraError.unavailable }
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else { throw CameraError.unavailable }
            session.addInput(input)
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { throw CameraError.unavailable }
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let message = metadataObjects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            report(.success(message))
        }

        private func report(_ result: Result<String, Error>) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.finished else { return }
                self.stop()
                self.onResult(result)
            }
        }
    }

    enum CameraError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Could not start a camera for QR scanning." }
    }
}
