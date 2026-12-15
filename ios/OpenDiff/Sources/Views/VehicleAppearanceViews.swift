import OpenDiffKit
import SwiftUI
import UIKit

enum VehicleIconPreset: String, CaseIterable, Identifiable, Hashable {
    case sedan
    case coupe
    case hatchback
    case wagon
    case suv
    case truck
    case van
    case convertible
    case motorcycle
    case pushMower = "push_mower"
    case ridingMower = "riding_mower"
    case tractor

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sedan:
            return "Sedan"
        case .coupe:
            return "Coupe"
        case .hatchback:
            return "Hatchback"
        case .wagon:
            return "Wagon"
        case .suv:
            return "SUV"
        case .truck:
            return "Truck"
        case .van:
            return "Van"
        case .convertible:
            return "Convertible"
        case .motorcycle:
            return "Motorcycle"
        case .pushMower:
            return "Push Mower"
        case .ridingMower:
            return "Riding Mower"
        case .tractor:
            return "Tractor"
        }
    }

    var systemImage: String? {
        switch self {
        case .sedan:
            return "car.side.fill"
        case .truck:
            return "truck.pickup.side.fill"
        case .suv:
            return "suv.side.fill"
        case .coupe, .hatchback, .wagon, .van, .convertible,
             .motorcycle, .pushMower, .ridingMower, .tractor:
            return nil
        }
    }

    /// Optical scale normalization so low-profile side silhouettes (Coupe, Convertible,
    /// Hatchback, Wagon) match the horizontal footprint and visual weight of Sedan, SUV, and Truck.
    var opticalScale: CGFloat {
        switch self {
        case .sedan:
            return 1.00
        case .suv:
            return 0.98
        case .truck:
            return 0.96
        case .coupe, .convertible:
            return 1.22
        case .wagon:
            return 1.18
        case .hatchback:
            return 1.16
        case .motorcycle:
            return 1.12
        case .van:
            return 1.10
        case .ridingMower, .tractor:
            return 1.08
        case .pushMower:
            return 1.06
        }
    }
}

struct VehicleColorSwatch: Identifiable, Hashable {
    let name: String
    let hex: String

    var id: String { hex }
}

enum VehicleColorPalette {
    static let swatches: [VehicleColorSwatch] = [
        VehicleColorSwatch(name: "Anodized Charcoal", hex: "#1C1C1E"),
        VehicleColorSwatch(name: "Championship Cream", hex: "#EAE4D7"),
        VehicleColorSwatch(name: "Racing Red", hex: "#DC2626"),
        VehicleColorSwatch(name: "Cobalt Blue", hex: "#2563EB"),
        VehicleColorSwatch(name: "British Racing Green", hex: "#15803D"),
        VehicleColorSwatch(name: "Amber Gold", hex: "#D97706"),
        VehicleColorSwatch(name: "Silver", hex: "#64748B"),
        VehicleColorSwatch(name: "Burnt Orange", hex: "#EA580C"),
    ]

