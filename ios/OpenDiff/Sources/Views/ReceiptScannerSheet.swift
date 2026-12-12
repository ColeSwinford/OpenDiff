@preconcurrency import AVFoundation
import ImageIO
import OpenDiffKit
import Photos
import PhotosUI
import SwiftUI
import UIKit
import Vision

enum ScannerFramingMode: String, CaseIterable, Identifiable {
    case pump = "Pump"
    case receipt = "Receipt"

    var id: String { rawValue }

    var scanMode: SmartFuelScanMode {
        switch self {
        case .pump:
            return .pump
        case .receipt:
            return .receipt
        }
    }
}

enum ScanFieldBadgeKind: String {
    case scanned = "Scanned"
    case calculated = "Calculated"
    case needsReview = "Needs Review"

    var color: Color {
        switch self {
        case .scanned:
            return .green
        case .calculated:
            return .blue
        case .needsReview:
            return .orange
        }
    }
}

struct AppleIntelligencePill: View {
    var isBusy: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.semibold))
            }
            Text("Apple Intelligence")
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(.indigo)
        .openDiffGlass(in: Capsule(), tint: .indigo.opacity(0.18))
    }
}

enum OcrCandidateRole: String, CaseIterable, Identifiable {
    case total = "Total"
    case gallons = "Gallons"

    var id: String { rawValue }
}

struct OcrNumberCandidate: Identifiable, Hashable {
    let displayText: String
    let cents: Int64?
    let milliunits: Int64?
    let fracDigits: Int

    var id: String { displayText }

    var editableDollarsText: String? {
        cents.map(Formatting.editableDollars(fromCents:))
    }

    var editableMilliunitsText: String? {
        milliunits.map(Formatting.milliunits)
    }
}

enum OcrNumberCandidateExtractor {
    static func extract(from blocks: [OcrTextBlock]) -> [OcrNumberCandidate] {
        let sorted = blocks.sorted { lhs, rhs in
            if lhs.yMilli != rhs.yMilli {
                return lhs.yMilli > rhs.yMilli
            }
            return lhs.xMilli < rhs.xMilli
        }

        var results: [OcrNumberCandidate] = []
        var seen = Set<String>()

        for block in sorted {
            let line = normalizeLine(block.text)
            let tokens = line
                .split(whereSeparator: { $0.isWhitespace || "|;[]()".contains($0) })
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ":,!*")) }
                .filter { !$0.isEmpty }

            var idx = 0
            while idx < tokens.count {
                let raw = tokens[idx]
                if var parsed = parseDecimalCandidate(raw) {
                    if parsed.fracDigits == 2,
                       idx + 1 < tokens.count,
                       let next = tokens[idx + 1] as String?,
                       isNineTenthsSuffix(next),
                       let oldMilli = parsed.milliunits {
                        let upgradedMilli = oldMilli + 9
                        let upgradedText = Formatting.milliunits(upgradedMilli)
                        parsed = OcrNumberCandidate(
                            displayText: upgradedText,
                            cents: parsed.cents,
                            milliunits: upgradedMilli,
                            fracDigits: 3
                        )
                        idx += 1
                    }
                    if seen.insert(parsed.displayText).inserted {
                        results.append(parsed)
                    }
                }
                idx += 1
            }
        }

        return results
    }

    private static func normalizeLine(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "⁹", with: "9")
            .replacingOccurrences(of: "⁄", with: "/")
            .replacingOccurrences(of: "₁₀", with: "10")
            .replacingOccurrences(of: "\t", with: " ")
        while text.contains("$ ") {
            text = text.replacingOccurrences(of: "$ ", with: "$")
        }
        return text
    }

    private static func isNineTenthsSuffix(_ token: String) -> Bool {
        let upper = token.uppercased()
        return upper == "9/10" || upper == "9" || upper == "9/GAL" || upper == "9/G"
    }

    private static func parseDecimalCandidate(_ raw: String) -> OcrNumberCandidate? {
        var tok = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty, !tok.hasPrefix("#"), !tok.contains(":") else {
            return nil
        }

        var addNineTenths = false
        for suffix in ["9/10", "9/10/GAL", "9/10/G"] {
            if tok.uppercased().hasSuffix(suffix), tok.count > suffix.count {
                let prefix = String(tok.dropLast(suffix.count))
                if let dotIdx = prefix.lastIndex(of: "."),
                   prefix.distance(from: dotIdx, to: prefix.endIndex) == 3 {
                    tok = prefix
                    addNineTenths = true
                    break
                }
            }
        }

        let upper = tok.uppercased()
        for unitSuffix in [
            "/GALLONS", "/GALLON", "/GALS", "/GAL", "/LTR", "/G", "/L",
            "GALLONS", "GALLON", "GALS", "GAL", "LITERS", "LITRES", "LTR"
        ] {
            if upper.hasSuffix(unitSuffix), tok.count > unitSuffix.count {
                tok = String(tok.dropLast(unitSuffix.count))
                break
            }
        }

        if tok.hasPrefix("$") {
            tok.removeFirst()
        }
        tok = tok.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard !tok.contains("/"),
              !tok.contains("-"),
              let dotIndex = tok.firstIndex(of: "."),
              tok[tok.index(after: dotIndex)...].firstIndex(of: ".") == nil else {
            return nil
        }

        let fracSlice = tok[tok.index(after: dotIndex)...]
        guard (1...4).contains(fracSlice.count),
              fracSlice.allSatisfy(\.isASCII),
              fracSlice.allSatisfy(\.isNumber) else {
            return nil
        }

        guard let baseCents = Formatting.parseCurrencyToCents(tok),
              var milliunits = Formatting.parseDecimalToMilliunits(tok),
              milliunits > 0,
              milliunits <= 9_999_999 else {
            return nil
        }

        var fracDigits = fracSlice.count
        if addNineTenths {
            milliunits += 9
            fracDigits = 3
        }

        let cleanDisplay = fracDigits == 2
            ? Formatting.editableDollars(fromCents: baseCents)
            : Formatting.milliunits(milliunits)

        return OcrNumberCandidate(
            displayText: cleanDisplay,
            cents: baseCents,
            milliunits: milliunits,
            fracDigits: fracDigits
        )
    }
}

