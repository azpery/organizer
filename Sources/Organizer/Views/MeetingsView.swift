import AVFoundation
import SwiftUI

/// Réunions : enregistrer (micro + son de l'ordinateur), puis lire la transcription et le résumé.
struct MeetingsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var center = MeetingCenter.shared
    @SceneStorage("meetings.selected") private var selectedId = ""
    @State private var search = ""

    private var meetings: [Meeting] {
        store.meetings.filter { m in
            store.inFacets(m.labels)
                && (search.isEmpty || m.title.localizedCaseInsensitiveContains(search)
                    || m.summary.localizedCaseInsensitiveContains(search)
                    || m.segments.contains { $0.text.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        let list = meetings
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                RecorderCard(onStarted: { selectedId = $0 }).padding(12)
                FacetBar(selected: $store.activeFacets).padding(.bottom, 8)
                if list.isEmpty {
                    Spacer()
                    EmptyState(icon: "waveform", title: "Aucune réunion",
                               message: "Lance l'enregistrement au début d'une visio : ton micro et le son de l'ordinateur sont transcrits sur ton Mac, puis résumés.")
                    Spacer()
                } else {
                    List(selection: Binding(get: { selectedId.isEmpty ? nil : selectedId }, set: { selectedId = $0 ?? "" })) {
                        ForEach(list) { m in MeetingRow(meeting: m).tag(m.id) }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .contextMenu(forSelectionType: String.self) { ids in
                        if let id = ids.first, id != center.recordingId {
                            Button("Supprimer", role: .destructive) { store.deleteMeeting(id) }
                        }
                    }
                }
            }
            .frame(width: 320)
            .background(Color.primary.opacity(0.025))

            Divider()

            if let m = store.meeting(selectedId) {
                MeetingDetail(meeting: m).id(m.id)
            } else {
                EmptyState(icon: "waveform.badge.mic", title: "Sélectionne une réunion ou lance un enregistrement")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Réunions")
        .onAppear { if store.meeting(selectedId) == nil, let first = meetings.first { selectedId = first.id } }
        .searchable(text: $search, placement: .toolbar, prompt: "Rechercher dans les réunions")
    }
}

// MARK: - Recorder

private struct RecorderCard: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var center = MeetingCenter.shared
    @AppStorage("meeting.language") private var language = "fr-FR"
    @AppStorage("meeting.microphone") private var microphone = ""
    @State private var microphones: [Microphones.Device] = []
    @State private var title = ""
    @State private var starting = false
    @State private var error: String?
    let onStarted: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if center.isRecording, let since = center.recordingSince {
                HStack(spacing: 8) {
                    PulsingDot()
                    Text("Enregistrement").font(.headline)
                    Spacer()
                    LiveDuration(start: since).font(.system(.title3, design: .rounded).monospacedDigit().weight(.semibold))
                }
                if let m = store.meeting(center.recordingId) {
                    Text(m.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                LevelMeter(label: "Micro", icon: "mic.fill", level: center.micLevel, color: .blue)
                LevelMeter(label: "Ordinateur", icon: "speaker.wave.2.fill", level: center.systemLevel, color: .purple,
                           disabled: center.systemMissing)
                if let w = center.warning {
                    Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    Task { if let m = await center.stop() { onStarted(m.id) } }
                } label: {
                    Label("Terminer et transcrire", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
            } else {
                TextField("Titre", text: $title, prompt: Text(center.suggestedTitle()))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(start)
                HStack(spacing: 8) {
                    Button(action: start) {
                        Label(starting ? "Démarrage…" : "Enregistrer", systemImage: "record.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                    .disabled(starting || !MeetingTranscriber.isAvailable)
                    Picker("Langue", selection: $language) {
                        ForEach(Meeting.languages, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                    .help("Langue parlée pendant la réunion")
                }
                HStack(spacing: 6) {
                    Image(systemName: "mic.fill").font(.caption).foregroundStyle(.secondary)
                    Picker("Micro", selection: $microphone) {
                        Text("Micro par défaut\(Microphones.defaultName.map { " (\($0))" } ?? "")").tag("")
                        Divider()
                        ForEach(microphones) { Text($0.name).tag($0.id) }
                        if !microphone.isEmpty, !microphones.contains(where: { $0.id == microphone }) {
                            Text("Micro débranché").tag(microphone)
                        }
                    }
                    .labelsHidden()
                    .help("Micro enregistré pendant la réunion")
                }
                if !MeetingTranscriber.isAvailable {
                    Label("La transcription sur l'appareil demande macOS 26 ou plus récent.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(center.isRecording ? Color.red.opacity(0.5) : Color.primary.opacity(0.06)))
        .animation(.snappy, value: center.isRecording)
        .onAppear { microphones = Microphones.all() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in microphones = Microphones.all() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in microphones = Microphones.all() }
    }

    private func start() {
        guard !starting, !center.isRecording else { return }
        starting = true
        error = nil
        Task {
            do {
                let m = try await center.start(title: title, language: language)
                title = ""
                onStarted(m.id)
            } catch let e {
                error = (e as? APIError)?.message ?? e.localizedDescription
            }
            starting = false
        }
    }
}

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(.red).frame(width: 10, height: 10)
            .shadow(color: .red.opacity(0.8), radius: on ? 6 : 1)
            .opacity(on ? 1 : 0.45)
            .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { on = true } }
    }
}

private struct LevelMeter: View {
    let label: String
    let icon: String
    let level: Float
    let color: Color
    var disabled = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.caption).foregroundStyle(disabled ? .tertiary : .secondary).frame(width: 16)
            Text(label).font(.caption).foregroundStyle(disabled ? .tertiary : .secondary).frame(width: 66, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color.gradient)
                        .frame(width: max(0, geo.size.width * CGFloat(disabled ? 0 : level)))
                        .animation(.linear(duration: 0.1), value: level)
                }
            }
            .frame(height: 6)
        }
    }
}

private struct MeetingRow: View {
    @ObservedObject private var center = MeetingCenter.shared
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if meeting.id == center.recordingId {
                    Circle().fill(.red).frame(width: 7, height: 7)
                } else if center.isBusy(meeting.id) || meeting.status == .processing {
                    ProgressView().controlSize(.mini)
                } else if meeting.status == .failed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
                Text(meeting.title).font(.callout.weight(.medium)).lineLimit(1)
            }
            Text("\(Fmt.dayHeader(meeting.startedAt)) · \(Fmt.time(meeting.startedAt))\(meeting.duration > 0 ? " · \(Meeting.length(meeting.duration))" : "")")
                .font(.caption).foregroundStyle(.secondary)
            if !meeting.labels.isEmpty {
                HStack(spacing: 4) { ForEach(meeting.labels.prefix(3), id: \.self) { LabelChip(name: $0, compact: true) } }
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Detail

private struct MeetingDetail: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var center = MeetingCenter.shared
    @SceneStorage("notes.selected") private var selectedNote = ""
    @SceneStorage("sidebar") private var sidebar = SidebarItem.meetings.rawValue
    @AppStorage("meeting.clean") private var clean = true
    /// Read here so that the transcript and the summary refresh as soon as a correction is added.
    @AppStorage(Vocabulary.key) private var vocabulary = ""
    @State private var editingVocabulary = false
    @State private var meeting: Meeting
    @State private var confirmDelete = false

    init(meeting: Meeting) { _meeting = State(initialValue: meeting) }

    private static let palette: [Color] = [.blue, .purple, .orange, .teal, .pink, .green, .indigo, .brown]
    private func color(_ speaker: String) -> Color {
        Self.palette[(meeting.speakerKeys.firstIndex(of: speaker) ?? 0) % Self.palette.count]
    }

    private var recording: Bool { meeting.id == center.recordingId }
    private var busy: String? { center.stage[meeting.id] ?? (meeting.status == .processing ? "Traitement…" : nil) }
    private var hasAudio: Bool { !store.audioFiles(of: meeting).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if recording {
                    banner(icon: "record.circle", color: .red,
                           text: "Enregistrement en cours. La transcription démarre quand tu cliques sur « Terminer et transcrire ».")
                } else if let busy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(busy).font(.callout)
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.1)))
                }
                if let error = meeting.error, busy == nil {
                    banner(icon: "exclamationmark.triangle.fill", color: .orange, text: error) {
                        if meeting.status == .failed, hasAudio {
                            Button("Relancer la transcription") { Task { await center.process(meeting.id) } }
                        } else if error.hasPrefix("Résumé") {
                            OllamaToggle(compact: true)
                            Button("Réessayer") { Task { await center.summarize(meeting.id) } }
                        }
                    }
                }
                if let warning = meeting.warning, !recording {
                    banner(icon: "speaker.slash.fill", color: .secondary, text: warning)
                }
                if !meeting.segments.isEmpty {
                    speakers
                    summary
                    transcript
                }
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: store.meeting(meeting.id)) { _, fresh in
            // Transcription, summary… arrive from the background: keep the names being typed here.
            guard var fresh else { return }
            fresh.speakers = fresh.speakers.merging(meeting.speakers) { _, typed in typed }
            meeting = fresh
        }
        .toolbar {
            ToolbarItemGroup {
                if !meeting.segments.isEmpty {
                    Button { copy(meeting.transcript(clean: clean, timestamps: true)) } label: { Label("Copier la transcription", systemImage: "doc.on.doc") }
                        .help("Copier la transcription")
                    Button(action: openNote) { Label("Ouvrir la note", systemImage: "note.text") }
                        .help(meeting.noteId != nil && store.note(meeting.noteId) != nil ? "Ouvrir la note de la réunion" : "Créer la note de la réunion")
                }
                Menu {
                    if hasAudio {
                        Button("Afficher l'audio dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting(store.audioFiles(of: meeting)) }
                        if !recording {
                            Button("Relancer la transcription") { Task { await center.process(meeting.id) } }.disabled(busy != nil)
                            Button("Supprimer l'audio (\(ByteCountFormatter.string(fromByteCount: store.audioSize(of: meeting), countStyle: .file)))") {
                                store.deleteAudio(of: meeting.id)
                            }
                        }
                    }
                    if !meeting.segments.isEmpty {
                        Button("Mettre à jour la note") { store.saveMeetingNote(meeting.id) }
                    }
                    Divider()
                    Button("Supprimer la réunion…", role: .destructive) { confirmDelete = true }.disabled(recording)
                } label: { Label("Plus", systemImage: "ellipsis.circle") }
            }
        }
        .confirmationDialog("Supprimer cette réunion et son audio ?", isPresented: $confirmDelete) {
            Button("Supprimer", role: .destructive) { store.deleteMeeting(meeting.id) }
        } message: { Text("La note créée à partir de la réunion est conservée.") }
    }

    private func save() { store.upsertMeeting(meeting) }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.toast = "✓ Copié"
    }

    private func openNote() {
        let existing = store.note(meeting.noteId)
        guard let note = existing ?? store.saveMeetingNote(meeting.id) else { return }
        selectedNote = note.id
        sidebar = SidebarItem.notes.rawValue
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Titre", text: $meeting.title)
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .bold))
                .onSubmit { meeting.autoTitle = false; save() }
                .onChange(of: meeting.title) { old, new in
                    if old != new, store.meeting(meeting.id)?.title != new { meeting.autoTitle = false; save() }
                }
            HStack(spacing: 10) {
                Label("\(Fmt.longDay(meeting.startedAt)) à \(Fmt.time(meeting.startedAt))", systemImage: "calendar")
                if meeting.duration > 0 { Label(Meeting.length(meeting.duration), systemImage: "clock") }
                if let lang = Meeting.languages.first(where: { $0.id == meeting.language }) { Label(lang.name, systemImage: "globe") }
            }
            .font(.callout).foregroundStyle(.secondary)
            LabelEditor(labels: Binding(get: { meeting.labels }, set: { meeting.labels = $0; save() }))
            TaskLinkPicker(taskId: Binding(get: { meeting.taskId }, set: { meeting.taskId = $0; save() }))
        }
    }

    private func banner(icon: String, color: Color, text: String, @ViewBuilder actions: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.1)))
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(title).font(.headline)
        }
    }

    private var speakers: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Qui parle", icon: "person.2.wave.2")
            FlowLayout(spacing: 8) {
                ForEach(meeting.speakerKeys, id: \.self) { key in
                    HStack(spacing: 6) {
                        Circle().fill(color(key)).frame(width: 9, height: 9)
                        TextField(meeting.name(of: key), text: Binding(
                            get: { meeting.speakers[key] ?? "" },
                            set: { meeting.speakers[key] = $0 }))
                            .textFieldStyle(.plain)
                            .frame(width: 130)
                            .onSubmit { save(); if meeting.noteId != nil { store.saveMeetingNote(meeting.id) } }
                        Image(systemName: key == "me" ? "mic.fill" : "speaker.wave.2.fill").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(color(key).opacity(0.12)))
                    .help(key == "me" ? "Ce que ton micro a capté" : "Ce qui sortait de l'ordinateur")
                }
            }
            Text("Renomme un locuteur puis valide avec Entrée : son nom est repris dans la transcription et la note.")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Résumé", icon: "text.badge.checkmark")
                Spacer()
                if !meeting.summary.isEmpty {
                    Button { copy(meeting.summary) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("Copier le résumé")
                }
                Button(meeting.summary.isEmpty ? "Générer le résumé" : "Régénérer") { Task { await center.summarize(meeting.id) } }
                    .disabled(busy != nil)
            }
            if meeting.summary.isEmpty {
                Text(busy == nil ? "Pas encore de résumé. Il est rédigé par Ollama, sur ton Mac." : "…")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Card { MarkdownPreview(text: Vocabulary.apply(meeting.summary)).frame(maxWidth: .infinity, alignment: .leading) }
                actions
                openPoints
            }
        }
    }

    /// Actions of the summary, each one click away from becoming a task.
    @ViewBuilder private var actions: some View {
        let list = meeting.actions
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Actions à transformer en tâches", systemImage: "checklist").font(.subheadline.weight(.semibold))
                    Spacer()
                    if list.contains(where: { store.task(forAction: $0, of: meeting) == nil }) {
                        Button("Tout créer") { for a in list { store.createTask(fromAction: a, meeting: meeting.id) } }
                            .controlSize(.small)
                    }
                }
                ForEach(list, id: \.self) { action in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if let task = store.task(forAction: action, of: meeting) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text(Vocabulary.apply(action)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("Ouvrir la tâche") { WindowOpener.openTask?(task.id) }.controlSize(.small)
                        } else {
                            Image(systemName: "circle").foregroundStyle(.tertiary)
                            Text(Vocabulary.apply(action)).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button { store.createTask(fromAction: action, meeting: meeting.id) } label: {
                                Label("Créer la tâche", systemImage: "plus")
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
                }
            }
            .padding(.top, 4)
        }
    }

    /// Open points live in one dedicated note, shared by all meetings.
    @ViewBuilder private var openPoints: some View {
        let count = meeting.openPoints.count
        if count > 0 {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.orange)
                Text("\(count) point\(count > 1 ? "s" : "") ouvert\(count > 1 ? "s" : "") \(meeting.openPointsHeading != nil ? "rangé\(count > 1 ? "s" : "") dans" : "à ranger dans") la note « \(Store.openPointsTitle) »")
                    .font(.callout)
                Spacer(minLength: 8)
                Button(meeting.openPointsHeading != nil && store.openPointsNote != nil ? "Ouvrir la note" : "Ajouter à la note") {
                    if meeting.openPointsHeading == nil || store.openPointsNote == nil { store.syncOpenPoints(of: meeting.id) }
                    if let note = store.openPointsNote {
                        selectedNote = note.id
                        sidebar = SidebarItem.notes.rawValue
                    }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.08)))
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("Transcription", icon: "text.quote")
                Spacer()
                Button { editingVocabulary = true } label: { Label("Corriger des mots", systemImage: "character.book.closed") }
                    .controlSize(.small)
                    .help("Mots mal transcrits (noms de produits, de personnes…) et leur bonne orthographe. Les corrections s'appliquent à toutes les réunions.")
                    .popover(isPresented: $editingVocabulary, arrowEdge: .bottom) { VocabularyEditor() }
                Toggle("Sans tics de langage", isOn: $clean).toggleStyle(.switch).controlSize(.small)
                    .help("Retire les « euh », « du coup », « en fait », répétitions… L'original reste disponible en désactivant l'option.")
            }
            LazyVStack(alignment: .leading, spacing: 14) {
                let _ = vocabulary
                ForEach(meeting.segments) { s in
                    let text = Meeting.shown(s.text, clean: clean)
                    if !text.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(color(s.speaker)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(meeting.name(of: s.speaker)).font(.callout.weight(.semibold)).foregroundStyle(color(s.speaker))
                                    Text(Meeting.clock(s.start)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                                }
                                Text(text).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Vocabulary

/// The words the transcription gets wrong and their right spelling (shared by all meetings).
private struct VocabularyEditor: View {
    @AppStorage(Vocabulary.key) private var stored = ""
    @State private var entries: [Vocabulary.Entry] = []
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Corriger des mots").font(.headline)
            Text("Quand la transcription écrit mal un nom, indique ce qu'elle a écrit et la bonne orthographe. La correction s'applique aux réunions passées et à venir, la transcription et les résumés suivants connaissent le terme. Plusieurs variantes : sépare-les par des virgules.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($entries) { $entry in
                        HStack(spacing: 8) {
                            TextField("Transcrit (ex. Strappy)", text: $entry.heard).focused($focused, equals: entry.id)
                            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                            TextField("Correct (ex. Strapi)", text: $entry.correct)
                            Button { entries.removeAll { $0.id == entry.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Supprimer cette correction")
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            .frame(maxHeight: 260)
            Button {
                let entry = Vocabulary.Entry()
                entries.append(entry)
                focused = entry.id
            } label: { Label("Ajouter un mot", systemImage: "plus") }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            entries = Vocabulary.decode(stored)
            if entries.isEmpty { entries = [Vocabulary.Entry()] }
        }
        .onChange(of: entries) { _, fresh in
            // Half-typed rows are kept while the popover is open, only complete ones are saved.
            let complete = fresh.filter { !$0.heard.trimmingCharacters(in: .whitespaces).isEmpty && !$0.correct.trimmingCharacters(in: .whitespaces).isEmpty }
            let encoded = Vocabulary.encode(complete)
            if encoded != stored, !(complete.isEmpty && stored.isEmpty) { stored = encoded }
        }
    }
}