    static func normalizeHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 7, trimmed.first == "#" else {
            return OpenDiffClient.defaultVehicleColorHex
        }
        let hexBody = trimmed.dropFirst()
        guard hexBody.allSatisfy({ ch in
            ("0"..."9").contains(ch) || ("A"..."F").contains(ch)
        }) else {
            return OpenDiffClient.defaultVehicleColorHex
        }
        return trimmed
    }

    static func rgbComponents(fromHex raw: String) -> (red: Double, green: Double, blue: Double) {
        let normalized = normalizeHex(raw)
        let scanner = Scanner(string: String(normalized.dropFirst()))
        var value: UInt64 = 0
        guard scanner.scanHexInt64(&value) else {
            return (0.11, 0.11, 0.118)
        }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return (red, green, blue)
    }

    static func color(fromHex raw: String) -> Color {
        let (red, green, blue) = rgbComponents(fromHex: raw)
        return Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }

    static func hex(from color: Color) -> String {
        let uiColor = UIColor(color)
        if let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = uiColor.cgColor.converted(to: srgbSpace, intent: .defaultIntent, options: nil),
           let components = converted.components,
           components.count >= 3 {
            return formatHex(
                red: Double(components[0]),
                green: Double(components[1]),
                blue: Double(components[2])
            )
        }

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return formatHex(red: Double(red), green: Double(green), blue: Double(blue))
        }
        return OpenDiffClient.defaultVehicleColorHex
    }

    static func relativeLuminance(fromHex raw: String) -> Double {
        let (red, green, blue) = rgbComponents(fromHex: raw)
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    private static func formatHex(red: Double, green: Double, blue: Double) -> String {
        let r = max(0, min(255, Int((red * 255.0).rounded())))
        let g = max(0, min(255, Int((green * 255.0).rounded())))
        let b = max(0, min(255, Int((blue * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func linearize(_ channel: Double) -> Double {
        if channel <= 0.04045 {
            return channel / 12.92
        }
        return pow((channel + 0.055) / 1.055, 2.4)
    }
}

enum VehicleMenuIconRenderer {
    @MainActor
    static func renderIcon(
        for vehicle: Vehicle,
        size: CGFloat = 22,
        colorScheme: ColorScheme,
        displayScale: CGFloat
    ) -> UIImage? {
        let avatar = VehicleAvatarView(
            icon: vehicle.icon,
            colorHex: vehicle.colorHex,
            size: size
        )
        .environment(\.colorScheme, colorScheme)

        let renderer = ImageRenderer(content: avatar)
        renderer.scale = max(displayScale, 2.0)
        renderer.proposedSize = ProposedViewSize(width: size, height: size)
        return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
    }
}

struct VehicleAvatarView: View {
    @Environment(\.colorScheme) private var colorScheme

    let icon: String
    let colorHex: String
    var size: CGFloat = 40

    private var normalizedHex: String {
        VehicleColorPalette.normalizeHex(colorHex)
    }

    private var preset: VehicleIconPreset? {
        VehicleIconPreset(rawValue: icon)
    }

    private var silhouetteColor: Color {
        VehicleColorPalette.color(fromHex: normalizedHex)
    }

    private var luminance: Double {
        VehicleColorPalette.relativeLuminance(fromHex: normalizedHex)
    }

    private var needsLightContrastBacking: Bool {
        preset != nil && colorScheme == .dark && luminance < 0.09
    }

    private var needsDarkContrastBacking: Bool {
        preset != nil && colorScheme == .light && luminance > 0.58
    }

    private var extremeOutlineColor: Color? {
        if needsLightContrastBacking {
            return Color.white.opacity(0.42)
        }
        if needsDarkContrastBacking {
            return Color.black.opacity(0.28)
        }
        return nil
    }

    private var extremeHaloColor: Color? {
        if needsLightContrastBacking {
            return Color.white.opacity(0.22)
        }
        if needsDarkContrastBacking {
            return Color.black.opacity(0.12)
        }
        return nil
    }

    private var resolvedGlyph: String {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            return String(first)
        }
        return "🚗"
    }

    var body: some View {
        let cornerRadius = size * 0.28
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(.secondarySystemFill))

            if let extremeHaloColor {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [extremeHaloColor, extremeHaloColor.opacity(0.0)],
                            center: .center,
                            startRadius: 0,
                            endRadius: size * 0.52
                        )
                    )
            }

            if preset != nil {
                VehicleIconGlyph(
                    icon: icon,
                    resolvedEmoji: resolvedGlyph,
                    size: size,
                    outlineColor: extremeOutlineColor
                )
                .foregroundStyle(silhouetteColor)
            } else {
                VehicleIconGlyph(icon: icon, resolvedEmoji: resolvedGlyph, size: size)
            }

            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct NormalizedSilhouetteShape<Content: Shape>: Shape {
    let base: Content

    func path(in rect: CGRect) -> Path {
        let referenceRect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let rawPath = base.path(in: referenceRect)
        let bounds = rawPath.boundingRect
        guard !bounds.isEmpty, bounds.width > 0, bounds.height > 0 else {
            return rawPath
        }

        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let dx = rect.midX - bounds.midX * scale
        let dy = rect.midY - bounds.midY * scale
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy)
        return rawPath.applying(transform)
    }
}

private struct VehicleIconGlyph: View {
    let icon: String
    let resolvedEmoji: String
    let size: CGFloat
    var outlineColor: Color? = nil

    @ViewBuilder
    private func styledCustomShape<S: Shape>(_ baseShape: S, opticalScale: CGFloat) -> some View {
        let normalized = NormalizedSilhouetteShape(base: baseShape)
        ZStack {
            if let outlineColor {
                normalized
                    .stroke(outlineColor, lineWidth: max(0.85, size * 0.025))
            }
            normalized
                .fill(style: FillStyle(eoFill: true))
        }
        .frame(width: size * 0.68 * opticalScale, height: size * 0.44 * opticalScale)
    }

    var body: some View {
        if let preset = VehicleIconPreset(rawValue: icon) {
            let scale = preset.opticalScale
            switch preset {
            case .sedan, .truck, .suv:
                if let systemImage = preset.systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size * 0.48 * scale, weight: .semibold))
                        .minimumScaleFactor(0.7)
                }
            case .coupe:
                styledCustomShape(CoupeSilhouetteShape(), opticalScale: scale)
            case .hatchback:
                styledCustomShape(HatchbackSilhouetteShape(), opticalScale: scale)
            case .wagon:
                styledCustomShape(WagonSilhouetteShape(), opticalScale: scale)
            case .van:
                styledCustomShape(VanSilhouetteShape(), opticalScale: scale)
            case .convertible:
                styledCustomShape(ConvertibleSilhouetteShape(), opticalScale: scale)
            case .motorcycle:
                styledCustomShape(MotorcycleShape(), opticalScale: scale)
            case .pushMower:
                styledCustomShape(PushMowerShape(), opticalScale: scale)
            case .ridingMower:
                styledCustomShape(RidingMowerShape(), opticalScale: scale)
            case .tractor:
                styledCustomShape(TractorSilhouetteShape(), opticalScale: scale)
            }
        } else {
            Text(resolvedEmoji)
                .font(.system(size: size * 0.54))
                .minimumScaleFactor(0.7)
        }
    }
}

