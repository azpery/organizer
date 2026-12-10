import SwiftUI

struct ArtifactEditTarget: Identifiable {
    let id = UUID()
    let item: ArtifactItem
    let isNew: Bool

    /// New resource pre-filled from a link or a file path (title and type guessed).
    static func new(link: String = "", labels: [String] = [], taskId: String? = nil) -> ArtifactEditTarget {
        let url = link.isEmpty ? "" : ArtifactItem.normalize(link)
        return ArtifactEditTarget(item: ArtifactItem(title: ArtifactItem.suggestedTitle(for: url), url: url,
                                                     kind: ArtifactItem.suggestedKind(for: url), labels: labels, taskId: taskId),
                                  isNew: true)
    }
}

enum ResourcePicker {
    /// Open panel for files and folders; returns the chosen URLs.
    @MainActor static func chooseFiles(multiple: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = multiple
        panel.prompt = "Ajouter"
        panel.message = "Choisis les fichiers ou dossiers à ajouter comme ressources"
        return panel.runModal() == .OK ? panel.urls : []
    }
}

extension Store {
    /// Adds links / files as resources. A single one goes through the editor (returned), several are created directly.
    @discardableResult
    func addResources(_ urls: [URL], labels: [String], taskId: String? = nil) -> ArtifactEditTarget? {
        let links = urls.map { ArtifactItem.normalize($0.isFileURL ? $0.path : $0.absoluteString) }
        if links.count == 1 { return .new(link: links[0], labels: labels, taskId: taskId) }
        for link in links where !artifacts.contains(where: { $0.url == link && $0.taskId == taskId }) {
            upsertArtifact(ArtifactEditTarget.new(link: link, labels: labels, taskId: taskId).item)
        }
        return nil
    }
}

struct ArtifactsView: View {
    @EnvironmentObject var store: Store
    @State private var search = ""
    @State private var kind: ArtifactKind?
    @State private var editing: ArtifactEditTarget?
    @State private var dropTargeted = false

    private var facets: [String] { Array(store.activeFacets).sorted() }

    private var items: [ArtifactItem] {
        store.artifacts.filter { a in
            store.inFacets(a.labels)
                && (kind == nil || a.kind == kind)
                && (search.isEmpty || a.title.localizedCaseInsensitiveContains(search) || a.summary.localizedCaseInsensitiveContains(search)
                    || a.url.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        let list = items
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("Type", selection: $kind) {
                        Text("Tous les types").tag(ArtifactKind?.none)
                        Divider()
                        ForEach(ArtifactKind.allCases) { k in Label(k.label, systemImage: k.icon).tag(Optional(k)) }
                    }
                    .labelsHidden().fixedSize()
                    Spacer()
                    Text("\(list.count) élément\(list.count > 1 ? "s" : "")").font(.callout).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                FacetBar(selected: $store.activeFacets)

                if list.isEmpty {
                    Card {
                        EmptyState(icon: "sparkles", title: "Aucune ressource",
                                   message: "Ajoute un lien ou un fichier avec « + », ou glisse-le ici. Les artifacts et documents que Claude crée pour toi apparaissent aussi ici, rangés par facette.")
                    }
                    .padding(.horizontal, 20)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14)], spacing: 14) {
                        ForEach(list) { a in
                            ArtifactCard(item: a, onEdit: { editing = ArtifactEditTarget(item: a, isNew: false) })
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle("Ressources")
        .searchable(text: $search, placement: .toolbar, prompt: "Rechercher")
        .toolbar {
            Menu {
                Button { editing = .new(labels: facets) } label: { Label("Lien…", systemImage: "link") }
                Button {
                    let urls = ResourcePicker.chooseFiles()
                    if !urls.isEmpty { editing = store.addResources(urls, labels: facets) }
                } label: { Label("Fichier ou dossier…", systemImage: "doc") }
            } label: { Label("Ajouter une ressource", systemImage: "plus") } primaryAction: {
                editing = .new(labels: facets)
            }
            .help("Ajouter un lien ou un fichier (ou glisse-le dans la fenêtre)")
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.08)))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            editing = store.addResources(urls, labels: facets)
            return true
        } isTargeted: { dropTargeted = $0 }
        .sheet(item: $editing) { t in ArtifactEditor(item: t.item, isNew: t.isNew).environmentObject(store) }
    }
}

