import Foundation
import SwiftUI

enum TaskStatus: String, Codable, CaseIterable, Identifiable {
    case backlog, todo, in_progress, almost_done, done

    var id: String { rawValue }

    var label: String {
        switch self {
        case .backlog: "Backlog"
        case .todo: "À faire"
        case .in_progress: "En cours"
        case .almost_done: "Presque terminé"
        case .done: "Terminée"
        }
    }

    var icon: String {
        switch self {
        case .backlog: "tray.full"
        case .todo: "circle"
        case .in_progress: "circle.lefthalf.filled"
        case .almost_done: "circle.dotted.circle"
        case .done: "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .backlog: .gray
        case .todo: .blue
        case .in_progress: .orange
        case .almost_done: .purple
        case .done: .green
        }
    }

    /// Tolerant parsing for API input ("in-progress", "en cours", "doing"...).
    static func parse(_ raw: String) -> TaskStatus? {
        let s = raw.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch s {
        case "backlog": return .backlog
        case "todo", "to_do", "a_faire": return .todo
        case "in_progress", "inprogress", "doing", "en_cours", "wip": return .in_progress
        case "almost_done", "almostdone", "presque_termine", "presque_terminee", "review", "en_revue", "revue", "revue_en_cours": return .almost_done
        case "done", "terminee", "termine", "finished", "closed": return .done
        default: return nil
        }
    }
}

enum WorkContext: String, Codable, CaseIterable, Identifiable {
    case pro, perso
    var id: String { rawValue }
    var label: String { self == .pro ? "Pro" : "Perso" }
    var icon: String { self == .pro ? "briefcase.fill" : "house.fill" }
}

struct Project: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var color: String = Palette.next()
    var client: String? = nil
    var context: WorkContext = .pro
    var archived: Bool = false
    var clockifyId: String? = nil
    var labels: [String] = []
    /// Billing client (Clients view).
    var clientId: String? = nil
    /// Hourly rate of this project; nil = the client's rate.
    var rate: Double? = nil
}

struct TaskItem: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var notes: String = ""
    var projectId: String? = nil
    var status: TaskStatus = .backlog
    var context: WorkContext = .pro
    /// 0 = aucune, 1 = basse, 2 = moyenne, 3 = haute
    var priority: Int = 0
    /// Facettes (ex. "Refonte site", "Maintenance", "Perso")
    var labels: [String] = []
    var position: Double = Date().timeIntervalSince1970
    var jiraKey: String? = nil
    var url: String? = nil
    var dueDate: Date? = nil
    var estimateMinutes: Int? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var completedAt: Date? = nil
    var clockifyId: String? = nil
    /// Hourly rate of this task; nil = the project's rate, then the client's.
    var rate: Double? = nil
}

struct TimeEntry: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var description: String = ""
    var projectId: String? = nil
    var taskId: String? = nil
    var start: Date
    var end: Date? = nil
    var tags: [String] = []
    var billable: Bool = false
    var clockifyId: String? = nil
    /// Set once the entry is included in an invoice (prevents double billing).
    var invoiceId: String? = nil

    var isRunning: Bool { end == nil }
    var duration: TimeInterval { (end ?? Date()).timeIntervalSince(start) }

    static func newManual() -> TimeEntry {
        let cal = Calendar.app
        let now = Date()
        let end = cal.date(bySetting: .second, value: 0, of: now) ?? now
        return TimeEntry(start: end.addingTimeInterval(-3600), end: end)
    }
}

struct Note: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var body: String = ""
    var labels: [String] = []
    var taskId: String? = nil
    var pinned: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    /// Apple Notes identifier when the note is linked to Notes.app (content is then read-only here),
    /// or "gcal:<event>:<day>" for meeting preparations.
    var externalId: String? = nil

    var isAppleNote: Bool { externalId.map { !$0.hasPrefix("gcal:") } ?? false }
}

// MARK: - Invoicing

