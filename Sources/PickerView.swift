import AppKit
import SwiftUI

struct PickerLayout {
    let columns: Int
    let rows: Int
    let tileWidth: CGFloat
    let previewHeight: CGFloat
    let spacing: CGFloat = 12
    let padding: CGFloat = 20

    init(count: Int, available: CGSize) {
        let maxWidth = max(240, min(available.width - 44, 1100))
        let maxColumns = max(1, min(4, Int((maxWidth - 40 + 12) / (190 + 12))))
        columns = min(maxColumns, max(1, count))
        rows = count > columns && available.height >= 580 ? 2 : 1
        tileWidth = min(252, (maxWidth - 40 - CGFloat(columns - 1) * 12) / CGFloat(columns))
        previewHeight = max(75, min(tileWidth * 0.60, (available.height - 164) / CGFloat(rows) - 54))
    }

    var capacity: Int { columns * rows }
    var gridHeight: CGFloat { CGFloat(rows) * (previewHeight + 53) + CGFloat(rows - 1) * spacing }
    var width: CGFloat { 2 * padding + CGFloat(columns) * tileWidth + CGFloat(columns - 1) * spacing }
}

@MainActor @Observable
final class PickerModel {
    var windows: [WindowEntry] = []
    var selection = 0
    var layout = PickerLayout(count: 0, available: CGSize(width: 1200, height: 800))
    var images: [WindowID: CGImage] = [:]
    var icons: [pid_t: NSImage] = [:]
    var canCapture = false
    var releaseModifier: Shortcut.Modifier?

    var page: Int { selection / layout.capacity }
    var pageCount: Int { (windows.count + layout.capacity - 1) / layout.capacity }
    var pageRange: Range<Int> {
        let start = min(page * layout.capacity, windows.count)
        return start..<min(start + layout.capacity, windows.count)
    }
}

struct PickerView: View {
    let model: PickerModel
    let select: (WindowID) -> Void
    let changePage: (Int) -> Void
    let openSearch: () -> Void

    var body: some View {
        // SwiftUI can update a tile after the picker has changed pages or been dismissed.
        let visibleWindows = model.windows[model.pageRange]
        let selectedID = model.windows.indices.contains(model.selection) ? model.windows[model.selection].id : nil

        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Switch windows")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !model.windows.isEmpty {
                    Text("\(model.selection + 1) / \(model.windows.count)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .accessibilityLabel("Window \(model.selection + 1) of \(model.windows.count)")
                }
                Button(action: openSearch) {
                    Label("Search", systemImage: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Search windows and Chrome tabs (/)")
            }

            if model.windows.isEmpty {
                Text("Open a window to switch to it.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(model.layout.tileWidth), spacing: model.layout.spacing),
                                   count: model.layout.columns),
                    alignment: .leading, spacing: model.layout.spacing
                ) {
                    ForEach(visibleWindows) { window in
                        WindowTile(
                            window: window, image: model.images[window.id], icon: model.icons[window.pid],
                            selected: selectedID == window.id, previewHeight: model.layout.previewHeight,
                            select: { select(window.id) }
                        )
                    }
                }
                .frame(height: model.layout.gridHeight, alignment: .topLeading)
                footer
            }
        }
        .padding(model.layout.padding)
        .frame(width: model.layout.width)
        .modifier(PickerSurface())
        .fixedSize(horizontal: true, vertical: true)
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 13) {
                if model.canCapture {
                    if let modifier = model.releaseModifier {
                        hint(modifier.symbol, "Release to switch")
                    } else {
                        hint("↵", "Switch")
                    }
                } else {
                    Text("Screen Recording enables previews")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                hint("esc", "Cancel")
                Spacer(minLength: 4)
                pages
            }
            HStack {
                hint("esc", "Cancel")
                Spacer(minLength: 4)
                pages
            }
        }
    }

    private func hint(_ symbol: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(symbol)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 17)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                .accessibilityHidden(true)
            Text(label).font(.system(size: 11))
        }
        .foregroundStyle(Color.white.opacity(0.72))
        .fixedSize()
    }

    @ViewBuilder private var pages: some View {
        if model.pageCount > 1 {
            HStack(spacing: 5) {
                pageButton("chevron.left", label: "Previous page", step: -1)
                Text("\(model.page + 1) of \(model.pageCount)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                pageButton("chevron.right", label: "Next page", step: 1)
            }
        }
    }

    private func pageButton(_ symbol: String, label: String, step: Int) -> some View {
        Button {
            changePage(step)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 24, height: 22)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct WindowTile: View {
    let window: WindowEntry
    let image: CGImage?
    let icon: NSImage?
    let selected: Bool
    let previewHeight: CGFloat
    let select: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 9) {
                preview
                HStack(spacing: 7) {
                    appIcon(size: 21)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(window.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(window.appName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.69))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if window.minimized {
                        Image(systemName: "minus.square")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .help("Minimized")
                    }
                }
                .frame(height: 28)
            }
            .padding(8)
            .background(selected ? Color(red: 0.15, green: 0.25, blue: 0.41) :
                .white.opacity(hovered ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color(red: 0.55, green: 0.78, blue: 1) : .white.opacity(0.10),
                                  lineWidth: selected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(window.title == window.appName ? window.title : "\(window.title), \(window.appName)")
        .accessibilityValue(window.minimized ? "Minimized" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(window.title)
    }

    private var preview: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0.055, green: 0.07, blue: 0.10)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    appIcon(size: 40)
                }
            }
        }
        .frame(height: previewHeight)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func appIcon(size: CGFloat) -> some View {
        if let icon {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: size * 0.65))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        setAccessibilityLabel("Window switcher")
    }
}

struct PickerSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let solid = reduceTransparency || contrast == .increased
        let shape = RoundedRectangle(cornerRadius: 22)
        return content
            .background {
                shape.fill(Color(red: 0.07, green: 0.09, blue: 0.13).opacity(solid ? 1 : 0.87))
                    .background {
                        if !solid { shape.fill(.ultraThinMaterial) }
                    }
            }
            .overlay { shape.strokeBorder(.white.opacity(0.19), lineWidth: 1).allowsHitTesting(false) }
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
    }
}

final class PickerHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
