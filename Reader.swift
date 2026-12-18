import SwiftUI
import AppKit
import AVFoundation
import CryptoKit
import PDFKit

@main
struct ReaderApp: App {
    var body: some Scene {
        WindowGroup { ApplicationSignIn().frame(minWidth: 820, minHeight: 550) }
            .defaultSize(width: 1080, height: 740)
            .commands {
                ArchiveFileCommands()
                ArchiveHelpCommands()
            }
    }
}

private struct ArchiveMenuActions {
    let open: () -> Void
    let create: () -> Void
    let useDefault: () -> Void
    let desktop: (() -> Void)?
    let backup: (() -> Void)?
    let touchIDSettings: (() -> Void)?
    let touchIDEnabled: Bool
    let changeApplicationPassword: () -> Void
    let changeArchivePassword: (() -> Void)?
    let signOut: () -> Void
}

private struct ArchiveMenuKey: FocusedValueKey {
    typealias Value = ArchiveMenuActions
}

private struct ArchiveFileCommands: Commands {
    @FocusedValue(\.archiveMenuActions) private var actions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Divider()
            Button("Open Archive…") { actions?.open() }
                .disabled(actions == nil)
            Button("New Archive on Drive…") { actions?.create() }
                .disabled(actions == nil)
            Button("Use Default Archive") { actions?.useDefault() }
                .disabled(actions == nil)
            Button("Change Archive Password…") { actions?.changeArchivePassword?() }
                .disabled(actions?.changeArchivePassword == nil)
            Divider()
            Button("Import from Signal Desktop…") { actions?.desktop?() }
                .disabled(actions?.desktop == nil)
            Button("Import from Signal Backup…") { actions?.backup?() }
                .disabled(actions?.backup == nil)
        }
        CommandGroup(after: .appSettings) {
            Divider()
            Button("Change Application Password…") { actions?.changeApplicationPassword() }
                .disabled(actions == nil)
            Button(actions?.touchIDEnabled == true ? "Disable Touch ID" : "Enable Touch ID") {
                actions?.touchIDSettings?()
            }
            .disabled(actions?.touchIDSettings == nil)
            Button("Sign Out") { actions?.signOut() }
                .disabled(actions == nil)
        }
    }
}

private struct ArchiveHelpKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    fileprivate var archiveMenuActions: ArchiveMenuActions? {
        get { self[ArchiveMenuKey.self] }
        set { self[ArchiveMenuKey.self] = newValue }
    }

    fileprivate var showArchiveHelp: (() -> Void)? {
        get { self[ArchiveHelpKey.self] }
        set { self[ArchiveHelpKey.self] = newValue }
    }
}

private struct ArchiveHelpCommands: Commands {
    @FocusedValue(\.showArchiveHelp) private var showHelp

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Conversation Archive Help") { showHelp?() }
                .keyboardShortcut("?", modifiers: .command)
                .disabled(showHelp == nil)
        }
    }
}

private enum HelpTopic: String, CaseIterable, Identifiable {
    case unlock = "Open an archive"
    case importing = "Import Signal backups"
    case search = "Find messages and calls"
    case receipts = "Read receipts"
    case verification = "Verify attachments"
    case storage = "Use an external drive"
    var id: Self { self }

    var steps: [String] {
        switch self {
        case .unlock:
            ["Choose Use Default for the archive on this Mac, or Open Archive for an existing archive on another drive.",
             "Enter your archive password and choose Unlock. Once unlocked, the Import menu lets you choose a source."]
        case .importing:
            ["Unlock your archive and choose File → Import from Signal Backup.",
             "Select the SignalBackups folder or a dated snapshot inside it. Enter the Signal backup recovery key.",
             "Reimporting a snapshot can fill in missing details. Existing messages are matched to their archive entries."]
        case .search:
            ["Use the sidebar search to find a conversation or search across messages.",
             "Open a conversation and use its search field to narrow the results.",
             "Select Calls or Files & links to filter the conversation timeline."]
        case .receipts:
            ["Look under an outgoing message for recorded read and view times. Expand Read and view receipts when there are several entries.",
             "If Signal received a receipt after the backup was made, make a fresh backup and import it.",
             "An unavailable receipt means the archive has no read or view record for that message."]
        case .verification:
            ["Open Archive Tools and choose Verify Stored Attachments.",
             "Review the report for files listed by conversation and check the issues before clearing any original backups."]
        case .storage:
            ["To copy an existing archive, unlock it and choose Archive Tools, then Copy Archive to Drive.",
             "To reopen the copy, choose Open Archive and select its ConversationArchive folder.",
             "To start a separate archive on a drive, use New Archive on Drive from the lock screen."]
        }
    }