enum VatMode: String, Codable, CaseIterable, Identifiable {
    case standard, outsideEU, reverseChargeEU, franchise
    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: "TVA française"
        case .outsideEU: "Client hors UE (sans TVA)"
        case .reverseChargeEU: "Client UE (autoliquidation)"
        case .franchise: "Franchise en base"
        }
    }

    var appliesVAT: Bool { self == .standard }

    var mention: String? {
        switch self {
        case .standard: nil
        case .outsideEU: "TVA non applicable, art. 259-1 du CGI"
        case .reverseChargeEU: "Autoliquidation par le preneur, art. 283-2 du CGI"
        case .franchise: "TVA non applicable, art. 293 B du CGI"
        }
    }
}

struct Client: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var address: String = ""
    var email: String = ""
    var vatNumber: String = ""
    var siret: String = ""
    /// Hourly rate; 0 = default rate from settings.
    var rate: Double = 0
    var currency: String = "EUR"
    var vatMode: VatMode = .standard
    var notes: String = ""
}

enum InvoiceStatus: String, Codable, CaseIterable, Identifiable {
    case draft, sent, paid
    var id: String { rawValue }
    var label: String { switch self { case .draft: "Brouillon"; case .sent: "Émise"; case .paid: "Payée" } }
    var color: Color { switch self { case .draft: .gray; case .sent: .blue; case .paid: .green } }
    var icon: String { switch self { case .draft: "pencil.circle"; case .sent: "paperplane.fill"; case .paid: "checkmark.seal.fill" } }
}

struct InvoiceLine: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var description: String
    var quantity: Double
    var unit: String = "h"
    var unitPrice: Double
    /// Lot (section of a quote or invoice) the line belongs to; nil or empty = outside any lot.
    var lot: String? = nil
    var total: Double { (quantity * unitPrice * 100).rounded() / 100 }
    var lotName: String { lot ?? "" }
}

struct LineLot {
    var title: String
    var lines: [InvoiceLine]
    var subtotal: Double { lines.reduce(0) { $0 + $1.total } }
}

extension Array where Element == InvoiceLine {
    var hasLots: Bool { contains { !$0.lotName.isEmpty } }

    /// Lines grouped by lot, in order of first appearance (title "" = lines outside any lot).
    var lots: [LineLot] {
        var out: [LineLot] = []
        for l in self {
            if let i = out.firstIndex(where: { $0.title == l.lotName }) { out[i].lines.append(l) } else { out.append(LineLot(title: l.lotName, lines: [l])) }
        }
        return out
    }

    /// Same lines, each lot's lines next to each other.
    var groupedByLot: [InvoiceLine] { lots.flatMap(\.lines) }
}

struct Invoice: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var number: String
    var clientId: String
    var issueDate: Date = Date()
    var dueDate: Date = Calendar.app.date(byAdding: .day, value: 30, to: Date())!
    var periodStart: Date? = nil
    var periodEnd: Date? = nil
    var lines: [InvoiceLine] = []
    var vatRate: Double = 0.2
    var vatMode: VatMode = .standard
    var currency: String = "EUR"
    var status: InvoiceStatus = .draft
    var notes: String = ""
    var entryIds: [String] = []
    var createdAt: Date = Date()

    var subtotal: Double { lines.reduce(0) { $0 + $1.total } }
    var vat: Double { vatMode.appliesVAT ? (subtotal * vatRate * 100).rounded() / 100 : 0 }
    var total: Double { subtotal + vat }
    var hours: Double { lines.filter { $0.unit == "h" }.reduce(0) { $0 + $1.quantity } }
}

enum QuoteStatus: String, Codable, CaseIterable, Identifiable {
    case draft, sent, accepted, refused
    var id: String { rawValue }
    var label: String { switch self { case .draft: "Brouillon"; case .sent: "Envoyé"; case .accepted: "Accepté"; case .refused: "Refusé" } }
    var color: Color { switch self { case .draft: .gray; case .sent: .blue; case .accepted: .green; case .refused: .red } }
    var icon: String {
        switch self { case .draft: "pencil.circle"; case .sent: "paperplane.fill"; case .accepted: "checkmark.seal.fill"; case .refused: "xmark.circle.fill" }
    }
}

