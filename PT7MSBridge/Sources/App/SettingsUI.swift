import SwiftUI

// MARK: - Settings card

/// One settings group as a macOS System Settings-style card: the group title
/// sits above a rounded container with a subtle fill and a hairline border;
/// the rows inside are separated by hairline dividers. Rows are declared in a
/// result builder so the card can insert the dividers itself — call sites
/// only list their content.
struct SettingsCard: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let rows: [AnyView]

    init(title: String, @SettingsCardRows rows: () -> [AnyView]) {
        self.title = title
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    row
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    if index < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .background(cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(cardBorder, lineWidth: 0.5)
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Subtle card chrome as opacity colors so light and dark mode both keep
    /// the card readable against the window background.
    private var cardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.035) : Color.black.opacity(0.025)
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)
    }
}

/// Result builder for `SettingsCard`: collects the declared rows so the card
/// can separate them with dividers. Conditionals, switches and ForEach are
/// supported.
@resultBuilder
enum SettingsCardRows {
    static func buildExpression(_ row: some View) -> [AnyView] { [AnyView(row)] }
    static func buildBlock(_ components: [AnyView]...) -> [AnyView] {
        components.flatMap { $0 }
    }
    static func buildOptional(_ component: [AnyView]?) -> [AnyView] { component ?? [] }
    static func buildEither(first component: [AnyView]) -> [AnyView] { component }
    static func buildEither(second component: [AnyView]) -> [AnyView] { component }
    static func buildArray(_ components: [[AnyView]]) -> [AnyView] {
        components.flatMap { $0 }
    }
}

// MARK: - Settings row

/// One row inside a `SettingsCard`: title and optional subtitle on the left,
/// the control (toggle, picker, button) on the right — the macOS System
/// Settings row anatomy. Captions that used to sit under a control become the
/// subtitle.
struct SettingsRow<Accessory: View>: View {
    let title: String
    var subtitle: String? = nil
    let accessory: Accessory

    init(title: String, subtitle: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            accessory
        }
    }
}