struct OcrCandidateChipsBar: View {
    let candidates: [OcrNumberCandidate]
    @Binding var selectedTarget: OcrCandidateRole
    let currentTotalCents: Int64?
    let currentVolumeMilliunits: Int64?
    let onAssign: (OcrNumberCandidate, OcrCandidateRole) -> Void

    var body: some View {
        if !candidates.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Detected Numbers")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Assign Target", selection: $selectedTarget) {
                        ForEach(OcrCandidateRole.allCases) { role in
                            Text(role.rawValue).tag(role)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 160)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(candidates) { candidate in
                            let roleTag = activeRoleTag(for: candidate)
                            Button {
                                onAssign(candidate, selectedTarget)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(candidate.displayText)
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                    if let roleTag {
                                        Text(roleTag)
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.18))
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    roleTag != nil
                                        ? Color.accentColor.opacity(0.12)
                                        : Color.secondary.opacity(0.12)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            roleTag != nil
                                                ? Color.accentColor.opacity(0.7)
                                                : Color.secondary.opacity(0.28),
                                            lineWidth: 1
                                        )
                                )
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Assign to Total") {
                                    selectedTarget = .total
                                    onAssign(candidate, .total)
                                }
                                Button("Assign to Gallons") {
                                    selectedTarget = .gallons
                                    onAssign(candidate, .gallons)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                Text("Tap any chip to assign it to \(selectedTarget.rawValue).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func activeRoleTag(for candidate: OcrNumberCandidate) -> String? {
        if let total = currentTotalCents,
           candidate.fracDigits == 2,
           candidate.cents == total {
            return "Total"
        }
        if let volume = currentVolumeMilliunits,
           candidate.milliunits == volume {
            return "Gal"
        }
        return nil
    }
}

struct ScannedFuelDraft {
    let receipt: ParsedFuelReceipt
    let totalCostSource: ScanFieldBadgeKind
    let volumeSource: ScanFieldBadgeKind
    let dateSource: ScanFieldBadgeKind?
    let detectedCandidates: [OcrNumberCandidate]
    let stationName: String?
    let isAiAssisted: Bool
    #if DEBUG
    let ocrBlocks: [OcrTextBlock]
    #endif
}

struct ScanFieldBadge: View {
    let kind: ScanFieldBadgeKind

    var body: some View {
        StatusPill(text: kind.rawValue, color: kind.color)
    }
}

private struct VisibleNavigationBarToolbarModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        } else {
            content
                .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

#if DEBUG
enum DebugOcrLayoutExporter {
    static func copyToPasteboard(blocks: [OcrTextBlock]) -> Bool {
        let payload = blocks.map { block in
            DebugOcrBlockFixture(
                text: block.text,
                xMilli: block.xMilli,
                yMilli: block.yMilli,
                widthMilli: block.widthMilli,
                heightMilli: block.heightMilli,
                confidenceMilli: block.confidenceMilli
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return false
        }
        UIPasteboard.general.string = json
        return true
    }
}

private struct DebugOcrBlockFixture: Encodable {
    let text: String
    let xMilli: Int32
    let yMilli: Int32
    let widthMilli: Int32
    let heightMilli: Int32
    let confidenceMilli: Int32

    enum CodingKeys: String, CodingKey {
        case text
        case xMilli = "x_milli"
        case yMilli = "y_milli"
        case widthMilli = "width_milli"
        case heightMilli = "height_milli"
        case confidenceMilli = "confidence_milli"
    }
}
#endif

@MainActor
private final class StillCameraController: NSObject, ObservableObject {
    @Published private(set) var isCameraUnavailable = false
    @Published private(set) var isCameraPermissionDenied = false
    @Published private(set) var isSessionRunning = false
    @Published private(set) var isCapturing = false
    @Published private(set) var unavailableReason: String?

    let previewLayer: AVCaptureVideoPreviewLayer

    private let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "com.opendiff.stillcamera.session")
    private var isConfigured = false
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservations: [NSKeyValueObservation] = []
    private var photoCompletion: ((Result<UIImage, Error>) -> Void)?