enum UnusedVehicleFocusField: Hashable {}

struct VehicleAppearancePicker<FocusValue: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var icon: String
    @Binding var colorHex: String
    var focusedField: FocusState<FocusValue?>.Binding?
    var emojiFocusValue: FocusValue?

    @State private var emojiInput: String = ""

    init(
        icon: Binding<String>,
        colorHex: Binding<String>,
        focusedField: FocusState<FocusValue?>.Binding? = nil,
        emojiFocusValue: FocusValue? = nil
    ) {
        self._icon = icon
        self._colorHex = colorHex
        self.focusedField = focusedField
        self.emojiFocusValue = emojiFocusValue
    }

    private var selectedPreset: VehicleIconPreset? {
        VehicleIconPreset(rawValue: icon)
    }

    private var normalizedHex: String {
        VehicleColorPalette.normalizeHex(colorHex)
    }

    private var activeColor: Color {
        VehicleColorPalette.color(fromHex: normalizedHex)
    }

    private var activeTileOutlineColor: Color? {
        let luminance = VehicleColorPalette.relativeLuminance(fromHex: normalizedHex)
        if colorScheme == .dark && luminance < 0.09 {
            return Color.white.opacity(0.42)
        }
        if colorScheme == .light && luminance > 0.58 {
            return Color.black.opacity(0.28)
        }
        return nil
    }

    private var activeTileBorderColor: Color {
        activeTileOutlineColor ?? activeColor
    }

    private var activeTileFillColor: Color {
        let luminance = VehicleColorPalette.relativeLuminance(fromHex: normalizedHex)
        if (colorScheme == .dark && luminance < 0.09) || (colorScheme == .light && luminance > 0.58) {
            return Color(.secondarySystemFill)
        }
        return activeColor.opacity(0.14)
    }

    private var selectedSwatchName: String? {
        VehicleColorPalette.swatches.first { $0.hex == normalizedHex }?.name
    }

    private var customColorBinding: Binding<Color> {
        Binding(
            get: { VehicleColorPalette.color(fromHex: normalizedHex) },
            set: { newColor in
                colorHex = VehicleColorPalette.hex(from: newColor)
            }
        )
    }

    private let presetColumns = Array(
        repeating: GridItem(.flexible(), spacing: 8),
        count: 4
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VehicleAvatarView(icon: icon, colorHex: normalizedHex, size: 50)

                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedPreset?.label ?? "Custom Emoji (\(icon))")
                        .font(.subheadline.weight(.semibold))
                    Text(selectedSwatchName ?? normalizedHex)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .openDiffNumeric()
                }
                Spacer()
            }

            LazyVGrid(columns: presetColumns, spacing: 8) {
                ForEach(VehicleIconPreset.allCases) { preset in
                    let isSelected = icon == preset.rawValue
                    Button {
                        OpenDiffHaptics.selection()
                        icon = preset.rawValue
                        emojiInput = ""
                    } label: {
                        VStack(spacing: 5) {
                            VehicleIconGlyph(
                                icon: preset.rawValue,
                                resolvedEmoji: preset.label,
                                size: 28,
                                outlineColor: isSelected ? activeTileOutlineColor : nil
                            )
                            .foregroundStyle(isSelected ? activeColor : .primary)
                            .frame(height: 24)

                            Text(preset.label)
                                .font(.caption2.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? activeTileFillColor : Color(.secondarySystemFill))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isSelected ? activeTileBorderColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 12) {
                Text("Custom Emoji")
                    .font(.subheadline)
                Spacer()
                emojiTextField
                    .frame(width: 64)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(.secondarySystemFill))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                selectedPreset == nil ? Color.accentColor : Color.clear,
                                lineWidth: 1.25
                            )
                    )
            }

            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 44), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(VehicleColorPalette.swatches) { swatch in
                        let isSelected = normalizedHex == swatch.hex
                        Button {
                            OpenDiffHaptics.selection()
                            colorHex = swatch.hex
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(VehicleColorPalette.color(fromHex: swatch.hex))
                                    .frame(width: 30, height: 30)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
                                    )

                                if isSelected {
                                    Circle()
                                        .strokeBorder(Color.primary, lineWidth: 2)
                                        .frame(width: 37, height: 37)
                                }
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(swatch.name)
                    }
                }

                ColorPicker("Custom Color", selection: customColorBinding, supportsOpacity: false)
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            syncEmojiInputFromIcon()
        }
        .onChange(of: icon) { _, _ in
            syncEmojiInputFromIcon()
        }
    }

    @ViewBuilder
    private var emojiTextField: some View {
        let field = TextField("🚗", text: $emojiInput)
            .multilineTextAlignment(.center)
            .submitLabel(.done)
            .onChange(of: emojiInput) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if let firstCluster = trimmed.first {
                    let single = String(firstCluster)
                    if emojiInput != single {
                        emojiInput = single
                    }
                    if icon != single {
                        icon = single
                    }
                } else if selectedPreset == nil {
                    icon = OpenDiffClient.defaultVehicleIcon
                }
            }

        if let focusedField, let emojiFocusValue {
            field.focused(focusedField, equals: emojiFocusValue)
        } else {
            field
        }
    }

    private func syncEmojiInputFromIcon() {
        if VehicleIconPreset(rawValue: icon) == nil {
            let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = trimmed.first {
                emojiInput = String(first)
            }
        } else if !emojiInput.isEmpty {
            emojiInput = ""
        }
    }
}

