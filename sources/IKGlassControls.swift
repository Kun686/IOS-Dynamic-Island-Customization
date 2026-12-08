import SwiftUI

// MARK: - 设置页的一行
//
@available(iOS 16.0, *)
struct IKSettingsLink<Destination: View>: View {
    let title: String
    var detail: String
    var icon: String?
    var color: Color?
    @ViewBuilder var destination: () -> Destination

    init(_ title: String, detail: String = "", icon: String? = nil, color: Color? = nil,
         @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.color = color
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 12) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(color ?? .gray, in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                }
                Text(title)
                Spacer(minLength: 6)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 32)
        }
    }
}

@available(iOS 16.0, *)
struct IKChoiceRow: View {
    let title: String
    var detail: String
    var selected: Bool
    var action: () -> Void
    init(_ title: String, detail: String = "", selected: Bool, action: @escaping () -> Void) {
        self.title = title; self.detail = detail; self.selected = selected; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: .systemBlue)) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@available(iOS 16.0, *)
struct IKSettingsColor: View {
    let title: String
    let color: WritableKeyPath<Settings, String>
    @EnvironmentObject private var store: Store

    init(_ title: String, color: WritableKeyPath<Settings, String>) {
        self.title = title
        self.color = color
    }

    var body: some View {
        ColorPicker(selection: store.colorSelection(for: color), supportsOpacity: false) {
            HStack {
                Text(title)
                Spacer(minLength: 6)
                Text(store.s[keyPath: color].uppercased())
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { store.flushPendingEdits() }
    }
}

@available(iOS 16.0, *)
struct IKPresetSwatch: View {
    let title: String
    let colors: [Color]
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay {
                        Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(.black.opacity(0.72), in: Circle())
                        }
                    }
                    .frame(height: 32)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 玻璃控件

// 两条窄边都画在轨道内，中心留给系统滑块；列表滚动时无需取样后方内容。
@available(iOS 16.0, *)
struct IKSwitchRim: View {
    let isOn: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Capsule().strokeBorder(
                scheme == .dark ? Color.white.opacity(0.38) : Color.black.opacity(isOn ? 0.32 : 0.40),
                lineWidth: 0.8)
            Capsule().inset(by: 0.9).strokeBorder(
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.94), location: 0),
                    .init(color: .white.opacity(0.55), location: 0.18),
                    .init(color: .clear, location: 0.47),
                    .init(color: .black.opacity(isOn ? 0.32 : 0.24), location: 0.80),
                    .init(color: .white.opacity(scheme == .dark ? 0.46 : 0.70), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.4)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@available(iOS 16.0, *)
struct IKSettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    let compact: Bool

    init(_ title: String, isOn: Binding<Bool>, compact: Bool = false) {
        self.title = title; _isOn = isOn; self.compact = compact
    }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var decorated: Bool { !reduceTransparency && contrast == .standard }

    private var control: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.switch)
            .tint(Color(uiColor: .systemGreen))
            .labelsHidden()
            .fixedSize()
            .background {
                if #available(iOS 26.0, *), decorated && !compact {
                    Color.clear.glassEffect(.regular, in: Capsule())
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay {
                if decorated { IKSwitchRim(isOn: isOn) }
            }
            .frame(minWidth: 44, minHeight: 44)
    }

    var body: some View {
        if compact {
            control
        } else {
            HStack(spacing: 8) {
                Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isOn.toggle() } } label: {
                    Text(title)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                control
            }
        }
    }
}

// 选项：少数几项并排（分段），多项收进选择器。选择器那一行同样是“标题贴行首、取值贴行尾”
@available(iOS 16.0, *)
struct IKSettingsChoice<Value: Hashable>: View {
    var title: String
    @Binding var choice: Value
    var options: [(String,Value)]
    var menu: Bool
    init(_ title: String, selection: Binding<Value>, _ options: [(String,Value)], menu: Bool = false) {
        self.title = title; _choice = selection; self.options = options; self.menu = menu
    }
    private var picker: some View {
        Picker(title, selection: $choice) {
            ForEach(options.indices, id: \.self) { index in
                Text(options[index].0).tag(options[index].1)
            }
        }
    }
    var body: some View {
        if menu {
            picker.pickerStyle(.menu).tint(.secondary)
        } else {
            picker.pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }
}

@available(iOS 16.0, *)
struct IKResetButton: View {
    let title: String
    let scope: SettingsReset
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var result: SettingsResetResult?
    @State private var tapCount = 0

    private func message(for outcome: SettingsResetResult) -> String {
        switch outcome {
        case .restored: return "已恢复默认值"
        case .alreadyDefault: return "当前已是默认值"
        case .saveFailed: return "保存失败，点按重试"
        }
    }

    var body: some View {
        Button {
            let outcome = store.restore(scope)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { result = outcome }
            tapCount += 1
            if outcome == .saveFailed {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            UIAccessibility.post(notification: .announcement, argument: title + "，" + message(for: outcome))
        } label: {
            HStack {
                Text(title)
                if let result {
                    Spacer(minLength: 8)
                    Text(message(for: result))
                        .font(.footnote)
                        .foregroundStyle(result == .saveFailed ? Color(uiColor: .systemRed) : .secondary)
                        .multilineTextAlignment(.trailing)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(Color(uiColor: .systemBlue))
        .accessibilityLabel(Text(title))
        .task(id: tapCount) {
            guard result != nil, result != .saveFailed else { return }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { result = nil }
        }
        .onDisappear { result = nil }
    }
}

// 行尾按钮按内容定宽，与相邻输入框或按钮独立响应。
@available(iOS 16.0, *)
struct IKActionButton: View {
    enum Kind { case primary, secondary, destructive }
    let title: String
    var systemImage: String?
    var kind: Kind
    var iconColor: Color?
    var compact: Bool
    var action: () -> Void
    init(_ title: String, systemImage: String? = nil, kind: Kind = .secondary, compact: Bool = false,
         iconColor: Color? = nil, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.kind = kind; self.compact = compact
        self.iconColor = iconColor; self.action = action
    }
    var body: some View {
        Button(role: kind == .destructive ? .destructive : nil, action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundColor(iconColor)
                        .accessibilityHidden(true)
                }
                Text(title)
            }
            .font(compact ? .subheadline : .body)
            .frame(minWidth: compact ? 44 : nil, maxWidth: compact ? nil : .infinity,
                   minHeight: 44, alignment: compact ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(kind == .destructive ? .red : Color(uiColor: .systemBlue))
    }
}