/// Quote (devis): free lines for a client, valid until a date; can be turned into a draft invoice.
struct Quote: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var number: String
    var clientId: String
    /// Subject of the quote, shown on the document.
    var title: String = ""
    var issueDate: Date = Date()
    var validUntil: Date = Calendar.app.date(byAdding: .day, value: 30, to: Date())!
    var lines: [InvoiceLine] = []
    var vatRate: Double = 0.2
    var vatMode: VatMode = .standard
    var currency: String = "EUR"
    var status: QuoteStatus = .draft
    var notes: String = ""
    /// Invoice created from this quote, if any.
    var invoiceId: String? = nil
    var createdAt: Date = Date()

    var subtotal: Double { lines.reduce(0) { $0 + $1.total } }
    var vat: Double { vatMode.appliesVAT ? (subtotal * vatRate * 100).rounded() / 100 : 0 }
    var total: Double { subtotal + vat }
    var hours: Double { lines.filter { $0.unit == "h" }.reduce(0) { $0 + $1.quantity } }
    var expired: Bool { status == .sent && validUntil < Calendar.app.startOfDay(for: Date()) }

    /// Same content as an invoice, to share the A4 layout (the due date carries the validity date).
    var asInvoice: Invoice {
        var inv = Invoice(number: number, clientId: clientId)
        inv.id = id
        inv.issueDate = issueDate
        inv.dueDate = validUntil
        inv.lines = lines
        inv.vatRate = vatRate
        inv.vatMode = vatMode
        inv.currency = currency
        inv.notes = notes
        return inv
    }
}

enum Facets {
    /// Transversal facet for tickets waiting on the client side.
    static var waiting: String {
        let v = (UserDefaults.standard.string(forKey: "waitingFacet") ?? "").trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? "⏳ En attente" : v
    }
}

/// Who the user is, as told to the local assistant (Réglages › Profil). Nothing personal lives in the code.
enum Profile {
    static var firstName: String? {
        let own = (UserDefaults.standard.string(forKey: "profile.name") ?? "").trimmingCharacters(in: .whitespaces)
        if !own.isEmpty { return own }
        let billing = UserDefaults.standard.string(forKey: "billing.name")?.components(separatedBy: " ").first ?? ""
        return billing.isEmpty ? nil : billing
    }
    /// Free text, e.g. "développeur freelance ; clients : A, B".
    static var about: String { (UserDefaults.standard.string(forKey: "profile.about") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    static var name: String { firstName ?? "l'utilisateur" }
    /// "Camille (développeuse freelance…)" or "l'utilisateur".
    static var who: String { about.isEmpty ? name : "\(name) (\(about))" }
}

enum ArtifactKind: String, Codable, CaseIterable, Identifiable {
    case artifact, document, design, code, link, file
    var id: String { rawValue }

    var label: String {
        switch self {
        case .artifact: "Artifact Claude"
        case .document: "Document"
        case .design: "Design"
        case .code: "Code"
        case .link: "Lien"
        case .file: "Fichier"
        }
    }

    var icon: String {
        switch self {
        case .artifact: "sparkles"
        case .document: "doc.text.fill"
        case .design: "paintpalette.fill"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .file: "doc.fill"
        }
    }

    var color: Color {
        switch self {
        case .artifact: Color(hex: "#D97757")
        case .document: .blue
        case .design: .pink
        case .code: .teal
        case .link: .indigo
        case .file: .gray
        }
    }
}

struct ArtifactItem: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var title: String
    var url: String
    var kind: ArtifactKind = .artifact
    var summary: String = ""
    var labels: [String] = []
    var taskId: String? = nil
    var createdAt: Date = Date()

    /// Turns whatever was typed, pasted or dropped into a storable link:
    /// `/chemin`, `~/chemin` and `file://…` become a clean `file://` URL, a bare domain gets `https://`.
    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 1, let q = s.first, q == s.last, q == "\"" || q == "'" { s = String(s.dropFirst().dropLast()) }
        if s.hasPrefix("/") || s.hasPrefix("~") {
            return URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL.absoluteString
        }
        if s.lowercased().hasPrefix("file:") {
            if let u = URL(string: s), u.isFileURL { return u.standardizedFileURL.absoluteString }
            let path = s.replacingOccurrences(of: "^file:(//(localhost)?)?", with: "", options: [.regularExpression, .caseInsensitive])
            return URL(fileURLWithPath: path.removingPercentEncoding ?? path).standardizedFileURL.absoluteString
        }
        if !s.isEmpty, !s.contains(":"), !s.contains(" "), s.contains(".") { return "https://" + s }
        return s
    }

