import SwiftUI
import UniformTypeIdentifiers

struct QuotesView: View {
    @EnvironmentObject var store: Store
    @SceneStorage("quotes.selected") private var selectedId = ""
    @SceneStorage("sidebar") private var sidebar = SidebarItem.quotes.rawValue
    @SceneStorage("invoices.selected") private var selectedInvoiceId = ""
    @State private var statusFilter: QuoteStatus?

    private var list: [Quote] {
        store.quotes.filter { q in
            (statusFilter == nil || q.status == statusFilter)
                && (store.client(q.clientId).map(store.clientInFacets) ?? store.activeFacets.isEmpty)
        }
    }

    var body: some View {
        let items = list
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                summary.padding(14)
                Picker("", selection: $statusFilter) {
                    Text("Tous").tag(QuoteStatus?.none)
                    ForEach(QuoteStatus.allCases) { Text($0.label).tag(Optional($0)) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.bottom, 8)
                if items.isEmpty {
                    Spacer()
                    EmptyState(icon: "doc.badge.ellipsis", title: "Aucun devis", message: "Crée un devis pour un client, puis transforme-le en facture une fois accepté.")
                    Spacer()
                } else {
                    List(selection: Binding(get: { selectedId.isEmpty ? nil : selectedId }, set: { selectedId = $0 ?? "" })) {
                        ForEach(items) { q in QuoteRow(quote: q).tag(q.id) }
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(width: 320)
            .background(Color.primary.opacity(0.025))

            Divider()

            if let q = store.quotes.first(where: { $0.id == selectedId }) {
                QuoteEditor(quote: q) { inv in
                    selectedInvoiceId = inv.id
                    sidebar = SidebarItem.invoices.rawValue
                }
                .id(q.id)
            } else {
                EmptyState(icon: "doc.text.magnifyingglass", title: "Sélectionne ou crée un devis")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Devis")
        .onAppear { if Demo.active, selectedId.isEmpty { selectedId = items.first?.id ?? "" } } // scripts/screenshots.sh
        .toolbar {
            Menu {
                ForEach(store.clients) { c in
                    Button(c.name) { create(for: c) }
                }
            } label: { Label("Nouveau devis", systemImage: "plus") }
                .disabled(store.clients.isEmpty)
                .help(store.clients.isEmpty ? "Crée d'abord un client (Configuration › Clients)" : "Nouveau devis pour un client")
        }
    }

    private func create(for c: Client) {
        guard var q = try? store.buildQuote(clientId: c.id) else { return }
        q.lines = [InvoiceLine(description: "", quantity: 1, unit: "h", unitPrice: store.rate(for: c))]
        store.upsertQuote(q)
        selectedId = q.id
    }

    private var summary: some View {
        let pending = store.quotes.filter { $0.status == .sent }
        let year = Calendar.app.component(.year, from: Date())
        let accepted = store.quotes.filter { $0.status == .accepted && Calendar.app.component(.year, from: $0.issueDate) == year }
        return HStack(spacing: 10) {
            mini("En attente de réponse", Billing.money(pending.reduce(0) { $0 + $1.subtotal }, "EUR") + " HT", pending.contains(where: \.expired) ? .orange : .blue)
            mini("Accepté \(year)", Billing.money(accepted.reduce(0) { $0 + $1.subtotal }, "EUR") + " HT", .green)
        }
    }

    private func mini(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.callout, design: .rounded).weight(.semibold)).foregroundStyle(tint)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.08)))
    }
}

struct QuoteRow: View {
    @EnvironmentObject var store: Store
    let quote: Quote

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(quote.number).font(.body.weight(.semibold).monospacedDigit())
                Spacer()
                Text(Billing.money(quote.total, quote.currency)).font(.callout.weight(.semibold).monospacedDigit())
            }
            if !quote.title.isEmpty { Text(quote.title).font(.callout).lineLimit(1) }
            HStack(spacing: 6) {
                Text(store.client(quote.clientId)?.name ?? "Client supprimé").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Pill(text: quote.expired ? "Expiré" : quote.status.label, color: quote.expired ? .orange : quote.status.color, systemImage: quote.status.icon)
            }
            Text("\(Fmt.date(quote.issueDate)) · valable jusqu'au \(Fmt.date(quote.validUntil))").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}

