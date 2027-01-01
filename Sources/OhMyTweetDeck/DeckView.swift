import OhMyTweetDeckCore
import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB,
                  red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

/// TweetDeck-style layout: columns share the window width and scroll sideways only when
/// they would get narrower than `DeckLayout.minColumnWidth`.
struct DeckView: View {
    @EnvironmentObject var model: AppModel
    @State private var customColumnService: Service?
    @AppStorage(AutoRefresh.defaultsKey) private var autoRefresh = AutoRefresh.defaultInterval
    @AppStorage(AdBlock.defaultsKey) private var hideAds = true

    var body: some View {
        GeometryReader { geo in
            let width = DeckLayout.columnWidth(available: geo.size.width, count: model.columns.count)
            ScrollView(.horizontal) {
                HStack(spacing: 1) {
                    ForEach(model.columns) { column in
                        ColumnView(column: column)
                            .frame(width: width)
                    }
                }
                .frame(height: geo.size.height)
            }
            .scrollDisabled(width * Double(model.columns.count) <= geo.size.width + 1)
        }
        .background(Color(nsColor: .separatorColor))
        .alert("Could not save the columns", isPresented: Binding(
            get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } }
        )) {} message: { Text(model.saveError ?? "") }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    model.composePanel.toggle()
                } label: {
                    Label("New Post", systemImage: "square.and.pencil")
                }
                .help("Compose a post (⌘N)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    hideAds.toggle()
                    model.pool.applyAdBlock()
                } label: {
                    Label("Hide ads", systemImage: hideAds ? "nosign" : "megaphone")
                }
                .help(hideAds ? "Ads are hidden in feeds. Click to show them." : "Ads are shown. Click to hide them.")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.pool.reloadAll() } label: {
                    Label("Refresh all columns", systemImage: "arrow.clockwise")
                }
                .help("Refresh all columns (⌘R)")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Auto-refresh", selection: $autoRefresh) {
                        ForEach(AutoRefresh.intervals, id: \.self) { Text(AutoRefresh.label($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Text("Skips a column while you scroll, type, watch or browse away from its home.")
                } label: {
                    Label("Auto-refresh", systemImage: autoRefresh > 0 ? "clock.arrow.circlepath" : "clock")
                }
                .help("Auto-refresh: \(AutoRefresh.label(autoRefresh))")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(Service.allCases) { service in
                        Section(service.displayName) {
                            ForEach(service.feedPresets, id: \.self) { feed in
                                Button(feed.title) { model.addColumn(service, feed: feed) }
                            }
                            Button("Custom path…") { customColumnService = service }
                        }
                    }
                } label: {
                    Label("Add column", systemImage: "plus.rectangle.on.rectangle")
                }
                .help("Add a column")
            }
        }
        .sheet(item: $customColumnService) { service in
            CustomColumnSheet(service: service)
        }
        .sheet(item: $model.pendingXPost) { pending in
            XPostSheet(text: pending.text, image: pending.image) { model.finishXPost($0) }
        }
        // The X sheet belongs to the deck window; keep the floating panel from covering it.
        .onChange(of: model.pendingXPost?.id) { _, id in
            if id != nil { model.composePanel.hide() }
        }
        .onAppear {
            if !model.isDraftEmpty { model.composePanel.showOnceDeckIsUp() }
        }
    }
}