    var resolvedURL: URL? { URL(string: Self.normalize(url)) }
    var isLocalFile: Bool { resolvedURL?.isFileURL ?? false }
    /// Local file that has been moved or deleted since it was added.
    var isMissing: Bool {
        guard let u = resolvedURL, u.isFileURL else { return false }
        return !FileManager.default.fileExists(atPath: u.path)
    }

    /// Short location shown under the title: host for a web link, `~/…` path for a file.
    var location: String {
        guard let u = resolvedURL else { return url }
        return u.isFileURL ? (u.path as NSString).abbreviatingWithTildeInPath : (u.host ?? url)
    }

    /// Title proposed when a link is added without one.
    static func suggestedTitle(for link: String) -> String {
        guard let u = URL(string: normalize(link)) else { return "" }
        guard u.isFileURL else { return u.host ?? "" }
        let name = u.lastPathComponent
        // index.html, README.md… say nothing: use the folder name instead.
        let generic = ["index", "readme", "main", "default"]
        if generic.contains(u.deletingPathExtension().lastPathComponent.lowercased()) {
            let parent = u.deletingLastPathComponent().lastPathComponent
            if !parent.isEmpty, parent != "/" { return "\(parent) · \(name)" }
        }
        return name
    }

    static func suggestedKind(for link: String) -> ArtifactKind {
        guard let u = URL(string: normalize(link)) else { return .link }
        if u.isFileURL { return .file }
        if u.host?.hasSuffix("claude.ai") == true { return .artifact }
        return .link
    }

    /// Local HTML pages are shown in the built-in reader rather than the browser.
    var opensInViewer: Bool {
        guard let u = resolvedURL, u.isFileURL else { return false }
        return ["html", "htm", "xhtml"].contains(u.pathExtension.lowercased())
    }
    /// The built-in reader can also show web pages, on demand.
    var canOpenInViewer: Bool {
        guard let u = resolvedURL else { return false }
        return opensInViewer || ["http", "https"].contains(u.scheme?.lowercased() ?? "")
    }

    @MainActor func open() {
        if opensInViewer, !isMissing, WindowOpener.openResource != nil { return openInViewer() }
        openExternally()
    }

    @MainActor func openInViewer() {
        guard let open = WindowOpener.openResource else { return openExternally() }
        open(id)
    }

    /// Default app: browser for links and HTML, Finder / the file's app otherwise.
    func openExternally() {
        guard let u = resolvedURL else { return }
        if u.isFileURL, isMissing { NSSound.beep(); return }
        NSWorkspace.shared.open(u)
    }

    func revealInFinder() {
        guard let u = resolvedURL, u.isFileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([u])
    }
}

enum Palette {
    static let colors = [
        "#4F7CFF", "#9B5CFF", "#FF5C8A", "#FF8A3D", "#F5B83D",
        "#2EC4A6", "#34B5E5", "#7A8CA3", "#E05CD6", "#5CC46B",
    ]
    static func next() -> String { colors.randomElement()! }
}