extension VehicleAppearancePicker where FocusValue == UnusedVehicleFocusField {
    init(icon: Binding<String>, colorHex: Binding<String>) {
        self.init(icon: icon, colorHex: colorHex, focusedField: nil, emojiFocusValue: nil)
    }
}

struct DifferentialMarkView: View {
    @Environment(\.colorScheme) private var colorScheme

    var size: CGFloat = 72
    var tint: Color? = nil

    private var emblemColor: Color {
        if let tint {
            return tint
        }
        return colorScheme == .dark
            ? Color(red: 245.0 / 255.0, green: 243.0 / 255.0, blue: 238.0 / 255.0)
            : Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 20.0 / 255.0)
    }

    var body: some View {
        DifferentialEmblemShape()
            .fill(emblemColor, style: FillStyle(eoFill: true))
            .frame(width: size * 2.05, height: size)
            .accessibilityHidden(true)
    }
}

private struct DifferentialEmblemShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let unit = min(rect.width / 1.96, rect.height / 0.96)
        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(x: cx + u * unit, y: cy + v * unit)
        }

        var path = Path()

        // Enlarged central circular differential housing with upper-right (1:30) breather bump
        let outerR = 0.475 * unit
        let bumpCenter = -Double.pi / 4.0
        let bumpHalfSpan = 20.0 * Double.pi / 180.0
        let bumpHeight = 0.052 * unit
        let perimeterSteps = 240

        for step in 0..<perimeterSteps {
            let theta = (Double(step) / Double(perimeterSteps)) * Double.pi * 2.0
            let delta = atan2(sin(theta - bumpCenter), cos(theta - bumpCenter))
            let bumpOffset: CGFloat
            if abs(delta) < bumpHalfSpan {
                let weight = 0.5 * (1.0 + cos(Double.pi * delta / bumpHalfSpan))
                bumpOffset = bumpHeight * CGFloat(weight)
            } else {
                bumpOffset = 0
            }
            let r = outerR + bumpOffset
            let point = CGPoint(
                x: cx + CGFloat(cos(theta)) * r,
                y: cy + CGFloat(sin(theta)) * r
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()

        // 8 evenly spaced perimeter flange bolt holes (0° through 315° in 45° increments)
        let boltRadius = 0.025 * unit
        let boltRingRadius = 0.418 * unit
        for index in 0..<8 {
            let angle = Double(index) * (Double.pi / 4.0)
            let bx = cx + CGFloat(cos(angle)) * boltRingRadius
            let by = cy + CGFloat(sin(angle)) * boltRingRadius
            path.addEllipse(
                in: CGRect(
                    x: bx - boltRadius,
                    y: by - boltRadius,
                    width: boltRadius * 2,
                    height: boltRadius * 2
                )
            )
        }

        // Single crisp concentric seam ring separating bolted flange from closed center dome
        let seamOuterR = 0.362 * unit
        let seamInnerR = 0.342 * unit
        path.addEllipse(
            in: CGRect(
                x: cx - seamOuterR,
                y: cy - seamOuterR,
                width: seamOuterR * 2,
                height: seamOuterR * 2
            )
        )
        path.addEllipse(
            in: CGRect(
                x: cx - seamInnerR,
                y: cy - seamInnerR,
                width: seamInnerR * 2,
                height: seamInnerR * 2
            )
        )

        // Single thin, tapered crescent contour arc on the left side of the center dome
        let crescentSpan = 54.0 * Double.pi / 180.0
        let crescentOuterR = 0.304 * unit
        let crescentMaxThickness = 0.028 * unit
        let crescentSteps = 24

        for step in 0...crescentSteps {
            let fraction = Double(step) / Double(crescentSteps)
            let alpha = -crescentSpan + fraction * (crescentSpan * 2.0)
            let theta = Double.pi + alpha
            let point = CGPoint(
                x: cx + CGFloat(cos(theta)) * crescentOuterR,
                y: cy + CGFloat(sin(theta)) * crescentOuterR
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        for step in (0...crescentSteps).reversed() {
            let fraction = Double(step) / Double(crescentSteps)
            let alpha = -crescentSpan + fraction * (crescentSpan * 2.0)
            let theta = Double.pi + alpha
            let thickness = crescentMaxThickness * CGFloat(cos((alpha / crescentSpan) * (Double.pi / 2.0)))
            let r = crescentOuterR - thickness
            let point = CGPoint(
                x: cx + CGFloat(cos(theta)) * r,
                y: cy + CGFloat(sin(theta)) * r
            )
            path.addLine(to: point)
        }
        path.closeSubpath()

        // Simplified left & right tapered shoulders -> single vertical collar flange -> stepped axle stub
        let shoulderInnerR: CGFloat = 0.500
        let shoulderAngleSpan = 30.0 * Double.pi / 180.0
        let shoulderArcSteps = 12

        for sign in [CGFloat(-1), CGFloat(1)] {
            // Concentric inner shoulder arc maintaining crisp gap outside housing
            for step in 0...shoulderArcSteps {
                let fraction = Double(step) / Double(shoulderArcSteps)
                let alpha = shoulderAngleSpan - fraction * (shoulderAngleSpan * 2.0)
                let point = pt(
                    sign * shoulderInnerR * CGFloat(cos(alpha)),
                    shoulderInnerR * CGFloat(sin(alpha))
                )
                if step == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }

            // Smooth concave taper into single vertical collar flange
            path.addQuadCurve(to: pt(sign * 0.648, -0.130), control: pt(sign * 0.535, -0.130))
            path.addLine(to: pt(sign * 0.648, -0.188))
            path.addLine(to: pt(sign * 0.715, -0.188))
            path.addLine(to: pt(sign * 0.715, 0.188))
            path.addLine(to: pt(sign * 0.648, 0.188))
            path.addLine(to: pt(sign * 0.648, 0.130))
            path.addQuadCurve(
                to: pt(
                    sign * shoulderInnerR * CGFloat(cos(shoulderAngleSpan)),
                    shoulderInnerR * CGFloat(sin(shoulderAngleSpan))
                ),
                control: pt(sign * 0.535, 0.130)
            )
            path.closeSubpath()

            // Stepped rectangular axle stub separated cleanly from the collar flange
            path.move(to: pt(sign * 0.740, -0.112))
            path.addLine(to: pt(sign * 0.798, -0.112))
            path.addLine(to: pt(sign * 0.798, -0.088))
            path.addLine(to: pt(sign * 0.975, -0.088))
            path.addLine(to: pt(sign * 0.975, 0.088))
            path.addLine(to: pt(sign * 0.798, 0.088))
            path.addLine(to: pt(sign * 0.798, 0.112))
            path.addLine(to: pt(sign * 0.740, 0.112))
            path.closeSubpath()
        }

        return path
    }
}

struct CoupeSilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing low fastback coupe body with semicircular wheel arches
        path.move(to: pt(0.06, 0.62))
        path.addQuadCurve(to: pt(0.11, 0.50), control: pt(0.05, 0.54))
        path.addLine(to: pt(0.32, 0.45))
        path.addQuadCurve(to: pt(0.51, 0.32), control: pt(0.41, 0.34))
        path.addQuadCurve(to: pt(0.84, 0.45), control: pt(0.68, 0.32))
        path.addLine(to: pt(0.92, 0.47))
        path.addQuadCurve(to: pt(0.95, 0.62), control: pt(0.96, 0.54))
        path.addLine(to: pt(0.88, 0.65))
        // Rear wheel arch cutout (semicircle from right edge x=0.87 to x=0.63)
        path.addCurve(
            to: pt(0.63, 0.65),
            control1: pt(0.88, 0.49),
            control2: pt(0.63, 0.49)
        )
        path.addLine(to: pt(0.36, 0.65))
        // Front wheel arch cutout (semicircle from right edge x=0.36 to x=0.12)
        path.addCurve(
            to: pt(0.12, 0.65),
            control1: pt(0.36, 0.49),
            control2: pt(0.12, 0.49)
        )
        path.addLine(to: pt(0.07, 0.64))
        path.closeSubpath()

        // Side window cutout
        path.move(to: pt(0.36, 0.45))
        path.addQuadCurve(to: pt(0.51, 0.36), control: pt(0.43, 0.37))
        path.addQuadCurve(to: pt(0.74, 0.45), control: pt(0.65, 0.36))
        path.closeSubpath()

        // Front wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.155 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.21 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        // Rear wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.665 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.72 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        return path
    }
}