struct ArtifactCard: View {
    @EnvironmentObject var store: Store
    let item: ArtifactItem
    let onEdit: () -> Void
    @State private var hover = false
    @State private var missing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: item.kind.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(item.kind.color.gradient))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title.isEmpty ? "Sans titre" : item.title).font(.headline).lineLimit(2)
                    Text("\(item.kind.label) · \(Fmt.date(item.createdAt))").font(.caption).foregroundStyle(.secondary)
                    if missing {
                        Label("Fichier introuvable", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    } else {
                        Text(item.location).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                    .opacity(hover ? 1 : 0)
            }
            if !item.summary.isEmpty {
                Text(item.summary).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                ForEach(item.labels, id: \.self) { LabelChip(name: $0, compact: true) }
                if let t = store.task(item.taskId) {
                    Pill(text: t.jiraKey ?? t.title, color: .blue, systemImage: "checklist")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(hover ? 0.14 : 0.05), radius: hover ? 10 : 4, y: hover ? 4 : 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
        .scaleEffect(hover ? 1.01 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { item.open() }
        .help(item.isLocalFile ? item.location : item.url)
        .task(id: item.url) { missing = item.isMissing }
        .contextMenu {
            Button("Ouvrir") { item.open() }
            if item.opensInViewer {
                Button("Ouvrir dans le navigateur") { item.openExternally() }
            } else if item.canOpenInViewer {
                Button("Ouvrir dans le lecteur intégré") { item.openInViewer() }
            }
            if item.isLocalFile {
                Button("Afficher dans le Finder") { item.revealInFinder() }
            }
            Button(item.isLocalFile ? "Copier le chemin" : "Copier le lien") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.isLocalFile ? (item.resolvedURL?.path ?? item.url) : item.url, forType: .string)
            }
            Button("Modifier…", action: onEdit)
            Divider()
            Button("Supprimer", role: .destructive) { store.deleteArtifact(item.id) }
        }
    }
}

struct ArtifactEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var item: ArtifactItem
    let isNew: Bool

    init(item: ArtifactItem, isNew: Bool) {
        _item = State(initialValue: item)
        self.isNew = isNew
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? "Nouvelle ressource" : "Ressource").font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 22)
            Form {
                TextField("Titre", text: $item.title)
                LabeledContent("Lien") {
                    HStack(spacing: 6) {
                        TextField("Lien", text: $item.url, prompt: Text("https://…, file://… ou /chemin/du/fichier"))
                            .labelsHidden()
                            .onSubmit(linkChanged)
                        Button("Choisir…") {
                            if let u = ResourcePicker.chooseFiles(multiple: false).first {
                                item.url = u.absoluteString
                                linkChanged()
                            }
                        }
                    }
                }
                Picker("Type", selection: $item.kind) {
                    ForEach(ArtifactKind.allCases) { k in Label(k.label, systemImage: k.icon).tag(k) }
                }
                TextField("Résumé", text: $item.summary, axis: .vertical).lineLimit(2...5)
                TaskLinkPicker(taskId: $item.taskId)
                Section("Facettes") { LabelEditor(labels: $item.labels) }
            }
            .formStyle(.grouped)
            HStack {
                if !isNew {
                    Button("Supprimer", role: .destructive) { store.deleteArtifact(item.id); dismiss() }.foregroundStyle(.red)
                }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Ajouter" : "Enregistrer") {
                    linkChanged()
                    if item.title.isEmpty { item.title = item.url }
                    store.upsertArtifact(item)
                    dismiss()
                }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(item.url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(22)
        }
        .frame(width: 520, height: 560)
        .onChange(of: item.url) { old, new in
            // A pasted link fills in the title and type; plain typing is left alone until validation.
            if abs(new.count - old.count) > 3 { linkChanged() }
        }
    }

    /// Cleans the link (path → file://) and guesses title / type while they are still untouched.
    private func linkChanged() {
        let link = ArtifactItem.normalize(item.url)
        guard !link.isEmpty else { return }
        let wasAuto = item.title.isEmpty || item.title == ArtifactItem.suggestedTitle(for: item.url)
        if link != item.url { item.url = link }
        if wasAuto { item.title = ArtifactItem.suggestedTitle(for: link) }
        if isNew || item.kind == .link { 
            let k = ArtifactItem.suggestedKind(for: link)
            if k == .file || item.kind == .link || item.kind == .file { item.kind = k }
        }
    }
}