    private enum CaptureError: LocalizedError {
        case unavailable
        case noImageData

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "Camera capture is currently unavailable."
            case .noImageData:
                return "Could not decode image data from captured photo."
            }
        }
    }

    override init() {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        self.previewLayer = layer
        super.init()
    }

    func prepareAndStart() async {
        isCameraUnavailable = false
        isCameraPermissionDenied = false
        unavailableReason = nil

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard granted else {
                isCameraUnavailable = true
                isCameraPermissionDenied = true
                unavailableReason = "Camera access was denied. Enable Camera access in Settings or choose a photo below."
                return
            }
        case .denied, .restricted:
            isCameraUnavailable = true
            isCameraPermissionDenied = true
            unavailableReason = "Camera access is disabled or restricted. Enable Camera access in Settings to scan pumps and receipts, or choose a photo below."
            return
        @unknown default:
            isCameraUnavailable = true
            unavailableReason = "Camera is unavailable on this device. Choose a photo below."
            return
        }

        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        guard let captureDevice = device else {
            isCameraUnavailable = true
            unavailableReason = "No rear camera was found on this device. Choose a photo from your library below."
            return
        }

        if !isConfigured {
            do {
                try configureSession(with: captureDevice)
                isConfigured = true
            } catch {
                isCameraUnavailable = true
                unavailableReason = error.localizedDescription
                return
            }
        }

        setupRotationCoordinator(for: captureDevice)
        startRunning()
    }

    func startRunning() {
        guard isConfigured else { return }
        let captureSession = session
        sessionQueue.async { [weak self] in
            if !captureSession.isRunning {
                captureSession.startRunning()
            }
            let running = captureSession.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    func stopRunning() {
        let captureSession = session
        sessionQueue.async { [weak self] in
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    func teardown() {
        rotationObservations.forEach { $0.invalidate() }
        rotationObservations.removeAll()
        rotationCoordinator = nil
        photoCompletion = nil
        stopRunning()
    }

    func captureStillPhoto(completion: @escaping @MainActor (Result<UIImage, Error>) -> Void) {
        guard isConfigured, !isCapturing else {
            completion(.failure(CaptureError.unavailable))
            return
        }

        isCapturing = true
        photoCompletion = completion

        if let coordinator = rotationCoordinator {
            applyCaptureRotationAngle(coordinator.videoRotationAngleForHorizonLevelCapture)
        }

        OpenDiffHaptics.impact(.medium)

        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    private func configureSession(with device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw CaptureError.unavailable
        }
        session.addInput(input)

        guard session.canAddOutput(photoOutput) else {
            throw CaptureError.unavailable
        }
        session.addOutput(photoOutput)
    }

    private func setupRotationCoordinator(for device: AVCaptureDevice) {
        rotationObservations.forEach { $0.invalidate() }
        rotationObservations.removeAll()

        let coordinator = AVCaptureDevice.RotationCoordinator(
            device: device,
            previewLayer: previewLayer
        )
        rotationCoordinator = coordinator

        applyPreviewRotationAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
        applyCaptureRotationAngle(coordinator.videoRotationAngleForHorizonLevelCapture)

        rotationObservations.append(
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: .new) { [weak self] _, change in
                guard let angle = change.newValue else { return }
                Task { @MainActor [weak self] in
                    self?.applyPreviewRotationAngle(angle)
                }
            }
        )

        rotationObservations.append(
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: .new) { [weak self] _, change in
                guard let angle = change.newValue else { return }
                Task { @MainActor [weak self] in
                    self?.applyCaptureRotationAngle(angle)
                }
            }
        )
    }

    private func applyPreviewRotationAngle(_ angle: CGFloat) {
        if let connection = previewLayer.connection,
           connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private func applyCaptureRotationAngle(_ angle: CGFloat) {
        if let connection = photoOutput.connection(with: .video),
           connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }
}

extension StillCameraController: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let errorDescription = error?.localizedDescription
        let imageData = error == nil ? photo.fileDataRepresentation() : nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isCapturing = false
            let completion = self.photoCompletion
            self.photoCompletion = nil

            if let errorDescription {
                completion?(.failure(NSError(
                    domain: "OpenDiffCamera",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: errorDescription]
                )))
                return
            }

            guard let imageData, let image = UIImage(data: imageData) else {
                completion?(.failure(CaptureError.noImageData))
                return
            }

            completion?(.success(image))
        }
    }
}

private final class CameraPreviewUIView: UIView {
    var previewLayer: AVCaptureVideoPreviewLayer? {
        didSet {
            if oldValue !== previewLayer {
                oldValue?.removeFromSuperlayer()
            }
            if let previewLayer, previewLayer.superlayer !== layer {
                previewLayer.frame = bounds
                layer.insertSublayer(previewLayer, at: 0)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }
}

private struct StillCameraPreviewRepresentable: UIViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.backgroundColor = .black
        view.previewLayer = previewLayer
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        if uiView.previewLayer !== previewLayer {
            uiView.previewLayer = previewLayer
        } else {
            previewLayer.frame = uiView.bounds
        }
    }
}