struct PushMowerShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Deck + engine shroud
        path.move(to: pt(0.08, 0.65))
        path.addQuadCurve(to: pt(0.14, 0.55), control: pt(0.09, 0.56))
        path.addLine(to: pt(0.24, 0.55))
        path.addLine(to: pt(0.27, 0.42))
        path.addLine(to: pt(0.45, 0.42))
        path.addLine(to: pt(0.48, 0.55))
        path.addLine(to: pt(0.60, 0.57))
        path.addLine(to: pt(0.60, 0.66))
        path.addLine(to: pt(0.43, 0.66))
        path.addLine(to: pt(0.26, 0.66))
        path.closeSubpath()

        // Angled handle bar with top grip
        path.move(to: pt(0.54, 0.58))
        path.addLine(to: pt(0.81, 0.24))
        path.addLine(to: pt(0.92, 0.24))
        path.addLine(to: pt(0.92, 0.30))
        path.addLine(to: pt(0.84, 0.30))
        path.addLine(to: pt(0.60, 0.60))
        path.closeSubpath()

        // Front small wheel
        path.addEllipse(in: CGRect(x: rect.minX + 0.10 * w, y: rect.minY + 0.61 * h, width: 0.16 * w, height: 0.16 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.15 * w, y: rect.minY + 0.66 * h, width: 0.06 * w, height: 0.06 * h))

        // Rear larger wheel
        path.addEllipse(in: CGRect(x: rect.minX + 0.45 * w, y: rect.minY + 0.57 * h, width: 0.20 * w, height: 0.20 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.515 * w, y: rect.minY + 0.635 * h, width: 0.07 * w, height: 0.07 * h))

        return path
    }
}

