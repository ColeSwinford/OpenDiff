import OpenDiffKit
import SwiftUI
import UIKit

enum OpenDiffHaptics {
    @MainActor
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    @MainActor
    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }

    @MainActor
    static func warning() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.warning)
    }

    @MainActor
    static func error() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.error)
    }

    @MainActor
    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }
}

@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
}

enum StatusPillStyle {
    /// Crisp, high-contrast badge for table/list log rows.
    case inline
    /// Adaptive Liquid Glass pill (iOS 26+) or `.ultraThinMaterial` fallback for floating overlays & summary badges.
    case glass
}

struct StatusPill: View {
    let text: String
    var systemImage: String? = nil
    let color: Color
    var style: StatusPillStyle = .inline

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .modifier(StatusPillSurfaceModifier(color: color, style: style))
    }
}

private struct StatusPillSurfaceModifier: ViewModifier {
    let color: Color
    let style: StatusPillStyle

    func body(content: Content) -> some View {
        switch style {
        case .inline:
            content
                .background(color.opacity(0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(color.opacity(0.28), lineWidth: 0.75)
                )
        case .glass:
            content
                .openDiffGlass(in: Capsule(), tint: color.opacity(0.18), interactive: false)
        }
    }
}

struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

private final class PassThroughKeyboardAccessoryContainer: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

private final class WindowAwareNumericTextField: UITextField {
    var onMoveToWindow: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onMoveToWindow?()
        }
    }
}

struct NumericTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .numberPad
    var textAlignment: NSTextAlignment = .natural
    var isFocused: Binding<Bool>? = nil
    var onDone: (() -> Void)? = nil

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: NumericTextField
        weak var textField: UITextField?

        init(parent: NumericTextField) {
            self.parent = parent
        }

        @objc func editingChanged(_ sender: UITextField) {
            let updated = sender.text ?? ""
            if parent.text != updated {
                parent.text = updated
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if let isFocused = parent.isFocused, !isFocused.wrappedValue {
                DispatchQueue.main.async {
                    isFocused.wrappedValue = true
                }
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if let isFocused = parent.isFocused, isFocused.wrappedValue {
                DispatchQueue.main.async {
                    isFocused.wrappedValue = false
                }
            }
        }

        @objc func doneTapped() {
            if let textField {
                textField.resignFirstResponder()
            } else {
                dismissKeyboard()
            }
            parent.onDone?()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextField {
        let textField = WindowAwareNumericTextField(frame: .zero)
        textField.placeholder = placeholder
        textField.text = text
        textField.keyboardType = keyboardType
        textField.textAlignment = textAlignment
        textField.font = .preferredFont(forTextStyle: .body)
        textField.adjustsFontForContentSizeCategory = true
        textField.textColor = .label
        textField.accessibilityLabel = placeholder
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.delegate = context.coordinator
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.editingChanged(_:)),
            for: .editingChanged
        )

        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.autoresizingMask = .flexibleWidth
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(
                barButtonSystemItem: .done,
                target: context.coordinator,
                action: #selector(Coordinator.doneTapped)
            ),
        ]
        toolbar.sizeToFit()
        let toolbarHeight = max(toolbar.frame.height, 44)
        let bottomPadding: CGFloat = 8
        let accessoryContainer = PassThroughKeyboardAccessoryContainer(
            frame: CGRect(x: 0, y: 0, width: 320, height: toolbarHeight + bottomPadding)
        )
        accessoryContainer.autoresizingMask = .flexibleWidth
        accessoryContainer.backgroundColor = .clear
        accessoryContainer.isOpaque = false
        toolbar.frame = CGRect(x: 0, y: 0, width: 320, height: toolbarHeight)
        toolbar.autoresizingMask = [.flexibleWidth, .flexibleBottomMargin]
        accessoryContainer.addSubview(toolbar)
        textField.inputAccessoryView = accessoryContainer

        context.coordinator.textField = textField
        let coordinator = context.coordinator
        textField.onMoveToWindow = { [weak textField] in
            guard let textField else { return }
            Self.syncFirstResponderIfNeeded(
                for: textField,
                isFocused: coordinator.parent.isFocused
            )
        }
        return textField
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextField,
        context: Context
    ) -> CGSize? {
        let height = uiView.intrinsicContentSize.height
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            width = max(uiView.intrinsicContentSize.width, 88)
        }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.textField = uiView

        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
            uiView.accessibilityLabel = placeholder
        }
        if uiView.keyboardType != keyboardType {
            uiView.keyboardType = keyboardType
            uiView.reloadInputViews()
        }
        if uiView.textAlignment != textAlignment {
            uiView.textAlignment = textAlignment
        }
        if uiView.text != text {
            uiView.text = text
        }
        Self.syncFirstResponderIfNeeded(for: uiView, isFocused: isFocused)
    }

    private static func syncFirstResponderIfNeeded(
        for uiView: UITextField,
        isFocused: Binding<Bool>?
    ) {
        guard let isFocused else { return }
        let shouldFocus = isFocused.wrappedValue
        guard shouldFocus != uiView.isFirstResponder else { return }

        DispatchQueue.main.async { [weak uiView] in
            guard let uiView, uiView.window != nil else { return }
            if shouldFocus && !uiView.isFirstResponder {
                uiView.becomeFirstResponder()
            } else if !shouldFocus && uiView.isFirstResponder {
                uiView.resignFirstResponder()
            }
        }
    }
}