struct QuoteEditor: View {
    @EnvironmentObject var store: Store
    @State private var q: Quote
    @State private var mode = 0  // 0 édition, 1 aperçu
    @State private var confirmDelete = false
    let onInvoice: (Invoice) -> Void

    init(quote: Quote, onInvoice: @escaping (Invoice) -> Void) {
        _q = State(initialValue: quote)
        self.onInvoice = onInvoice
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Devis \(q.number)").font(.title2.weight(.bold))
                    Text(store.client(q.clientId)?.name ?? "").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $q.status) {
                    ForEach(QuoteStatus.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                }
                .labelsHidden().fixedSize()
                Picker("", selection: $mode) { Text("Édition").tag(0); Text("Aperçu").tag(1) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button { exportPDF() } label: { Label("PDF", systemImage: "arrow.down.doc") }
                    .buttonStyle(.borderedProminent)
                Menu {
                    if let inv = store.invoice(q.invoiceId) {
                        Button("Voir la facture \(inv.number)") { onInvoice(inv) }
                    } else {
                        Button("Transformer en facture") { toInvoice() }.disabled(q.lines.isEmpty)
                    }
                    Divider()
                    Button("Supprimer le devis", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            Divider()

            if mode == 1 {
                ScrollView([.vertical, .horizontal]) {
                    VStack(spacing: 20) {
                        let pages = InvoiceDocument.paginate(q.asInvoice)
                        ForEach(Array(pages.enumerated()), id: \.offset) { i, slice in
                            InvoiceDocument(quote: q, client: store.client(q.clientId), rows: slice, pageIndex: i, pageCount: pages.count)
                                .environment(\.colorScheme, .light)
                                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                        }
                    }
                    .padding(30)
                    .frame(maxWidth: .infinity)
                }
                .background(Color.primary.opacity(0.05))
            } else {
                editForm
            }
        }
        .onChange(of: q) { _, new in store.upsertQuote(new) }
        // changes made elsewhere (API, conversion to an invoice)
        .onChange(of: store.quotes.first { $0.id == q.id }) { _, stored in if let stored, stored != q { q = stored } }
        .confirmationDialog("Supprimer le devis \(q.number) ?", isPresented: $confirmDelete) {
            Button("Supprimer", role: .destructive) { store.deleteQuote(q.id) }
        }
    }

    private var editForm: some View {
        Form {
            Section("Informations") {
                TextField("Objet", text: $q.title, prompt: Text("Ex. refonte de l'espace client"))
                Picker("Client", selection: $q.clientId) {
                    ForEach(store.clients) { Text($0.name).tag($0.id) }
                }
                TextField("Numéro", text: $q.number)
                DatePicker("Date du devis", selection: $q.issueDate, displayedComponents: .date)
                DatePicker("Valable jusqu'au", selection: $q.validUntil, displayedComponents: .date)
                Picker("TVA", selection: $q.vatMode) {
                    ForEach(VatMode.allCases) { Text($0.label).tag($0) }
                }
                if q.vatMode.appliesVAT {
                    TextField("Taux de TVA (%)", value: Binding(get: { q.vatRate * 100 }, set: { q.vatRate = $0 / 100 }), format: .number)
                }
                Picker("Devise", selection: $q.currency) { ForEach(["EUR", "CAD", "USD", "CHF", "GBP"], id: \.self) { Text($0).tag($0) } }
            }
            let lots = q.lines.lots
            let rate = store.client(q.clientId).map(store.rate(for:)) ?? Billing.defaultRate
            ForEach(Array(lots.enumerated()), id: \.offset) { i, lot in
                Section {
                    if !lot.title.isEmpty || lots.count > 1 {
                        HStack(spacing: 10) {
                            Image(systemName: "square.stack.3d.up").foregroundStyle(.secondary)
                            TextField("Nom du lot", text: lotTitle(i), prompt: Text("Hors lot")).font(.headline).labelsHidden()
                            Text(Billing.money(lot.subtotal, q.currency)).monospacedDigit().foregroundStyle(.secondary)
                            Menu {
                                Button("Monter") { moveLot(i, by: -1) }.disabled(i == 0)
                                Button("Descendre") { moveLot(i, by: 1) }.disabled(i == lots.count - 1)
                                Divider()
                                Button("Supprimer le lot et ses lignes", role: .destructive) { setLots(lots.enumerated().filter { $0.offset != i }.map(\.element)) }
                            } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }
                    InvoiceLineRows(lines: lotLines(i), currency: q.currency, rate: rate, lot: lot.title.isEmpty ? nil : lot.title)
                } header: {
                    if i == 0 { Text(q.hours > 0 ? "Lots et lignes (\(Billing.number(q.hours)) h)" : "Lots et lignes") }
                }
            }
            Section {
                if lots.isEmpty {
                    Button { q.lines.append(InvoiceLine(description: "", quantity: 1, unit: "h", unitPrice: rate)) } label: { Label("Ajouter une ligne", systemImage: "plus") }
                }
                Button {
                    let name = newLotName(lots)
                    q.lines.append(InvoiceLine(description: "", quantity: 1, unit: "h", unitPrice: rate, lot: name))
                } label: { Label("Ajouter un lot", systemImage: "square.stack.3d.up") }
            } footer: {
                Text("Unité libre : h, j, forfait… Un lot regroupe des lignes sous un titre, avec son sous-total.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Totaux") {
                LabeledContent("Total HT", value: Billing.money(q.subtotal, q.currency))
                if q.vatMode.appliesVAT { LabeledContent("TVA", value: Billing.money(q.vat, q.currency)) }
                LabeledContent(q.vatMode.appliesVAT ? "Total TTC" : "Total") {
                    Text(Billing.money(q.total, q.currency)).font(.headline)
                }
                if let m = q.vatMode.mention { Text(m).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Note sur le devis") {
                TextField("Ex. conditions, délais, acompte…", text: $q.notes, axis: .vertical).lineLimit(2...6)
            }
            if let inv = store.invoice(q.invoiceId) {
                Section("Facture") {
                    Button { onInvoice(inv) } label: { Label("Facture \(inv.number) · \(inv.status.label)", systemImage: "doc.text") }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Lots (stored on the lines: `InvoiceLine.lot`)

    private func setLots(_ lots: [LineLot]) {
        q.lines = lots.flatMap { lot in lot.lines.map { var l = $0; l.lot = lot.title.isEmpty ? nil : lot.title; return l } }
    }

    private func lotLines(_ i: Int) -> Binding<[InvoiceLine]> {
        Binding(get: { let lots = q.lines.lots; return i < lots.count ? lots[i].lines : [] },
                set: { new in
                    var lots = q.lines.lots
                    guard i < lots.count else { return }
                    lots[i].lines = new
                    setLots(lots)
                })
    }

    private func lotTitle(_ i: Int) -> Binding<String> {
        Binding(get: { let lots = q.lines.lots; return i < lots.count ? lots[i].title : "" },
                set: { new in
                    var lots = q.lines.lots
                    // a name already used by another lot would merge the two while typing: ignore it
                    guard i < lots.count, !lots.enumerated().contains(where: { $0.offset != i && $0.element.title == new }) else { return }
                    lots[i].title = new
                    setLots(lots)
                })
    }

    private func moveLot(_ i: Int, by delta: Int) {
        var lots = q.lines.lots
        guard lots.indices.contains(i), lots.indices.contains(i + delta) else { return }
        lots.swapAt(i, i + delta)
        setLots(lots)
    }

    private func newLotName(_ lots: [LineLot]) -> String {
        var n = lots.filter { !$0.title.isEmpty }.count + 1
        while lots.contains(where: { $0.title == "Lot \(n)" }) { n += 1 }
        return "Lot \(n)"
    }

    private func toInvoice() {
        do {
            let inv = try store.invoice(from: q)
            store.showToast("Facture \(inv.number) créée en brouillon")
        } catch {
            store.showToast((error as? APIError)?.message ?? error.localizedDescription)
        }
    }

    private func exportPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = Billing.quotesFolder
        panel.nameFieldStringValue = "\(q.number) – \(store.client(q.clientId)?.name ?? "client").pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.exportQuotePDF(q, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            if q.status == .draft { q.status = .sent }
        } catch {
            store.showToast((error as? APIError)?.message ?? error.localizedDescription)
        }
    }
}