struct RidingMowerShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing tractor body + seat + steering column
        path.move(to: pt(0.08, 0.62))
        path.addLine(to: pt(0.09, 0.44))
        path.addQuadCurve(to: pt(0.16, 0.39), control: pt(0.09, 0.39))
        path.addLine(to: pt(0.36, 0.39))
        // Steering column & angled wheel
        path.addLine(to: pt(0.42, 0.29))
        path.addLine(to: pt(0.37, 0.26))
        path.addLine(to: pt(0.40, 0.23))
        path.addLine(to: pt(0.51, 0.30))
        path.addLine(to: pt(0.48, 0.33))
        path.addLine(to: pt(0.44, 0.31))
        path.addLine(to: pt(0.41, 0.52))
        // Step deck & captain's seat
        path.addLine(to: pt(0.61, 0.52))
        path.addLine(to: pt(0.64, 0.45))
        path.addLine(to: pt(0.75, 0.45))
        path.addLine(to: pt(0.78, 0.29))
        path.addLine(to: pt(0.84, 0.29))
        path.addLine(to: pt(0.84, 0.50))
        path.addLine(to: pt(0.90, 0.52))
        path.addLine(to: pt(0.90, 0.62))
        // Rear wheel arch
        path.addCurve(to: pt(0.60, 0.62), control1: pt(0.88, 0.45), control2: pt(0.62, 0.45))
        // Under-belly cutting deck
        path.addLine(to: pt(0.58, 0.70))
        path.addLine(to: pt(0.32, 0.70))
        path.addLine(to: pt(0.30, 0.62))
        // Front wheel arch
        path.addCurve(to: pt(0.11, 0.62), control1: pt(0.28, 0.50), control2: pt(0.13, 0.50))
        path.closeSubpath()

        // Front wheel
        path.addEllipse(in: CGRect(x: rect.minX + 0.13 * w, y: rect.minY + 0.57 * h, width: 0.16 * w, height: 0.16 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.18 * w, y: rect.minY + 0.62 * h, width: 0.06 * w, height: 0.06 * h))

        // Large rear tractor wheel
        path.addEllipse(in: CGRect(x: rect.minX + 0.63 * w, y: rect.minY + 0.50 * h, width: 0.24 * w, height: 0.24 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.705 * w, y: rect.minY + 0.575 * h, width: 0.09 * w, height: 0.09 * h))

        return path
    }
}

