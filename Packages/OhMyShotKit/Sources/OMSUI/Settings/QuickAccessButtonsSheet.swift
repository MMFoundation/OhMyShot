import OMSCore
import OMSDesign
import SwiftUI

/// Settings › Quick Access › Customize Buttons…: a Quick Access card drawn large, with every spot it has for a button.
/// Clicking one chooses its tool. Every change is kept at once; Done only closes.
struct QuickAccessButtonsSheet: View {
    @Bindable var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    private var spots: Binding<CardSpots> {
        Binding(
            get: { settings.quickAccessSpots ?? .standard(for: settings.quickAccessButtons) },
            set: { settings.quickAccessSpots = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Card Buttons", bundle: .module)
                .font(.headline)
            CardSpotPreview(spots: spots, deletesImmediately: settings.deletesCapturesImmediately)
            CardSpotOptions(spots: spots, deletesImmediately: settings.deletesCapturesImmediately)
            HStack {
                Button {
                    settings.quickAccessSpots = nil
                    settings.quickAccessButtons = ItemLayout()
                } label: {
                    Text("Restore Defaults", bundle: .module)
                }
                .disabled(settings.quickAccessSpots == nil && settings.quickAccessButtons.isDefault)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Done", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: CardSpotPreview.width * CardSpotPreview.scale + 40)
    }
}

private struct CardSpotPreview: View {
    @Binding var spots: CardSpots
    let deletesImmediately: Bool
    @State private var hovered: CardSpots.Spot?
    @State private var hoversPicture = false

    /// The card drawn, in a card's own points: as short as holds every spot at the size chosen.
    private var card: CGSize {
        let button = (CardControlLayout.buttonSize * spots.buttonSize.scale).rounded()
        let pill = (26 * spots.buttonSize.scale).rounded()
        return CGSize(width: Self.width, height: max(172, button * 5 + 40, (button + 12) * 2 + pill * 3 + 8))
    }
    static let width: CGFloat = 240
    static let scale: CGFloat = 1.6

    var body: some View {
        let k = Self.scale
        let frames = CardSpotLayout.frames(
            in: card, occupied: Set(CardSpots.Spot.allCases), pillWidth: CaptureCardView.pillWidth(for: .medium),
            scale: spots.buttonSize.scale
        )
        return ZStack(alignment: .topLeading) {
            SamplePicture()
            // The shade a card under the pointer has.
            Color.black.opacity(0.22)
            Menu {
                CardToolMenu(tools: CardSpots.pictureTools, selected: $spots.picture, deletesImmediately: deletesImmediately)
            } label: {
                Rectangle()
                    .fill(Color.white.opacity(hoversPicture && hovered == nil ? 0.12 : 0))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { hoversPicture = $0 }
            // The row under the card says the same to VoiceOver.
            .accessibilityHidden(true)
            ForEach(CardSpots.Spot.allCases, id: \.self) { spot in
                if let frame = frames[spot] {
                    menu(for: spot, size: CGSize(width: frame.width * k, height: frame.height * k))
                        .offset(x: frame.minX * k, y: frame.minY * k)
                }
            }
        }
        .frame(width: card.width * k, height: card.height * k, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card * k, style: .continuous))
    }

    private func menu(for spot: CardSpots.Spot, size: CGSize) -> some View {
        let immediately = deletesImmediately
        let tool = spots[spot]
        let name = tool?.title(deletesImmediately: immediately) ?? String(localized: "None", bundle: .module)
        return Menu {
            CardToolMenu(
                tools: CardSpots.Tool.allCases,
                selected: Binding(get: { spots[spot] }, set: { spots.assign($0, to: spot) }),
                deletesImmediately: immediately
            )
        } label: {
            SpotFace(
                tool: tool, isMiddle: CardSpots.Spot.middle.contains(spot), isHovered: hovered == spot,
                deletesImmediately: immediately, isLight: spots.hasLightButtons, isSolid: spots.hasSolidButtons,
                k: Self.scale * spots.buttonSize.scale
            )
            .frame(width: size.width, height: size.height)
            .contentShape(Capsule())
            // Treat the icon and text as a single menu target for VoiceOver.
            .accessibilityElement(children: .ignore)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: size.width, height: size.height)
        .onHover { inside in
            if inside { hovered = spot } else if hovered == spot { hovered = nil }
        }
        .help(tool == nil ? Self.name(of: spot) : name)
        .accessibilityLabel(Text(verbatim: String(localized: "\(Self.name(of: spot)): \(name)", bundle: .module)))
    }

    private static func name(of spot: CardSpots.Spot) -> String {
        switch spot {
        case .leading1: return String(localized: "Top left", bundle: .module)
        case .leading5: return String(localized: "Bottom left", bundle: .module)
        case .trailing1: return String(localized: "Top right", bundle: .module)
        case .trailing5: return String(localized: "Bottom right", bundle: .module)
        case .topCenter: return String(localized: "Top center", bundle: .module)
        case .bottomCenter: return String(localized: "Bottom center", bundle: .module)
        default: return rowName(of: spot)
        }
    }

    private static func rowName(of spot: CardSpots.Spot) -> String {
        if let index = CardSpots.Spot.leading.firstIndex(of: spot) {
            return String(localized: "Left \(index + 1)", bundle: .module)
        }
        if let index = CardSpots.Spot.trailing.firstIndex(of: spot) {
            return String(localized: "Right \(index + 1)", bundle: .module)
        }
        let index = CardSpots.Spot.middle.firstIndex(of: spot) ?? 0
        return String(localized: "Middle \(index + 1)", bundle: .module)
    }
}

private struct CardToolMenu: View {
    let tools: [CardSpots.Tool]
    @Binding var selected: CardSpots.Tool?
    let deletesImmediately: Bool

    var body: some View {
        ForEach(tools, id: \.self) { tool in
            Toggle(isOn: Binding(get: { selected == tool }, set: { _ in selected = tool })) {
                Label {
                    Text(verbatim: tool.title(deletesImmediately: deletesImmediately))
                } icon: {
                    Image(systemName: tool.symbol(deletesImmediately: deletesImmediately))
                }
            }
        }
        Divider()
        Toggle(isOn: Binding(get: { selected == nil }, set: { _ in selected = nil })) {
            Text("None", bundle: .module)
        }
    }
}

private struct CardSpotOptions: View {
    @Binding var spots: CardSpots
    let deletesImmediately: Bool

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            pictureRow
            sizeRow
            colorRow
            fillRow
        }
    }

    private var sizeRow: some View {
        GridRow {
            Text("Button Size", bundle: .module)
            Picker(selection: $spots.buttonSize) {
                ForEach(CardSpots.ButtonSize.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            } label: {
                Text("Button Size", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var colorRow: some View {
        GridRow {
            Text("Button Color", bundle: .module)
            Picker(selection: $spots.hasLightButtons) {
                Text("White on Black", bundle: .module).tag(false)
                Text("Black on White", bundle: .module).tag(true)
            } label: {
                Text("Button Color", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var fillRow: some View {
        GridRow {
            Text("Button Background", bundle: .module)
            Picker(selection: $spots.hasSolidButtons) {
                Text("Transparent", bundle: .module).tag(false)
                Text("Solid", bundle: .module).tag(true)
            } label: {
                Text("Button Background", bundle: .module)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var pictureRow: some View {
        let name = spots.picture?.title(deletesImmediately: deletesImmediately) ?? String(localized: "None", bundle: .module)
        return GridRow {
            Text("Click on Picture", bundle: .module)
            Menu {
                CardToolMenu(tools: CardSpots.pictureTools, selected: $spots.picture, deletesImmediately: deletesImmediately)
            } label: {
                Text(verbatim: name)
            }
            .fixedSize()
            .accessibilityLabel(Text("Click on Picture", bundle: .module))
            .accessibilityValue(Text(verbatim: name))
        }
    }
}

/// One spot of the card drawn: the button it has, as the card draws it, or a dashed outline with a plus.
private struct SpotFace: View {
    let tool: CardSpots.Tool?
    let isMiddle: Bool
    let isHovered: Bool
    let deletesImmediately: Bool
    let isLight: Bool
    let isSolid: Bool

    /// Its button's size on the drawn card, against a card's own.
    let k: CGFloat

    var body: some View {
        ZStack {
            if let tool {
                if isMiddle {
                    Capsule().fill(Color(white: isHovered ? Theme.ActionWhite.hover : Theme.ActionWhite.fill))
                    HStack(spacing: 6 * k) {
                        Image(systemName: tool.symbol(deletesImmediately: deletesImmediately))
                            .font(.system(size: 12 * k, weight: .bold))
                        Text(verbatim: tool.pillTitle(deletesImmediately: deletesImmediately) ?? tool.title(deletesImmediately: deletesImmediately))
                            .font(.system(size: 13 * k, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(Color(white: Theme.ActionWhite.ink))
                    .padding(.horizontal, 6 * k)
                } else {
                    let fill = CardButton.roundFill(light: isLight, solid: isSolid, hovering: isHovered)
                    Circle().fill(Color(white: fill.white).opacity(fill.alpha))
                    Image(systemName: tool.symbol(deletesImmediately: deletesImmediately))
                        .font(.system(size: 10.5 * k, weight: .bold))
                        .foregroundStyle(isLight ? .black : .white)
                }
            } else {
                Capsule().fill(Color.black.opacity(isHovered ? 0.45 : 0.18))
                Capsule().strokeBorder(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                Image(systemName: "plus")
                    .font(.system(size: 9 * k, weight: .bold))
                    .foregroundStyle(.white)
            }
            if isHovered {
                Capsule().strokeBorder(Color.white, lineWidth: 2)
            }
        }
    }
}

/// A stand-in for a capture: two windows on a soft gradient.
private struct SamplePicture: View {
    var body: some View {
        GeometryReader { area in
            let size = area.size
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [Color(red: 0.55, green: 0.69, blue: 0.93), Color(red: 0.86, green: 0.67, blue: 0.82), Color(red: 0.98, green: 0.82, blue: 0.64)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                window.frame(width: size.width * 0.56, height: size.height * 0.62)
                    .offset(x: size.width * 0.12, y: size.height * 0.14)
                window.frame(width: size.width * 0.46, height: size.height * 0.5)
                    .offset(x: size.width * 0.42, y: size.height * 0.36)
            }
        }
        .accessibilityHidden(true)
    }

    private var window: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.75)).frame(width: 8, height: 8) }
            }
            ForEach([0.8, 0.6, 0.7, 0.4], id: \.self) { share in
                GeometryReader { line in
                    Capsule().fill(Color.black.opacity(0.1)).frame(width: line.size.width * share)
                }
                .frame(height: 7)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
    }
}