private struct OpenDiffGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: shape)
                } else {
                    content.glassEffect(.regular.tint(tint), in: shape)
                }
            } else {
                if interactive {
                    content.glassEffect(.regular.interactive(), in: shape)
                } else {
                    content.glassEffect(.regular, in: shape)
                }
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(
                        (tint ?? Color.primary).opacity(0.16),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

private struct OpenDiffClearGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    content.glassEffect(.clear.tint(tint).interactive(), in: shape)
                } else {
                    content.glassEffect(.clear.tint(tint), in: shape)
                }
            } else {
                if interactive {
                    content.glassEffect(.clear.interactive(), in: shape)
                } else {
                    content.glassEffect(.clear, in: shape)
                }
            }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(
                        (tint ?? Color.white).opacity(0.22),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

struct OpenDiffValidationMessageView: View {
    let message: String
    var systemImage: String = "exclamationmark.circle.fill"
    var color: Color = .red

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: systemImage)
                .font(.caption)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
        .padding(.top, 2)
    }
}

private struct OpenDiffValidationHighlightModifier: ViewModifier {
    let isInvalid: Bool
    let message: String?

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content
                .padding(.horizontal, isInvalid ? 8 : 0)
                .padding(.vertical, isInvalid ? 6 : 0)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isInvalid ? Color.red.opacity(0.08) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isInvalid ? Color.red.opacity(0.55) : Color.clear, lineWidth: 1)
                )

            if isInvalid, let message, !message.isEmpty {
                OpenDiffValidationMessageView(message: message)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isInvalid)
    }
}

extension View {
    func openDiffGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(OpenDiffGlassModifier(shape: shape, tint: tint, interactive: interactive))
    }

    func openDiffClearGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(OpenDiffClearGlassModifier(shape: shape, tint: tint, interactive: interactive))
    }

    func openDiffNumeric() -> some View {
        self
            .monospacedDigit()
            .contentTransition(.numericText())
    }

    func openDiffValidationHighlight(
        isInvalid: Bool,
        message: String? = "Required"
    ) -> some View {
        modifier(OpenDiffValidationHighlightModifier(isInvalid: isInvalid, message: message))
    }

    func openDiffDismissKeyboardOnTap() -> some View {
        background(
            WindowKeyboardDismissInstaller()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }
}

private final class WindowKeyboardDismissTapGestureRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(handleTap))
    }

    @objc private func handleTap() {
        guard state == .ended else { return }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        var currentView: UIView? = touch.view
        while let view = currentView {
            if view is UITextField || view is UITextView || view is UIButton {
                return false
            }
            if view is UIControl && Self.hasNavigationBarAncestor(for: view) {
                return false
            }
            currentView = view.superview
        }
        return true
    }

    private static func hasNavigationBarAncestor(for view: UIView) -> Bool {
        var ancestor: UIView? = view.superview
        while let current = ancestor {
            if current is UINavigationBar {
                return true
            }
            ancestor = current.superview
        }
        return false
    }
}

private final class WindowKeyboardDismissInstallerView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachRecognizerIfNeeded()
    }

    func attachRecognizerIfNeeded() {
        guard let window else { return }
        let alreadyAttached = window.gestureRecognizers?.contains {
            $0 is WindowKeyboardDismissTapGestureRecognizer
        } ?? false
        guard !alreadyAttached else { return }
        window.addGestureRecognizer(WindowKeyboardDismissTapGestureRecognizer())
    }
}

private struct WindowKeyboardDismissInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> WindowKeyboardDismissInstallerView {
        let view = WindowKeyboardDismissInstallerView(frame: .zero)
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ uiView: WindowKeyboardDismissInstallerView, context: Context) {
        uiView.attachRecognizerIfNeeded()
    }
}

struct IsoDatePickerRow: View {
    let title: String
    @Binding var isoDate: String
    var badge: ScanFieldBadgeKind? = nil

    private var dateBinding: Binding<Date> {
        Binding(
            get: {
                Formatting.date(fromIsoDate: isoDate) ?? Date()
            },
            set: { newValue in
                isoDate = Formatting.isoDate(from: newValue)
            }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            DatePicker(title, selection: dateBinding, displayedComponents: .date)

            if let badge {
                ScanFieldBadge(kind: badge)
            }
        }
        .onAppear {
            if Formatting.parseIsoDate(isoDate) == nil {
                isoDate = Formatting.isoDate(from: Date())
            }
        }
    }
}

struct OptionalIsoDatePickerRow: View {
    let toggleTitle: String
    let dateTitle: String
    @Binding var hasDate: Bool
    @Binding var isoDate: String

    private var dateBinding: Binding<Date> {
        Binding(
            get: {
                Formatting.date(fromIsoDate: isoDate) ?? Date()
            },
            set: { newValue in
                isoDate = Formatting.isoDate(from: newValue)
            }
        )
    }

    var body: some View {
        Toggle(toggleTitle, isOn: $hasDate)
            .onChange(of: hasDate) { _, enabled in
                if enabled && Formatting.parseIsoDate(isoDate) == nil {
                    isoDate = Formatting.isoDate(from: Date())
                }
            }

        if hasDate {
            DatePicker(dateTitle, selection: dateBinding, displayedComponents: .date)
        }
    }
}