struct MotorcycleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Frame, fuel tank, seat, tail, and front fork assembly
        path.move(to: pt(0.18, 0.63))
        path.addLine(to: pt(0.31, 0.30))
        path.addLine(to: pt(0.26, 0.28))
        path.addLine(to: pt(0.29, 0.24))
        path.addLine(to: pt(0.38, 0.27))
        // Tank to seat dip to upswept tail
        path.addQuadCurve(to: pt(0.56, 0.42), control: pt(0.46, 0.27))
        path.addLine(to: pt(0.68, 0.42))
        path.addLine(to: pt(0.89, 0.33))
        path.addLine(to: pt(0.91, 0.38))
        path.addLine(to: pt(0.72, 0.50))
        // Swingarm to rear hub + exhaust lower body
        path.addLine(to: pt(0.80, 0.62))
        path.addLine(to: pt(0.77, 0.65))
        path.addLine(to: pt(0.62, 0.60))
        path.addLine(to: pt(0.42, 0.62))
        path.addLine(to: pt(0.34, 0.44))
        path.addLine(to: pt(0.22, 0.65))
        path.closeSubpath()

        // Front wheel (outer tire, hollow rim, center hub)
        path.addEllipse(in: CGRect(x: rect.minX + 0.08 * w, y: rect.minY + 0.52 * h, width: 0.24 * w, height: 0.24 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.135 * w, y: rect.minY + 0.575 * h, width: 0.13 * w, height: 0.13 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.175 * w, y: rect.minY + 0.615 * h, width: 0.05 * w, height: 0.05 * h))

        // Rear wheel (outer tire, hollow rim, center hub)
        path.addEllipse(in: CGRect(x: rect.minX + 0.66 * w, y: rect.minY + 0.52 * h, width: 0.24 * w, height: 0.24 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.715 * w, y: rect.minY + 0.575 * h, width: 0.13 * w, height: 0.13 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.755 * w, y: rect.minY + 0.615 * h, width: 0.05 * w, height: 0.05 * h))

        return path
    }
}

struct HatchbackSilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing compact 5-door hatchback with sloped C-pillar hatch & wheel arches
        path.move(to: pt(0.06, 0.62))
        path.addQuadCurve(to: pt(0.11, 0.49), control: pt(0.05, 0.54))
        path.addLine(to: pt(0.29, 0.45))
        path.addQuadCurve(to: pt(0.47, 0.30), control: pt(0.37, 0.33))
        path.addLine(to: pt(0.76, 0.30))
        path.addLine(to: pt(0.90, 0.48))
        path.addQuadCurve(to: pt(0.93, 0.62), control: pt(0.94, 0.54))
        path.addLine(to: pt(0.87, 0.65))
        path.addCurve(to: pt(0.62, 0.65), control1: pt(0.87, 0.49), control2: pt(0.62, 0.49))
        path.addLine(to: pt(0.36, 0.65))
        path.addCurve(to: pt(0.11, 0.65), control1: pt(0.36, 0.49), control2: pt(0.11, 0.49))
        path.addLine(to: pt(0.07, 0.64))
        path.closeSubpath()

        // Side greenhouse window cutout
        path.move(to: pt(0.33, 0.45))
        path.addQuadCurve(to: pt(0.48, 0.34), control: pt(0.40, 0.35))
        path.addLine(to: pt(0.73, 0.34))
        path.addLine(to: pt(0.83, 0.46))
        path.closeSubpath()

        // Front wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.15 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.205 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        // Rear wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.66 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.715 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        return path
    }
}

struct WagonSilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing long-roof touring / station wagon body
        path.move(to: pt(0.05, 0.62))
        path.addQuadCurve(to: pt(0.10, 0.49), control: pt(0.04, 0.54))
        path.addLine(to: pt(0.28, 0.45))
        path.addQuadCurve(to: pt(0.45, 0.31), control: pt(0.36, 0.34))
        path.addLine(to: pt(0.85, 0.32))
        path.addLine(to: pt(0.93, 0.48))
        path.addQuadCurve(to: pt(0.95, 0.62), control: pt(0.96, 0.54))
        path.addLine(to: pt(0.89, 0.65))
        path.addCurve(to: pt(0.64, 0.65), control1: pt(0.89, 0.49), control2: pt(0.64, 0.49))
        path.addLine(to: pt(0.35, 0.65))
        path.addCurve(to: pt(0.10, 0.65), control1: pt(0.35, 0.49), control2: pt(0.10, 0.49))
        path.addLine(to: pt(0.06, 0.64))
        path.closeSubpath()

        // Extended touring greenhouse cutout
        path.move(to: pt(0.32, 0.45))
        path.addQuadCurve(to: pt(0.46, 0.35), control: pt(0.38, 0.36))
        path.addLine(to: pt(0.82, 0.355))
        path.addLine(to: pt(0.87, 0.46))
        path.closeSubpath()

        // Front wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.14 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.195 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        // Rear wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.68 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.735 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        return path
    }
}