struct ColumnView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openSettings) private var openSettings
    let column: Column

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(rgb: column.service.accentRGB))
                    .frame(width: 4, height: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(column.feed.title).font(.system(size: 12, weight: .semibold))
                    Text(column.service.displayName).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                if column.service == .threads {
                    FilterBadge(filter: model.feedFilter, column: column.id)
                }
                iconButton("chevron.left", "Back") { model.pool.existing(column.id)?.goBack() }
                RefreshButton(status: model.pool.status, column: column.id) { model.pool.reload(column, home: false) }
                Menu {
                    filterMenu
                    Button("Go to column home") { model.pool.reload(column, home: true) }
                    Divider()
                    Button("Move left") { model.move(column, by: -1) }
                    Button("Move right") { model.move(column, by: 1) }
                    Divider()
                    Button("Remove column", role: .destructive) { model.remove(column) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            .background(.bar)
            Divider()
            WebColumnView(column: column, pool: model.pool)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var filterMenu: some View {
        if column.service == .threads {
            Toggle("Filter posts", isOn: Binding(get: { model.feedFilter.rules.enabled },
                                                 set: { model.feedFilter.rules.enabled = $0 }))
            Button("Filter settings…") {
                model.settingsPageRequest = "filter"
                openSettings()
            }
            Divider()
        }
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(help)
    }
}

struct CustomColumnSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let service: Service
    @State private var title = ""
    @State private var path = ""

    var body: some View {
        Form {
            Text("New \(service.displayName) column").font(.headline)
            TextField("Title", text: $title, prompt: Text("e.g. #swiftlang"))
            TextField("Path", text: $path, prompt: Text("e.g. /search?q=swiftlang&f=live"))
            if let host = service.foreignHost(in: path) {
                Text("This address is on \(host). A \(service.displayName) column can only show pages of \(service.origin.host ?? "").")
                    .font(.caption).foregroundStyle(.red)
            } else {
                Text("Any page on \(service.origin.host ?? ""), such as a profile, list or search. You can paste its address.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") {
                    model.addColumn(service, feed: service.feed(for: path, title: title))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(path.trimmingCharacters(in: .whitespaces).isEmpty || service.foreignHost(in: path) != nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

struct RefreshButton: View {
    @ObservedObject var status: RefreshStatus
    let column: UUID
    let action: () -> Void

    var body: some View {
        let state = status.columns[column] ?? LoadState()
        Button(action: action) {
            if !state.isLoading, state.failed || state.keptDraft {
                Image(systemName: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
            } else {
                Image(systemName: "arrow.clockwise").opacity(state.isLoading ? 0 : 1)
            }
        }
        .buttonStyle(.borderless)
        // An overlay, because VoiceOver sees a button that holds only a spinner as a bare spinner.
        .overlay { if state.isLoading { ProgressView().controlSize(.mini).allowsHitTesting(false).accessibilityHidden(true) } }
        .frame(width: 16, height: 16)
        .help(help(state))
        .accessibilityLabel("Reload")
        .accessibilityValue(help(state))
    }

    private func help(_ s: LoadState) -> String {
        let updated = s.updated.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" }
        if s.isLoading { return "Loading…" }
        if s.failed { return ["Could not load. Click to retry", updated].compactMap { $0 }.joined(separator: " · ") }
        if s.keptDraft { return "Not refreshed: this column has unsent text. Click to reload anyway and lose it" }
        return ["Reload", updated].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Hidden-post count and filter health for a Threads column header.
struct FilterBadge: View {
    @ObservedObject var filter: FeedFilterController
    let column: UUID

    var body: some View {
        let state = filter.columns[column] ?? ColumnFilterState()
        let (symbol, tint, help) = describe(state)
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if filter.rules.enabled, state.hidden > 0 { Text("\(state.hidden)").monospacedDigit() }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(tint)
        .help(help)
    }

    private func describe(_ s: ColumnFilterState) -> (String, Color, String) {
        guard filter.rules.enabled else {
            return ("line.3.horizontal.decrease.circle", .secondary.opacity(0.5), "Feed filter is off")
        }
        if s.status == "inactive" {
            return ("exclamationmark.triangle", .orange, "Feed filter found no post text it can read on this page (Threads layout may have changed); posts you want hidden may show")
        }
        if filter.rules.clef.enabled, filter.clefOnline == false {
            return ("line.3.horizontal.decrease.circle.fill", .orange, "\(s.hidden) hidden · no usable answer from the Clef server, rules only")
        }
        if s.status == "paused" {
            return ("line.3.horizontal.decrease.circle", .secondary, "Not filtering profiles or single posts")
        }
        return ("line.3.horizontal.decrease.circle.fill", .secondary, "\(s.hidden) posts hidden")
    }
}