struct ReceiptScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage("saveScannedPhotosToLibrary") private var saveScannedPhotosToLibrary = false

    let onApply: (ScannedFuelDraft) -> Void

    @StateObject private var cameraController = StillCameraController()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var framingMode: ScannerFramingMode = .pump
    @State private var activePreviewSize: CGSize = .zero
    @State private var activeGuideRect: CGRect = .zero

    @State private var capturedPreviewImage: UIImage?
    @State private var isRecognizing = false
    @State private var isReviewAiExtracting = false
    @State private var isReviewAiAssisted = false
    @State private var reviewStationName: String?
    @State private var recognizedText: String = ""
    @State private var lastOcrBlocks: [OcrTextBlock] = []
    @State private var detectedCandidates: [OcrNumberCandidate] = []
    @State private var candidateTarget: OcrCandidateRole = .total
    @State private var parsedReceipt: ParsedFuelReceipt?
    @State private var hasCompletedScan = false
    @State private var errorMessage: String?
    @State private var copiedLayoutJson = false

    @State private var totalCostText: String = ""
    @State private var volumeText: String = ""
    @State private var dateText: String = todayIsoDate()

    private var isShowingCameraPreview: Bool {
        capturedPreviewImage == nil
            && !hasCompletedScan
            && !isRecognizing
            && !cameraController.isCameraUnavailable
    }

    private var currentTotalCostCents: Int64? {
        let trimmed = totalCostText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Formatting.parseCurrencyToCents(trimmed)
    }

    private var currentVolumeMilliunits: Int64? {
        Formatting.parseDecimalToMilliunits(volumeText)
    }

    private var currentEffectivePriceDisplay: String? {
        guard let cents = currentTotalCostCents,
              let volume = currentVolumeMilliunits else {
            return nil
        }
        return Formatting.effectiveUnitPriceDisplay(
            totalCostCents: cents,
            volumeMilliunits: volume
        )
    }

    var body: some View {
        NavigationStack {
            if !SmartFuelOcrSolver.isAppleIntelligenceAvailable {
                appleIntelligenceRequiredBody
            } else {
                scannerBody
            }
        }
    }

    @ViewBuilder
    private var appleIntelligenceRequiredBody: some View {
        ContentUnavailableView {
            Label("Apple Intelligence Required", systemImage: "sparkles")
        } description: {
            Text(
                "Pump and receipt scanning requires an Apple Intelligence-capable device with Apple Intelligence enabled. You can still enter fuel details manually."
            )
        } actions: {
            Button("Enter Manually") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .navigationTitle("Scan Pump or Receipt")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(VisibleNavigationBarToolbarModifier())
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder
    private var scannerBody: some View {
        Group {
            if isShowingCameraPreview {
                cameraPreviewBody
            } else {
                reviewFormBody
            }
        }
        .navigationTitle("Scan Pump or Receipt")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(VisibleNavigationBarToolbarModifier())
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismissKeyboard()
                    cameraController.stopRunning()
                    dismiss()
                }
            }
            if isShowingCameraPreview && SmartFuelOcrSolver.isAppleIntelligenceAvailable {
                ToolbarItem(placement: .principal) {
                    AppleIntelligencePill(isBusy: false)
                }
            }
            ToolbarItemGroup(placement: .confirmationAction) {
                if !isShowingCameraPreview {
                    if capturedPreviewImage != nil || hasCompletedScan {
                        Button("Retake") {
                            retakePhoto()
                        }
                        .disabled(isRecognizing)
                    }
                    Button("Use Values") {
                        applyDraftAndDismiss()
                    }
                    .disabled(!hasCompletedScan || isRecognizing)
                }
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                await loadAndScan(item: newItem)
            }
        }
        .task {
            if capturedPreviewImage == nil && !hasCompletedScan && !isRecognizing {
                await cameraController.prepareAndStart()
            }
        }
        .onDisappear {
            cameraController.teardown()
        }
    }

    @ViewBuilder
    private var cameraPreviewBody: some View {
        ZStack {
            GeometryReader { proxy in
                let guideRect = LiveFramingGuideOverlay.guideRect(
                    in: proxy.size,
                    mode: framingMode
                )

                ZStack(alignment: .topLeading) {
                    StillCameraPreviewRepresentable(previewLayer: cameraController.previewLayer)

                    LiveFramingGuideOverlay(
                        guideRect: guideRect,
                        mode: framingMode,
                        isLocked: false
                    )
                    .animation(.easeInOut(duration: 0.2), value: framingMode)
                }
                .onAppear {
                    activePreviewSize = proxy.size
                    activeGuideRect = guideRect
                }
                .onChange(of: proxy.size) { _, newSize in
                    activePreviewSize = newSize
                    activeGuideRect = LiveFramingGuideOverlay.guideRect(in: newSize, mode: framingMode)
                }
                .onChange(of: framingMode) { _, newMode in
                    OpenDiffHaptics.selection()
                    activeGuideRect = LiveFramingGuideOverlay.guideRect(in: proxy.size, mode: newMode)
                }
            }
            .ignoresSafeArea(edges: .bottom)

            AdaptiveGlassContainer(spacing: 14) {
                VStack(spacing: 14) {
                    Spacer()

                    Picker("Framing Mode", selection: $framingMode) {
                        ForEach(ScannerFramingMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(4)
                    .openDiffGlass(
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                        interactive: true
                    )
                    .frame(maxWidth: 240)

                    HStack(spacing: 18) {
                        PhotosPicker(
                            selection: $selectedPhotoItem,
                            matching: .images
                        ) {
                            Label("Choose Photo", systemImage: "photo.on.rectangle")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .openDiffGlass(in: Capsule(), interactive: true)
                        }
                        .foregroundStyle(.primary)
                        .disabled(cameraController.isCapturing)

                        Button {
                            snapStillPhoto()
                        } label: {
                            ZStack {
                                Circle()
                                    .strokeBorder(.white, lineWidth: 4)
                                    .frame(width: 72, height: 72)
                                Circle()
                                    .fill(cameraController.isCapturing ? Color.gray : Color.white)
                                    .frame(width: 58, height: 58)
                                if cameraController.isCapturing {
                                    ProgressView()
                                        .tint(.black)
                                }
                            }
                            .accessibilityLabel("Snap Photo")
                        }
                        .buttonStyle(.plain)
                        .disabled(cameraController.isCapturing || !cameraController.isSessionRunning)

                        Color.clear
                            .frame(width: 112, height: 36)
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 22)
            }
        }
    }

    @ViewBuilder
    private var reviewFormBody: some View {
        Form {
            if let capturedPreviewImage {
                Section("Captured Frame (\(framingMode.rawValue))") {
                    Image(uiImage: capturedPreviewImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 12) {
                        Button {
                            retakePhoto()
                        } label: {
                            Label("Retake", systemImage: "camera.rotate")
                        }
                        .disabled(isRecognizing)

                        Spacer()

                        PhotosPicker(
                            selection: $selectedPhotoItem,
                            matching: .images
                        ) {
                            Label("Choose Photo", systemImage: "photo.on.rectangle")
                        }
                        .disabled(isRecognizing)
                    }
                }
            } else {
                Section(cameraController.isCameraPermissionDenied ? "Camera Permission Required" : "Capture Source") {
                    if cameraController.isCameraPermissionDenied {
                        ContentUnavailableView {
                            Label("Camera Access Disabled", systemImage: "camera.fill")
                        } description: {
                            Text(
                                cameraController.unavailableReason
                                    ?? "Camera access is disabled or restricted. Enable Camera access in Settings to scan pumps and receipts, or choose a photo below."
                            )
                        } actions: {
                            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                Button("Open Settings") {
                                    openURL(settingsURL)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    } else if let unavailableReason = cameraController.unavailableReason ?? (
                        cameraController.isCameraUnavailable
                            ? "Camera preview is unavailable on this device."
                            : nil
                    ) {
                        Label(unavailableReason, systemImage: "camera.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images
                    ) {
                        Label("Choose Photo", systemImage: "photo.on.rectangle")
                    }
                    .disabled(isRecognizing)

                    if cameraController.isCameraUnavailable {
                        Button {
                            Task {
                                await cameraController.prepareAndStart()
                            }
                        } label: {
                            Label("Retry Camera", systemImage: "camera.viewfinder")
                        }
                        .disabled(isRecognizing)
                    }
                }
            }

            if isRecognizing {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(
                            isReviewAiExtracting
                                ? "Analyzing frame with Apple Intelligence…"
                                : "Running on-device text recognition…"
                        )
                        .foregroundStyle(.secondary)
                        if isReviewAiExtracting {
                            Spacer()
                            AppleIntelligencePill(isBusy: true)
                        }
                    }
                }
            }

            if let errorMessage {
                Section("Scan Notice") {
                    Text(errorMessage)
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                }
            }

            if hasCompletedScan {
                Section("Editable Extracted Values") {
                    if let parsedReceipt {
                        verificationBanner(for: parsedReceipt)
                    }

                    if framingMode == .receipt,
                       let reviewStationName,
                       !reviewStationName.isEmpty {
                        LabeledContent("Station", value: reviewStationName)
                            .font(.subheadline)
                    }

                    OcrCandidateChipsBar(
                        candidates: detectedCandidates,
                        selectedTarget: $candidateTarget,
                        currentTotalCents: currentTotalCostCents,
                        currentVolumeMilliunits: currentVolumeMilliunits
                    ) { candidate, role in
                        assignCandidate(candidate, to: role)
                    }

                    editableRow(
                        title: "Total Cost ($)",
                        placeholder: "e.g., 48.72",
                        text: $totalCostText,
                        keyboardType: .decimalPad,
                        badge: badgeForRequiredDecimalField(
                            currentText: totalCostText,
                            parsedPresent: parsedReceipt?.totalCostCents != nil
                        )
                    )

                    editableRow(
                        title: "Volume (gal)",
                        placeholder: "e.g., 13.924",
                        text: $volumeText,
                        keyboardType: .decimalPad,
                        badge: badgeForRequiredDecimalField(
                            currentText: volumeText,
                            parsedPresent: parsedReceipt?.volumeMilliunits != nil
                        )
                    )

                    if let effectiveDisplay = currentEffectivePriceDisplay {
                        LabeledContent {
                            Text(effectiveDisplay)
                                .font(.subheadline.weight(.semibold))
                                .openDiffNumeric()
                        } label: {
                            HStack(spacing: 6) {
                                Text("Effective $/Gal")
                                ScanFieldBadge(kind: .calculated)
                            }
                        }
                    }

                    if framingMode == .receipt {
                        IsoDatePickerRow(
                            title: "Receipt Date",
                            isoDate: $dateText,
                            badge: badgeForOptionalSimpleField(
                                currentText: dateText,
                                parsedPresent: parsedReceipt?.date != nil
                            )
                        )
                    }
                }
            }

            if !recognizedText.isEmpty {
                Section("Recognized Text") {
                    DisclosureGroup("Inspect Raw OCR Lines (\(lastOcrBlocks.count) blocks)") {
                        Text(recognizedText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    #if DEBUG
                    if !lastOcrBlocks.isEmpty {
                        Button {
                            copyOcrLayoutJson()
                        } label: {
                            Label(
                                copiedLayoutJson ? "Copied OCR Layout JSON" : "Copy OCR Layout JSON",
                                systemImage: copiedLayoutJson ? "checkmark.circle.fill" : "doc.on.doc"
                            )
                        }
                    }
                    #endif
                }
            }
        }
        .modifier(VisibleNavigationBarToolbarModifier())
    }

    @ViewBuilder
    private func editableRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        keyboardType: UIKeyboardType,
        badge: ScanFieldBadgeKind?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let badge {
                    ScanFieldBadge(kind: badge)
                }
            }
            NumericTextField(
                placeholder: placeholder,
                text: text,
                keyboardType: keyboardType
            )
            .openDiffNumeric()
        }
        .padding(.vertical, 2)
    }

    private func badgeForRequiredDecimalField(
        currentText: String,
        parsedPresent: Bool
    ) -> ScanFieldBadgeKind {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .needsReview
        }
        return parsedPresent ? .scanned : .needsReview
    }

    private func badgeForOptionalSimpleField(
        currentText: String,
        parsedPresent: Bool
    ) -> ScanFieldBadgeKind? {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, parsedPresent else {
            return nil
        }
        return .scanned
    }

    private func assignCandidate(_ candidate: OcrNumberCandidate, to role: OcrCandidateRole) {
        OpenDiffHaptics.selection()
        switch role {
        case .total:
            if let text = candidate.editableDollarsText {
                totalCostText = text
            }
        case .gallons:
            if let text = candidate.editableMilliunitsText {
                volumeText = text
            }
        }
    }

    @ViewBuilder
    private func verificationBanner(for receipt: ParsedFuelReceipt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if receipt.totalCostCents != nil && receipt.volumeMilliunits != nil {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total & Gallons Extracted")
                            .font(.subheadline.weight(.semibold))
                        Text("Effective $/Gal calculated automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Partial Scan")
                            .font(.subheadline.weight(.semibold))
                        Text("Edit any missing values or tap a detected number chip below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "doc.text.viewfinder")
                        .foregroundStyle(.secondary)
                }
            }

            if isReviewAiAssisted {
                AppleIntelligencePill(isBusy: false)
            }
        }
    }

    private func applyDraftAndDismiss() {
        dismissKeyboard()
        cameraController.stopRunning()

        let trimmedDate = dateText.trimmingCharacters(in: .whitespacesAndNewlines)
        let editedTotalCents = currentTotalCostCents
        let editedVolume = currentVolumeMilliunits
        let finalDate = (framingMode == .receipt && !trimmedDate.isEmpty) ? trimmedDate : nil
        let finalStation = (framingMode == .receipt) ? reviewStationName : nil

        let editedReceipt = ParsedFuelReceipt(
            totalCostCents: editedTotalCents,
            volumeMilliunits: editedVolume,
            unitPriceMilliunits: nil,
            odometer: nil,
            date: finalDate,
            mathConsistent: nil
        )

        let totalBadge = badgeForRequiredDecimalField(
            currentText: totalCostText,
            parsedPresent: parsedReceipt?.totalCostCents != nil
        )
        let volumeBadge = badgeForRequiredDecimalField(
            currentText: volumeText,
            parsedPresent: parsedReceipt?.volumeMilliunits != nil
        )
        let dateBadge: ScanFieldBadgeKind? = (framingMode == .receipt)
            ? badgeForOptionalSimpleField(
                currentText: dateText,
                parsedPresent: parsedReceipt?.date != nil
            )
            : nil

        #if DEBUG
        let draft = ScannedFuelDraft(
            receipt: editedReceipt,
            totalCostSource: totalBadge,
            volumeSource: volumeBadge,
            dateSource: dateBadge,
            detectedCandidates: detectedCandidates,
            stationName: finalStation,
            isAiAssisted: isReviewAiAssisted,
            ocrBlocks: lastOcrBlocks
        )
        #else
        let draft = ScannedFuelDraft(
            receipt: editedReceipt,
            totalCostSource: totalBadge,
            volumeSource: volumeBadge,
            dateSource: dateBadge,
            detectedCandidates: detectedCandidates,
            stationName: finalStation,
            isAiAssisted: isReviewAiAssisted
        )
        #endif
        OpenDiffHaptics.success()
        onApply(draft)
        dismiss()
    }

    @MainActor
    private func snapStillPhoto() {
        errorMessage = nil
        let previewSize = activePreviewSize
        let guideRect = activeGuideRect

        cameraController.captureStillPhoto { result in
            switch result {
            case let .success(capturedImage):
                cameraController.stopRunning()
                Task {
                    await processSnappedPhoto(
                        capturedImage,
                        previewSize: previewSize,
                        guideRect: guideRect
                    )
                }
            case let .failure(error):
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func retakePhoto() {
        dismissKeyboard()
        selectedPhotoItem = nil
        capturedPreviewImage = nil
        parsedReceipt = nil
        recognizedText = ""
        lastOcrBlocks = []
        detectedCandidates = []
        hasCompletedScan = false
        isRecognizing = false
        isReviewAiExtracting = false
        isReviewAiAssisted = false
        reviewStationName = nil
        errorMessage = nil
        copiedLayoutJson = false
        clearEditableDraftFields()

        Task {
            await cameraController.prepareAndStart()
        }
    }

    @MainActor
    private func processSnappedPhoto(
        _ rawImage: UIImage,
        previewSize: CGSize,
        guideRect: CGRect
    ) async {
        let uprightImage = Self.normalizedUpImage(rawImage)

        if saveScannedPhotosToLibrary {
            await savePhotoToLibraryIfAuthorized(uprightImage)
        }

        let croppedImage = Self.cropUprightImage(
            uprightImage,
            previewSize: previewSize,
            guideRect: guideRect
        )
        capturedPreviewImage = croppedImage
        await scan(uprightImage: croppedImage)
    }

    private func savePhotoToLibraryIfAuthorized(_ image: UIImage) async {
        guard saveScannedPhotosToLibrary else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return
        }
        try? await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }

    @MainActor
    private func loadAndScan(item: PhotosPickerItem) async {
        cameraController.stopRunning()
        errorMessage = nil
        isRecognizing = true

        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let rawImage = UIImage(data: data) else {
                isRecognizing = false
                errorMessage = "Could not load the selected photo."
                return
            }
            let uprightImage = Self.normalizedUpImage(rawImage)
            capturedPreviewImage = uprightImage
            await scan(uprightImage: uprightImage)
        } catch {
            isRecognizing = false
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func scan(uprightImage: UIImage) async {
        errorMessage = nil
        copiedLayoutJson = false
        isReviewAiAssisted = false
        reviewStationName = nil
        isReviewAiExtracting = false
        isRecognizing = true

        guard let cgImage = uprightImage.cgImage else {
            isRecognizing = false
            errorMessage = "Selected image does not contain bitmap data for OCR."
            return
        }

        do {
            let blocks = try await Task.detached(priority: .userInitiated) {
                try Self.recognizeOcrBlocks(cgImage: cgImage, orientation: .up)
            }.value

            lastOcrBlocks = blocks
            recognizedText = blocks.map(\.text).joined(separator: "\n")
            detectedCandidates = OcrNumberCandidateExtractor.extract(from: blocks)

            if SmartFuelOcrSolver.isAppleIntelligenceAvailable {
                isReviewAiExtracting = true
            }
            let result = await SmartFuelOcrSolver.solve(
                image: cgImage,
                fallbackBlocks: blocks,
                mode: framingMode.scanMode
            )
            isReviewAiExtracting = false

            let parsed = result.receipt
            parsedReceipt = parsed
            isReviewAiAssisted = (result.source == .appleIntelligence)
            reviewStationName = (framingMode == .receipt) ? result.stationName : nil
            hasCompletedScan = true
            populateEditableDraftFields(from: parsed)

            let hasAnyParsedField = parsed.totalCostCents != nil
                || parsed.volumeMilliunits != nil
                || (framingMode == .receipt && parsed.date != nil)

            if blocks.isEmpty && !hasAnyParsedField {
                errorMessage = "No readable text was detected. Try retaking with clearer lighting."
            } else if !hasAnyParsedField {
                errorMessage = "Text was recognized, but no fuel values matched automatically. Tap detected numbers or enter values below."
            }
        } catch {
            parsedReceipt = nil
            lastOcrBlocks = []
            detectedCandidates = []
            isReviewAiAssisted = false
            reviewStationName = nil
            isReviewAiExtracting = false
            hasCompletedScan = false
            errorMessage = error.localizedDescription
        }

        isReviewAiExtracting = false
        isRecognizing = false
    }

    private func clearEditableDraftFields() {
        totalCostText = ""
        volumeText = ""
        dateText = todayIsoDate()
    }

    private func populateEditableDraftFields(from receipt: ParsedFuelReceipt) {
        totalCostText = receipt.totalCostCents.map(Formatting.editableDollars(fromCents:)) ?? ""
        volumeText = receipt.volumeMilliunits.map(Formatting.milliunits) ?? ""
        dateText = (framingMode == .receipt ? receipt.date : nil) ?? todayIsoDate()
    }

    #if DEBUG
    private func copyOcrLayoutJson() {
        copiedLayoutJson = DebugOcrLayoutExporter.copyToPasteboard(blocks: lastOcrBlocks)
    }
    #endif

    private static func normalizedUpImage(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up, image.cgImage != nil {
            return image
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private static func cropUprightImage(
        _ uprightImage: UIImage,
        previewSize: CGSize,
        guideRect: CGRect
    ) -> UIImage {
        guard let cgImage = uprightImage.cgImage,
              previewSize.width > 0,
              previewSize.height > 0,
              guideRect.width > 0,
              guideRect.height > 0 else {
            return uprightImage
        }

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let scale = max(previewSize.width / imgW, previewSize.height / imgH)
        guard scale > 0 else { return uprightImage }

        let displayedW = imgW * scale
        let displayedH = imgH * scale
        let offsetX = (displayedW - previewSize.width) * 0.5
        let offsetY = (displayedH - previewSize.height) * 0.5

        let rawCropRect = CGRect(
            x: (guideRect.minX + offsetX) / scale,
            y: (guideRect.minY + offsetY) / scale,
            width: guideRect.width / scale,
            height: guideRect.height / scale
        )

        let boundsRect = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        let clipped = rawCropRect.intersection(boundsRect).integral
        guard !clipped.isNull,
              clipped.width >= 8,
              clipped.height >= 8,
              let croppedCg = cgImage.cropping(to: clipped) else {
            return uprightImage
        }

        return UIImage(cgImage: croppedCg, scale: 1.0, orientation: .up)
    }

    nonisolated private static func recognizeOcrBlocks(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) throws -> [OcrTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0

        let handler = VNImageRequestHandler(
            cgImage: cgImage,
            orientation: orientation,
            options: [:]
        )
        try handler.perform([request])

        let observations = request.results ?? []
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else {
                return nil
            }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }

            return OcrTextBlock(
                text: text,
                xMilli: scaleNormalizedToMilli(observation.boundingBox.origin.x),
                yMilli: scaleNormalizedToMilli(observation.boundingBox.origin.y),
                widthMilli: scaleNormalizedToMilli(observation.boundingBox.size.width),
                heightMilli: scaleNormalizedToMilli(observation.boundingBox.size.height),
                confidenceMilli: scaleConfidenceToMilli(candidate.confidence)
            )
        }
    }

    nonisolated private static func scaleNormalizedToMilli(_ value: CGFloat) -> Int32 {
        let clamped = min(max(Double(value), 0.0), 1.0)
        return Int32((clamped * 1000.0).rounded())
    }

    nonisolated private static func scaleConfidenceToMilli(_ confidence: VNConfidence) -> Int32 {
        let clamped = min(max(Double(confidence), 0.0), 1.0)
        return Int32((clamped * 1000.0).rounded())
    }
}

private struct LiveFramingGuideOverlay: View {
    let guideRect: CGRect
    let mode: ScannerFramingMode
    let isLocked: Bool

    static func guideRect(in size: CGSize, mode: ScannerFramingMode) -> CGRect {
        guard size.width > 0, size.height > 0 else {
            return .zero
        }

        switch mode {
        case .pump:
            let horizontalPadding: CGFloat = 24
            let maxBoxWidth: CGFloat = 360
            let width = min(max(size.width - horizontalPadding * 2, 140), maxBoxWidth)
            let height = min(220, max(size.height * 0.27, 165))
            let originX = (size.width - width) * 0.5
            let originY = max(24, (size.height - height) * 0.34)
            return CGRect(x: originX, y: originY, width: width, height: height)

        case .receipt:
            let horizontalPadding: CGFloat = 44
            let maxBoxWidth: CGFloat = 300
            let width = min(max(size.width - horizontalPadding * 2, 160), maxBoxWidth)
            let maxAvailableHeight = max(220, size.height - 260)
            let height = min(maxAvailableHeight, max(size.height * 0.54, 280))
            let originX = (size.width - width) * 0.5
            let preferredY = (size.height - height) * 0.24
            let maxOriginY = max(20, size.height - 220 - height)
            let originY = max(20, min(preferredY, maxOriginY))
            return CGRect(x: originX, y: originY, width: width, height: height)
        }
    }

    var body: some View {
        if !guideRect.isEmpty {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.03))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isLocked ? Color.green.opacity(0.9) : Color.white.opacity(0.72),
                                style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                            )
                    )
                    .frame(width: guideRect.width, height: guideRect.height)
                    .position(x: guideRect.midX, y: guideRect.midY)

                Text(
                    mode == .pump
                        ? "Align pump total & gallons inside frame"
                        : "Align vertical receipt inside frame"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .openDiffGlass(in: Capsule(), tint: .black.opacity(0.45))
                .position(x: guideRect.midX, y: guideRect.maxY + 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
        }
    }
}