struct VanSilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing passenger / camper van body with tall roof & short nose
        path.move(to: pt(0.06, 0.63))
        path.addQuadCurve(to: pt(0.10, 0.47), control: pt(0.05, 0.54))
        path.addLine(to: pt(0.21, 0.43))
        path.addQuadCurve(to: pt(0.35, 0.25), control: pt(0.27, 0.29))
        path.addLine(to: pt(0.88, 0.25))
        path.addQuadCurve(to: pt(0.93, 0.31), control: pt(0.93, 0.25))
        path.addLine(to: pt(0.94, 0.62))
        path.addLine(to: pt(0.88, 0.65))
        path.addCurve(to: pt(0.63, 0.65), control1: pt(0.88, 0.49), control2: pt(0.63, 0.49))
        path.addLine(to: pt(0.35, 0.65))
        path.addCurve(to: pt(0.10, 0.65), control1: pt(0.35, 0.49), control2: pt(0.10, 0.49))
        path.addLine(to: pt(0.07, 0.64))
        path.closeSubpath()

        // Panoramic van side window cutout
        path.move(to: pt(0.25, 0.43))
        path.addQuadCurve(to: pt(0.36, 0.29), control: pt(0.30, 0.32))
        path.addLine(to: pt(0.85, 0.29))
        path.addLine(to: pt(0.87, 0.44))
        path.closeSubpath()

        // Front wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.14 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.195 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        // Rear wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.67 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.725 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        return path
    }
}

struct ConvertibleSilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing low open-top convertible / roadster
        path.move(to: pt(0.06, 0.62))
        path.addQuadCurve(to: pt(0.11, 0.50), control: pt(0.05, 0.54))
        path.addLine(to: pt(0.32, 0.46))
        // Raked open A-pillar windshield frame
        path.addLine(to: pt(0.43, 0.32))
        path.addLine(to: pt(0.47, 0.335))
        path.addLine(to: pt(0.39, 0.47))
        // Open cockpit beltline to seat headrest / roll bar bump
        path.addLine(to: pt(0.62, 0.47))
        path.addLine(to: pt(0.655, 0.37))
        path.addQuadCurve(to: pt(0.73, 0.37), control: pt(0.695, 0.35))
        path.addLine(to: pt(0.76, 0.46))
        path.addLine(to: pt(0.92, 0.47))
        path.addQuadCurve(to: pt(0.95, 0.62), control: pt(0.96, 0.54))
        path.addLine(to: pt(0.88, 0.65))
        path.addCurve(to: pt(0.63, 0.65), control1: pt(0.88, 0.49), control2: pt(0.63, 0.49))
        path.addLine(to: pt(0.36, 0.65))
        path.addCurve(to: pt(0.12, 0.65), control1: pt(0.36, 0.49), control2: pt(0.12, 0.49))
        path.addLine(to: pt(0.07, 0.64))
        path.closeSubpath()

        // Front wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.155 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.21 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        // Rear wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.665 * w, y: rect.minY + 0.54 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.72 * w, y: rect.minY + 0.595 * h, width: 0.06 * w, height: 0.06 * h))

        return path
    }
}

struct TractorSilhouetteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + y * h)
        }

        var path = Path()

        // Left-facing utility tractor hood, exhaust stack, cab, and fenders
        path.move(to: pt(0.10, 0.62))
        path.addLine(to: pt(0.10, 0.43))
        path.addQuadCurve(to: pt(0.15, 0.39), control: pt(0.10, 0.39))
        path.addLine(to: pt(0.27, 0.39))
        // Vertical exhaust stack
        path.addLine(to: pt(0.27, 0.24))
        path.addLine(to: pt(0.315, 0.24))
        path.addLine(to: pt(0.315, 0.39))
        path.addLine(to: pt(0.49, 0.39))
        // Tractor cab frame
        path.addLine(to: pt(0.55, 0.20))
        path.addLine(to: pt(0.83, 0.20))
        path.addLine(to: pt(0.86, 0.42))
        path.addLine(to: pt(0.91, 0.45))
        path.addLine(to: pt(0.91, 0.60))
        // Large rear wheel arch
        path.addCurve(to: pt(0.54, 0.60), control1: pt(0.88, 0.38), control2: pt(0.57, 0.38))
        path.addLine(to: pt(0.34, 0.62))
        // Front wheel arch
        path.addCurve(to: pt(0.11, 0.62), control1: pt(0.32, 0.49), control2: pt(0.13, 0.49))
        path.closeSubpath()

        // Cab window cutout
        path.move(to: pt(0.57, 0.39))
        path.addLine(to: pt(0.59, 0.245))
        path.addLine(to: pt(0.79, 0.245))
        path.addLine(to: pt(0.815, 0.39))
        path.closeSubpath()

        // Small front wheel & hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.14 * w, y: rect.minY + 0.56 * h, width: 0.17 * w, height: 0.17 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.195 * w, y: rect.minY + 0.615 * h, width: 0.06 * w, height: 0.06 * h))

        // Tall rear tractor tire & hollow hub
        path.addEllipse(in: CGRect(x: rect.minX + 0.575 * w, y: rect.minY + 0.44 * h, width: 0.30 * w, height: 0.30 * h))
        path.addEllipse(in: CGRect(x: rect.minX + 0.67 * w, y: rect.minY + 0.535 * h, width: 0.11 * w, height: 0.11 * h))

        return path
    }
}