    var actionTitle: String? {
        switch self {
        case .unlock: "Choose an Existing Archive…"
        case .importing, .receipts: "Import Backups…"
        case .search: "Focus Conversation Search"
        case .verification: "Verify Stored Attachments"
        case .storage: "Copy Archive to Drive…"
        }
    }
}

struct ThreadSummary: Identifiable {
    let id: String
    let entries: [Entry]
    var name: String { entries.max { $0.snapshot < $1.snapshot }?.name ?? "Conversation" }
    var latest: UInt64 { entries.last?.timestamp ?? 0 }
}

struct Reader: View {
    let applicationCredential: ApplicationCredential
    let signOut: () -> Void
    let touchIDSettings: (() -> Void)?
    let touchIDEnabled: Bool
    let changeApplicationPassword: () -> Void
    @State private var showingArchivePasswordChange = false

    @State private var store: Store?
    @State private var database: Archive?
    @State private var createAllowed = true
    @State private var showVerification = false
    @State private var showingHelp = false
    @State private var helpTopic = HelpTopic.unlock
    @State private var helpAction: HelpTopic?
    @FocusState private var searchFocused: Bool
    @State private var salt = Data()
    @State private var archiveKey: SymmetricKey?
    @State private var password = ""
    @State private var confirm = ""
    @State private var reuseApplicationPassword = false
    @State private var busy = false
    @State private var status = ""
    @State private var error = ""
    @State private var folder: URL?
    @State private var recovery = ""
    @State private var showImport = false
    @State private var showDesktopSource = false
    @State private var watchRequested = false
    @State private var watch: Watch?
    private struct Watch: Equatable {
        let folder: URL
        let recovery: String
    }
    @State private var threads: [ThreadSummary] = []
    @State private var selection: String?
    @State private var query = ""
    @State private var conversationQuery = ""
    @State private var limit = 150
    @State private var preview: Attachment?
    @State private var timelineFilter = TimelineFilter.all
    private enum TimelineFilter: String, CaseIterable {
        case all = "All"
        case files = "Files & links"
        case calls = "Calls"
    }

    var body: some View {
        Group {
            if database == nil { lockScreen } else { browser }
        }
        .focusedSceneValue(\.archiveMenuActions, menuActions)
        .focusedSceneValue(\.showArchiveHelp) { openHelp(database == nil ? .unlock : .importing) }
        .sheet(isPresented: $showingHelp, onDismiss: runHelpAction) { helpSheet }
        .task {
            if store == nil {
                do { store = try Store.local() } catch { self.error = error.localizedDescription }
            }
        }
        .task(id: watch) {
            guard let watch else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await checkForBackups(watch)
            }
        }
        .sheet(isPresented: $showImport, onDismiss: { recovery = "" }) { importSheet }
        .confirmationDialog("Signal Desktop database found", isPresented: $showDesktopSource,
                            titleVisibility: .visible) {
            Button("Continue", action: importDesktop)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Quit Signal Desktop before continuing. macOS may ask you to authorize access.")
        }
        .sheet(isPresented: $showVerification) { verificationSheet }
        .sheet(isPresented: $showingArchivePasswordChange) {
            PasswordChangeSheet(title: "Change Archive Password",
                                explanation: "Changes this archive only. Other copies keep their existing passwords.") {
                current, new in
                guard let store, archiveKey != nil, !busy else { throw StorageError.noArchive }
                busy = true
                defer { busy = false }
                let changed = try await Task.detached {
                    try store.changePassword(current: current, new: new)
                }.value
                salt = changed.0
                archiveKey = changed.1
                update(changed.2)
                status = "Archive password changed"
            }
        }
        .sheet(item: $preview) { attachment in
            if let store { AttachmentView(attachment: attachment, media: store.media) }
        }
        .alert("Conversation Archive", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("OK") { error = "" }
        } message: { Text(error) }
    }

    private func openHelp(_ topic: HelpTopic) {
        helpTopic = topic
        helpAction = nil
        showingHelp = true
    }

    private var helpSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Conversation Archive Help").font(.title2.bold())
                Spacer()
                Button("Done") { showingHelp = false }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 20) {
                List(HelpTopic.allCases, selection: Binding<HelpTopic?>(
                    get: { helpTopic }, set: { if let topic = $0 { helpTopic = topic } }
                )) { topic in
                    Text(topic.rawValue).tag(topic)
                }.listStyle(.sidebar).frame(width: 190)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(helpTopic.rawValue).font(.title3.bold())
                        ForEach(Array(helpTopic.steps.enumerated()), id: \.offset) { index, step in
                            Text("\(index + 1). \(step)").fixedSize(horizontal: false, vertical: true)
                        }
                        if let title = helpTopic.actionTitle {
                            let needsUnlock = helpTopic != .unlock
                            Button(title) {
                                helpAction = helpTopic
                                showingHelp = false
                            }
                            .disabled(busy || (needsUnlock && database == nil) || (!needsUnlock && database != nil))
                            .help("Close Help and start this task.")
                            if needsUnlock && database == nil {
                                Text("Unlock your archive to use this shortcut.").foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("© Sumit Chouhan").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 660, height: 390)
    }

    private func runHelpAction() {
        guard let task = helpAction else { return }
        helpAction = nil
        switch task {
        case .unlock: chooseArchive()
        case .importing, .receipts: chooseFolder()
        case .search: searchFocused = true
        case .verification: verifyArchive()
        case .storage: copyArchive()
        }
    }

    var lockScreen: some View {
        let creating = store?.exists == false && createAllowed
        let action = creating ? "Create Archive" : "Unlock Archive"
        return VStack(spacing: 24) {
            VStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text("Conversation Archive").font(.largeTitle.weight(.semibold))
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(creating ? "Create an archive" : "Unlock your archive")
                    .font(.headline)
                if creating {
                    Picker("Archive password", selection: $reuseApplicationPassword) {
                        Text("Separate").tag(false)
                        Text("Same as application").tag(true)
                    }.pickerStyle(.segmented)
                }
                SecureField(creating && reuseApplicationPassword ? "Re-enter application password" : "Archive password",
                            text: $password).onSubmit(unlock)
                if creating && !reuseApplicationPassword {
                    SecureField("Confirm archive password", text: $confirm).onSubmit(unlock)
                    Text("Use at least 12 characters.").font(.caption).foregroundStyle(.secondary)
                }
                Button(action, action: unlock)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || store == nil || password.isEmpty
                              || (creating && !reuseApplicationPassword && (password.count < 12 || password != confirm)))
                if busy { ProgressView().controlSize(.small) }
            }
            .controlSize(.large)
            .padding(22)
            .frame(width: 390)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }

            VStack(spacing: 4) {
                if let store, let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                                     in: .userDomainMask).first,
                   store.root != support.appendingPathComponent("ConversationArchive", isDirectory: true) {
                    Text(store.root.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                   let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                    Text("Version \(version) (build \(build))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 580)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var browser: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Conversations").font(.title2.bold())
                TextField("Search all conversations", text: $query)
                    .focused($searchFocused)
                    .help("Search conversation names, messages, senders, links and attachment names.")
                List(filteredThreads, selection: $selection) { thread in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(thread.name).fontWeight(.semibold).lineLimit(1)
                        Text(thread.entries.last?.text.isEmpty == false ? thread.entries.last!.text : "Attachment")
                            .lineLimit(1).foregroundStyle(.secondary).font(.caption)
                    }.padding(.vertical, 5).tag(thread.id)
                }.listStyle(.sidebar)
                Text(status.isEmpty ? "\(threads.count) conversations" : status)
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16).frame(minWidth: 245, idealWidth: 290, maxWidth: 390)
            if let thread = threads.first(where: { $0.id == selection }) {
                timeline(thread).id(thread.id)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "tray").font(.largeTitle).foregroundStyle(.teal)
                    Text(threads.isEmpty ? "No conversations yet" : "Select a conversation").font(.title2)
                    if threads.isEmpty {
                        Text("Choose a Signal import from the File menu.")
                            .foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            Menu("Archive Tools", systemImage: "externaldrive") {
                Button("Verification Report") { showVerification = true }.disabled(database?.receipt == nil)
                Button("Verify Stored Attachments", action: verifyArchive).disabled(busy)
                Button("Copy Archive to Drive…", action: copyArchive).disabled(busy)
            }
            .help("View verification results, check stored attachments, or copy the archive to a drive.")
            Button("Lock Archive", systemImage: "lock", action: lock).disabled(busy)
                .help("Close the unlocked archive and stop watching for new backups.")
            Button("Help", systemImage: "questionmark.circle") { openHelp(.importing) }
                .help("Open the interactive Conversation Archive guide.")
            if watch != nil {
                Button("Stop Watching", systemImage: "eye.slash") { watch = nil }.disabled(busy)
                    .help("Stop checking the selected folder for new Signal backups.")
            }
            if busy { ProgressView().controlSize(.small) }
        }
        .onChange(of: selection) { _, _ in limit = 150; conversationQuery = ""; timelineFilter = .all }
        .onChange(of: query) { _, value in
            if let selection, !filteredThreads.contains(where: { $0.id == selection }), !value.isEmpty {
                self.selection = nil
            }
        }
    }

    var filteredThreads: [ThreadSummary] {
        guard !query.isEmpty else { return threads }
        return threads.filter { $0.name.localizedCaseInsensitiveContains(query) ||
            $0.entries.contains { matches($0, query) } }
    }

    func matches(_ message: Entry, _ query: String) -> Bool {
        let callDetails = [message.call?.direction, message.call?.outcome, message.call?.participant].compactMap { $0 }
        return query.isEmpty || ([message.text, message.author, message.quote] + message.links + callDetails +
            message.attachments.map(\.name)).contains { $0.localizedCaseInsensitiveContains(query) }
    }

    func timeline(_ thread: ThreadSummary) -> some View {
        let search = conversationQuery.isEmpty && !thread.name.localizedCaseInsensitiveContains(query)
            ? query : conversationQuery
        let entries = thread.entries.filter { entry in
            guard matches(entry, search) else { return false }
            switch timelineFilter {
            case .all: return true
            case .files: return !entry.attachments.isEmpty || !entry.links.isEmpty || !webLinks(entry.text).isEmpty
            case .calls: return entry.call != nil
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(thread.name).font(.title2.bold())
                HStack {
                    TextField("Search this conversation", text: $conversationQuery)
                        .help("Search only the selected conversation.")
                    Picker("Show", selection: $timelineFilter) {
                        ForEach(TimelineFilter.allCases, id: \.self) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("Show all entries, only attachments and links, or only call records.")
                }
            }.padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if entries.count > limit {
                            Button("Load earlier messages") { limit += 150 }
                                .help("Show another page of older entries in this conversation.")
                        }
                        if entries.isEmpty && timelineFilter == .calls {
                            Text("No call records found").foregroundStyle(.secondary).padding(12)
                        }
                        ForEach(entries.suffix(limit)) { message in
                            if let call = message.call { callRow(call) } else { row(message) }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(18)
                }.onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func row(_ message: Entry) -> some View {
        HStack(alignment: .top) {
            if message.outgoing { Spacer(minLength: 45) }
            VStack(alignment: .leading, spacing: 6) {
                Text(message.outgoing ? "You" : message.author)
                    .font(.caption.bold()).foregroundStyle(.teal)
                if !message.quote.isEmpty {
                    Text(message.quote).lineLimit(4).font(.callout).foregroundStyle(.secondary)
                }
                if !message.text.isEmpty { Text(verbatim: message.text).textSelection(.enabled) }
                if let revisions = message.revisions, !revisions.isEmpty {
                    DisclosureGroup("Edit history (\(revisions.count))") {
                        ForEach(revisions) { revision in
                            VStack(alignment: .leading, spacing: 3) {
                                if !revision.text.isEmpty {
                                    Text(verbatim: revision.text).textSelection(.enabled)
                                } else if revision.attachmentCount > 0 {
                                    Text("\(revision.attachmentCount) attachment(s) in this revision")
                                } else {
                                    Text("Content unavailable in this revision")
                                }
                                Text(revision.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }.padding(.vertical, 3)
                        }
                    }.font(.caption)
                }
                if let reactions = message.reactions, !reactions.isEmpty {
                    DisclosureGroup("Reactions (\(reactions.count))") {
                        ForEach(reactions) { reaction in
                            HStack {
                                Text(reaction.emoji).font(.title3)
                                Text(reaction.author)
                                Spacer()
                                if let date = reaction.date {
                                    Text(date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.font(.caption)
                }
                ForEach(Array(Set(message.links + webLinks(message.text))).sorted(), id: \.self) { value in
                    if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                        Link(value, destination: url).lineLimit(2)
                    }
                }
                ForEach(Array(message.attachments.enumerated()), id: \.offset) { _, attachment in
                    Button { preview = attachment } label: {
                        let symbol = attachment.mediaKind == "Voice message" || attachment.type.hasPrefix("audio/")
                            ? "waveform" : (attachment.type.hasPrefix("image/") ? "photo" : "paperclip")
                        Label(attachment.mediaKind ?? attachment.name, systemImage: symbol)
                    }.buttonStyle(.bordered).help("Preview this attachment or save a copy.")
                    if let kind = attachment.mediaKind, kind != attachment.name {
                        Text(attachment.name).font(.caption)
                    }
                    if !attachment.caption.isEmpty { Text(attachment.caption).font(.caption) }
                }
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(.secondary)
                if message.outgoing && !message.conversation.hasSuffix(":self") {
                    receiptDetails(message.readReceipts ?? [])
                }
            }.padding(12).background(message.outgoing ? Color.teal.opacity(0.15) :
                Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            if !message.outgoing { Spacer(minLength: 45) }
        }
    }

    private func receiptDetails(_ receipts: [ReadReceipt]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if receipts.isEmpty {
                Text("Read receipt unavailable")
                    .help("This archive has no read or view receipt for the message.")
            } else if receipts.count == 1, let receipt = receipts.first {
                Text(receiptLabel(receipt))
            } else {
                DisclosureGroup("Read and view receipts") {
                    ForEach(receipts) { receipt in
                        Text(receiptLabel(receipt)).padding(.top, 3)
                    }
                }
            }
        }.font(.caption2).foregroundStyle(.secondary)
    }

    private func receiptLabel(_ receipt: ReadReceipt) -> String {
        let when = receipt.date?.formatted(date: .abbreviated, time: .standard) ?? "Time unavailable"
        return "\(receipt.status) by \(receipt.name) · \(when)"
    }

    private func callRow(_ call: CallRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(call.type, systemImage: call.type == "Video call" ? "video" : "phone")
                .font(.callout.bold())
            let status = [call.direction, call.outcome].compactMap { $0 }.joined(separator: " · ")
            if !status.isEmpty { Text(status) }
            if let participant = call.participant { Text("Initiated by \(participant)") }
            Text("Started " + call.startDate.formatted(date: .abbreviated, time: .standard))
            if let end = call.endDate {
                Text("Ended " + end.formatted(date: .abbreviated, time: .standard))
            }
        }.font(.caption).foregroundStyle(.secondary).padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .frame(maxWidth: .infinity)
    }

    func webLinks(_ text: String) -> [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { $0.url?.absoluteString }.filter { $0.hasPrefix("https://") || $0.hasPrefix("http://") }
    }

    var importSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Signal Backups").font(.title2.bold())
            Text(folder?.lastPathComponent ?? "").foregroundStyle(.secondary)
            Text("Enter the recovery key for the selected Signal Desktop backups.")
            Text("Reimport an older snapshot to recover any read receipts and call details it contains.")
                .font(.callout).foregroundStyle(.secondary)
            SecureField("Signal recovery key", text: $recovery).onSubmit(importBackups)
            Toggle("Import new backups while this archive is unlocked", isOn: $watchRequested)
                .help("Check the chosen backup folder for new snapshots while the app is open and unlocked.")
            HStack {
                Spacer()
                Button("Cancel") { showImport = false }
                Button("Import", action: importBackups).keyboardShortcut(.defaultAction).disabled(recovery.isEmpty)
                    .help("Unlock the selected Signal backup and merge its contents into this archive.")
            }
        }.padding(24).frame(width: 470)
    }

    private var menuActions: ArchiveMenuActions? {
        guard !busy, !showImport, !showDesktopSource, !showVerification, !showingHelp, !showingArchivePasswordChange, preview == nil else {
            return nil
        }
        return ArchiveMenuActions(open: { chooseArchive() }, create: { chooseArchive(create: true) },
                                  useDefault: useDefaultArchive, desktop: canImport ? chooseDesktopImport : nil,
                                  backup: canImport ? chooseFolder : nil, touchIDSettings: touchIDSettings,
                                  touchIDEnabled: touchIDEnabled, changeApplicationPassword: changeApplicationPassword,
                                  changeArchivePassword: archiveKey != nil ? { showingArchivePasswordChange = true } : nil,
                                  signOut: signOut)
    }

    private func useDefaultArchive() {
        do { selectStore(try Store.local(), canCreate: true) }
        catch { self.error = error.localizedDescription }
    }

    private var canImport: Bool {
        archiveKey != nil && !busy && !showImport && !showDesktopSource && !showVerification
    }

    private func chooseDesktopImport() {
        guard canImport else { return }
        if SignalDesktop.isAvailable {
            showDesktopSource = true
        } else {
            error = "No Signal Desktop database was found in the standard location for this macOS user."
        }
    }

    private func importDesktop() {
        guard let store, let archiveKey, !busy else { return }
        let salt = self.salt
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached {
                    try SignalDesktop.withImport { batch in
                        try store.merge([batch], salt: salt, key: archiveKey)
                    }
                }.value
                update(result.0)
                status = "\(result.1) new messages and calls from Signal Desktop"
                showVerification = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func chooseFolder() {
        guard canImport else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose Backup Folder"
        let suggested = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/signal/SignalBackups")
        if FileManager.default.fileExists(atPath: suggested.path) { panel.directoryURL = suggested }
        guard panel.runModal() == .OK else { return }
        folder = panel.url
        watchRequested = false
        showImport = true
    }

    func update(_ archive: Archive) {
        database = archive
        threads = Dictionary(grouping: archive.messages.values, by: \.conversation).map { id, entries in
            ThreadSummary(id: id, entries: entries.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) })
        }.sorted { ($0.latest, $0.id) > ($1.latest, $1.id) }
    }

    func unlock() {
        guard let store, !busy, !password.isEmpty else { return }
        let reuse = !store.exists && createAllowed && reuseApplicationPassword
        guard store.exists || !createAllowed || reuse || (password.count >= 12 && password == confirm) else {
            error = "Choose an archive password of at least 12 characters and enter it twice."
            return
        }
        let entered = password
        let allowCreate = createAllowed
        password = ""; confirm = ""; busy = true
        Task {
            do {
                let opened = try await Task.detached {
                    if reuse, try !applicationCredential.matches(entered) {
                        throw ApplicationSignInError.incorrectPassword
                    }
                    return try store.open(password: entered, allowCreate: allowCreate)
                }.value
                salt = opened.0
                archiveKey = opened.1
                createAllowed = false
                update(opened.2)
                busy = false
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }

    func lock() {
        watch = nil
        reuseApplicationPassword = false
        archiveKey = nil; database = nil; threads = []; selection = nil
        status = ""; query = ""; conversationQuery = ""; preview = nil
    }

    func importBackups() {
        guard let folder, let store, let archiveKey, !busy, !recovery.isEmpty else { return }
        let entered = recovery
        let keepWatching = watchRequested
        let salt = self.salt
        recovery = ""; showImport = false; busy = true
        Task {
            do {
                let result = try await Task.detached {
                    let folders = try Store.snapshots(in: folder)
                    let snapshots = try folders.map { try SignalBackup.read($0, recovery: entered) }
                    return try store.merge(snapshots, salt: salt, key: archiveKey)
                }.value
                update(result.0)
                status = "\(result.2) new snapshots · \(result.1) new messages"
                showVerification = true
                if keepWatching {
                    let parent = FileManager.default.fileExists(atPath: folder.appendingPathComponent("main").path)
                        ? folder.deletingLastPathComponent() : folder
                    watch = Watch(folder: parent, recovery: entered)
                }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    private func chooseDirectory(_ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func selectStore(_ selected: Store, canCreate: Bool) {
        lock()
        self.store = selected
        createAllowed = canCreate
        password = ""
        confirm = ""
    }

    private func chooseArchive(create: Bool = false) {
        guard let folder = chooseDirectory(create ? "Choose Drive Folder" : "Open Archive") else { return }
        do {
            if create {
                let root = folder.appendingPathComponent("ConversationArchive", isDirectory: true)
                guard !FileManager.default.fileExists(atPath: root.path) else { throw StorageError.destination }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                selectStore(Store(root: root), canCreate: true)
            } else {
                let selected = Store(root: folder)
                guard selected.exists else { throw StorageError.noArchive }
                selectStore(selected, canCreate: false)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func copyArchive() {
        guard let store, let archiveKey, !busy, let parent = chooseDirectory("Copy Archive Here") else { return }
        let salt = self.salt
        busy = true
        Task {
            defer { busy = false }
            do {
                let copied = try await Task.detached { try store.copy(to: parent, salt: salt, key: archiveKey) }.value
                selectStore(copied, canCreate: false)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func verifyArchive() {
        guard let store, let archiveKey, !busy else { return }
        let salt = self.salt
        busy = true
        Task {
            defer { busy = false }
            do {
                update(try await Task.detached { try store.verify(salt: salt, key: archiveKey) }.value)
                showVerification = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private var verificationSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Archive Verification").font(.title2.bold())
                Spacer()
                Button("Done") { showVerification = false }.keyboardShortcut(.defaultAction)
            }
            if let receipt = database?.receipt {
                Text(receipt.checked.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                if let uncertain = receipt.uncertainMatches, uncertain > 0 {
                    Text("\(uncertain) records were skipped because the match was uncertain.")
                }
                if let reasons = receipt.matchReasons {
                    ForEach(reasons.keys.sorted(), id: \.self) { reason in
                        Text("\(reason) · \(reasons[reason, default: 0])")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let snapshots = receipt.snapshotsAdded, let messages = receipt.messagesAdded,
                   let previous = receipt.previouslyArchived {
                    Text("\(snapshots) new snapshots · \(messages) new messages · \(previous) previously archived")
                }
                Text("\(receipt.verified) unique attachments verified · \(receipt.issues.count) issues")
                    .fontWeight(.semibold)
                if let previous = receipt.previousAttachmentIssues, let added = receipt.newAttachmentIssues,
                   let resolved = receipt.resolvedAttachmentIssues {
                    Text("Previous report: \(previous) attachment issues · \(added) new · \(resolved) resolved")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let repaired = receipt.repairedAttachmentReferences {
                    Text("Archive attachment references repaired from Signal Desktop · \(repaired)")
                        .font(.callout)
                }
                if let counts = receipt.desktopImportCounts {
                    DisclosureGroup("Signal Desktop import coverage") {
                        ForEach(counts.keys.sorted(), id: \.self) { label in
                            Text("\(label) · \(counts[label, default: 0])")
                        }
                    }
                }
                if let counts = receipt.desktopMediaCounts {
                    DisclosureGroup("Signal Desktop attachment check") {
                        ForEach(counts.keys.sorted(), id: \.self) { reason in
                            Text("\(reason) · \(counts[reason, default: 0])")
                        }
                    }
                }
                Text("Approximate archive size: " + ByteCountFormatter.string(fromByteCount: receipt.encryptedBytes, countStyle: .file))
                    .foregroundStyle(.secondary)
                if !receipt.issues.isEmpty {
                    List(receipt.issues) { issue in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: issue.conversation + " · " + issue.filename).fontWeight(.medium)
                            Text(issue.reason).foregroundStyle(.secondary)
                        }
                    }.frame(height: 270)
                }
            }
        }.padding(24).frame(width: 650)
    }

    private func checkForBackups(_ watch: Watch) async {
        guard let store, let archiveKey, let database, !busy, !showImport, !showingArchivePasswordChange else { return }
        let known = database.imports
        let salt = self.salt
        busy = true
        defer { busy = false }
        do {
            let result = try await Task.detached {
                let folders = try Store.snapshots(in: watch.folder)
                var pending: [ArchiveImport] = []
                for folder in folders {
                    let main = try Data(contentsOf: folder.appendingPathComponent("main"), options: .mappedIfSafe)
                    guard !known.contains(main.sha.hex), try Store.mediaReady(for: folder) else { continue }
                    pending.append(try SignalBackup.read(folder, recovery: watch.recovery))
                }
                return pending.isEmpty ? nil : try store.merge(pending, salt: salt, key: archiveKey)
            }.value
            guard !Task.isCancelled else { return }
            if let result {
                update(result.0)
                status = "\(result.2) new snapshots · \(result.1) new messages"
            }
        } catch {
            status = "Watching · last check could not read the backup"
        }
    }
}

struct AttachmentView: View {
    let attachment: Attachment
    let media: URL
    @Environment(\.dismiss) private var dismiss
    @State private var data: Data?
    @State private var player: AVAudioPlayer?
    @State private var error = ""
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(attachment.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let data {
                if attachment.type.hasPrefix("image/"), let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 490)
                } else if attachment.type == "application/pdf", let pdf = PDFDocument(data: data) {
                    PDFPreview(document: pdf).frame(height: 480)
                } else if attachment.type.hasPrefix("audio/") {
                    HStack {
                        Button("Play") { play(data) }
                        Button("Stop") { player?.stop(); player?.currentTime = 0 }
                    }
                } else if attachment.type.hasPrefix("text/"), let string = String(data: data, encoding: .utf8) {
                    ScrollView { Text(verbatim: string).textSelection(.enabled) }.frame(maxHeight: 450)
                } else {
                    Text("Save a copy to open this file in another app.").foregroundStyle(.secondary)
                }
                Button("Save a Copy…") { save(data) }
                    .help("Export a decrypted copy of this attachment to a folder you choose.")
            } else if error.isEmpty { ProgressView() }
            if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
        }.padding(20).frame(minWidth: 490)
        .task {
            do {
                data = try await Task.detached { try attachment.read(at: media) }.value
            } catch { self.error = error.localizedDescription }
        }.onDisappear { player?.stop() }
    }

    func play(_ data: Data) {
        do {
            player = try AVAudioPlayer(data: data)
            if player?.play() != true { error = "This audio format could not be played." }
        } catch { self.error = "This audio format could not be played. Save a copy to open it in another app." }
    }

    func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = URL(fileURLWithPath: attachment.name).lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) }
        catch { self.error = error.localizedDescription }
    }
}

struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) { view.document = document }
}
