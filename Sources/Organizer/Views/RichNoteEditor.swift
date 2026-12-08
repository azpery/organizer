import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Images

/// Images inserted in notes: stored in `<support>/note-images`, referenced in Markdown as `orgimg://note/<file>`.
enum NoteImages {
    static let scheme = "orgimg"

    static var dir: URL {
        let base = Demo.dir ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Organizer", isDirectory: true)
        return base.appendingPathComponent("note-images", isDirectory: true)
    }

    /// Saves image bytes and returns the Markdown URL.
    static func save(_ data: Data, ext: String) -> String? {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let clean = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        let name = UUID().uuidString.lowercased() + "." + (clean.isEmpty ? "png" : clean)
        do { try data.write(to: dir.appendingPathComponent(name)) } catch { return nil }
        return "\(scheme)://note/\(name)"
    }

    /// Local file for an `orgimg://` URL.
    static func file(for url: URL) -> URL? {
        guard url.scheme == scheme else { return nil }
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        return dir.appendingPathComponent(name)
    }

    static func mime(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}

final class NoteImageSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let file = NoteImages.file(for: url), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: NoteImages.mime(url), expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

// MARK: - Controller

struct RichEditorState: Equatable {
    var bold = false, italic = false, underline = false, strike = false, code = false
    var block = "p"
    var list = ""
    var table = false
    /// href of the link under the caret, and whether some text is selected.
    var link = ""
    var linkText = ""
    var selection = false
}

/// Bridges the SwiftUI toolbar and the contenteditable page; the note stays Markdown.
@MainActor
final class RichEditorController: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    @Published var state = RichEditorState()
    /// ⌘K or the toolbar button: show the link popover.
    @Published var linkPrompt = false
    @Published var showShortcuts = false
    var onChange: (String) -> Void = { _ in }
    private(set) var webView: WKWebView?

    func makeWebView(markdown: String) -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(NoteImageSchemeHandler(), forURLScheme: NoteImages.scheme)
        config.userContentController.add(WeakMessageHandler(self), name: "ed")
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = self
        wv.allowsMagnification = false
        wv.loadHTMLString(RichEditorPage.html(markdown: markdown), baseURL: nil)
        webView = wv
        return wv
    }

    /// Runs an editor command (see `ed.cmd` in the page).
    func run(_ name: String, _ arg: String? = nil) {
        guard let webView else { return }
        webView.window?.makeFirstResponder(webView)
        let a = arg.map { RichEditorPage.json($0) } ?? "null"
        webView.evaluateJavaScript("ed.cmd(\(RichEditorPage.json(name)), \(a))")
    }

    /// Creates, edits or (empty url) removes the link at the selection.
    func setLink(url: String, text: String) {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty, !u.contains(":"), !u.hasPrefix("#"), !u.hasPrefix("/") {
            u = u.contains("@") && !u.contains("/") ? "mailto:" + u : "https://" + u
        }
        let obj = ["url": u, "text": text.trimmingCharacters(in: .whitespacesAndNewlines)]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        run("link", String(decoding: data, as: UTF8.self))
    }

    func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let data = try? Data(contentsOf: url), let src = NoteImages.save(data, ext: url.pathExtension) {
                run("image", src)
            }
        }
    }

    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "change":
            if let md = body["md"] as? String { onChange(md) }
        case "state":
            var s = RichEditorState()
            s.bold = body["bold"] as? Bool ?? false
            s.italic = body["italic"] as? Bool ?? false
            s.underline = body["underline"] as? Bool ?? false
            s.strike = body["strike"] as? Bool ?? false
            s.code = body["code"] as? Bool ?? false
            s.block = body["block"] as? String ?? "p"
            s.list = body["list"] as? String ?? ""
            s.table = body["table"] as? Bool ?? false
            s.link = body["link"] as? String ?? ""
            s.linkText = body["linkText"] as? String ?? ""
            s.selection = body["selection"] as? Bool ?? false
            if s != state { state = s }
        case "image":
            // Pasted or dropped image as a data URL.
            guard let dataURL = body["data"] as? String, let comma = dataURL.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else { return }
            let header = dataURL[..<comma]
            let ext = header.range(of: "image/").map { String(header[$0.upperBound...].prefix { $0.isLetter }) } ?? "png"
            if let src = NoteImages.save(data, ext: ext == "jpeg" ? "jpg" : ext) { run("image", src) }
        case "linkPrompt":
            linkPrompt = true
        case "pickImage":
            pickImage()
        case "help":
            showShortcuts = true
        case "open":
            if let s = body["url"] as? String, let url = URL(string: s), ["http", "https", "mailto"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
            }
        default: break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Only the initial page load; links open in the browser (⌘-clic), dropped files never navigate.
        if action.navigationType == .other, action.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            if action.navigationType == .linkActivated, let url = action.request.url, url.scheme?.hasPrefix("http") == true {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(uc, didReceive: message)
    }
}

// MARK: - Views

/// WYSIWYG note editor: formatting, lists, checklists, tables, images. Reads and writes Markdown.
struct RichNoteEditor: View {
    @Binding var markdown: String
    @StateObject private var ctl = RichEditorController()

    var body: some View {
        VStack(spacing: 0) {
            RichEditorToolbar(ctl: ctl)
                .padding(.horizontal, 24).padding(.vertical, 8)
            Divider().padding(.horizontal, 28)
            RichEditorWebView(ctl: ctl, initial: markdown) { markdown = $0 }
        }
    }
}

private struct RichEditorWebView: NSViewRepresentable {
    let ctl: RichEditorController
    let initial: String
    let onChange: (String) -> Void

    func makeNSView(context: Context) -> WKWebView {
        ctl.onChange = onChange
        return ctl.makeWebView(markdown: initial)
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        ctl.onChange = onChange
    }
}

private struct LinkPopover: View {
    let ctl: RichEditorController
    @State var url: String
    @State var text: String
    let askText: Bool
    let editing: Bool
    @FocusState private var focused: Bool

    init(ctl: RichEditorController, url: String, text: String, askText: Bool) {
        self.ctl = ctl
        _url = State(initialValue: url)
        _text = State(initialValue: text)
        self.askText = askText
        editing = !url.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editing ? "Modifier le lien" : "Ajouter un lien").font(.headline)
            if askText || editing {
                TextField("Texte affiché", text: $text).textFieldStyle(.roundedBorder)
            }
            TextField("https://…", text: $url)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(apply)
            HStack {
                if editing {
                    Button("Retirer le lien", role: .destructive) { close(); ctl.setLink(url: "", text: "") }
                    if let u = URL(string: url), u.scheme != nil {
                        Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.right.square") }
                            .help("Ouvrir")
                    }
                }
                Spacer()
                Button("Annuler") { close() }.keyboardShortcut(.cancelAction)
                Button(editing ? "Modifier" : "Ajouter", action: apply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { focused = true }
    }

    private func close() { ctl.linkPrompt = false }

    private func apply() {
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        close()
        ctl.setLink(url: url, text: text)
    }
}

private struct ShortcutsHelp: View {
    private let groups: [(String, [(String, String)])] = [
        ("Texte", [("Gras", "⌘B"), ("Italique", "⌘I"), ("Souligné", "⌘U"), ("Barré", "⇧⌘X"), ("Code", "⌘E"), ("Lien", "⌘K")]),
        ("Paragraphe", [("Texte", "⌥⌘0"), ("Titre 1 · 2 · 3", "⌥⌘1 · 2 · 3"), ("Citation", "⌥⌘4"), ("Bloc de code", "⌥⌘5")]),
        ("Listes", [("Puces", "⇧⌘8"), ("Numérotée", "⇧⌘7"), ("Tâches", "⇧⌘9"), ("Cocher / décocher", "⌘↩"), ("Indenter · désindenter", "⇥ · ⇧⇥")]),
        ("Insérer", [("Image", "⌥⌘I"), ("Tableau", "⌥⌘T"), ("Séparateur", "⌥⌘H"), ("Cellule suivante", "⇥")]),
        ("En début de ligne", [("Liste", "- espace"), ("Numérotée", "1. espace"), ("Tâche", "[] espace"), ("Titre", "# espace"), ("Citation", "> espace"), ("Code", "``` espace")]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Raccourcis clavier").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 4) {
                ForEach(groups, id: \.0) { g in
                    GridRow {
                        Text(g.0).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
                        Color.clear.frame(height: 1)
                    }
                    ForEach(g.1, id: \.0) { item in
                        GridRow {
                            Text(item.0)
                            Text(item.1).font(.system(.body, design: .rounded)).foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                        }
                    }
                }
            }
            Text("⌘-clic sur un lien pour l’ouvrir.").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 320)
    }
}

private struct RichEditorToolbar: View {
    @ObservedObject var ctl: RichEditorController

    private var s: RichEditorState { ctl.state }

    private var blockLabel: String {
        switch s.block {
        case "h1": "Titre 1"
        case "h2": "Titre 2"
        case "h3": "Titre 3"
        case "blockquote": "Citation"
        case "pre": "Code"
        default: "Texte"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                Button("Texte  ⌥⌘0") { ctl.run("block", "p") }
                Button("Titre 1  ⌥⌘1") { ctl.run("block", "h1") }
                Button("Titre 2  ⌥⌘2") { ctl.run("block", "h2") }
                Button("Titre 3  ⌥⌘3") { ctl.run("block", "h3") }
                Divider()
                Button("Citation  ⌥⌘4") { ctl.run("block", "blockquote") }
                Button("Bloc de code  ⌥⌘5") { ctl.run("block", "pre") }
            } label: {
                Text(blockLabel).frame(width: 64, alignment: .leading)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Style de paragraphe")

            sep
            tool("bold", "Gras (⌘B)", s.bold) { ctl.run("bold") }
            tool("italic", "Italique (⌘I)", s.italic) { ctl.run("italic") }
            tool("underline", "Souligné (⌘U)", s.underline) { ctl.run("underline") }
            tool("strikethrough", "Barré (⇧⌘X)", s.strike) { ctl.run("strike") }
            tool("chevron.left.forwardslash.chevron.right", "Code (⌘E)", s.code) { ctl.run("code") }
            sep
            tool("list.bullet", "Liste à puces (⇧⌘8)", s.list == "ul") { ctl.run("ul") }
            tool("list.number", "Liste numérotée (⇧⌘7)", s.list == "ol") { ctl.run("ol") }
            tool("checklist", "Liste de tâches (⇧⌘9) · cocher : ⌘↩", s.list == "todo") { ctl.run("todo") }
            tool("decrease.indent", "Désindenter (⇧⇥)", false) { ctl.run("outdent") }.disabled(s.list.isEmpty)
            tool("increase.indent", "Indenter (⇥)", false) { ctl.run("indent") }.disabled(s.list.isEmpty)
            sep
            tool("photo", "Insérer une image (⌥⌘I) — ou colle / glisse-la", false) { ctl.pickImage() }
            tool("tablecells", "Insérer un tableau (⌥⌘T)", false) { ctl.run("table") }
            tool("link", "Lien (⌘K)", !s.link.isEmpty) { ctl.linkPrompt = true }
                .popover(isPresented: $ctl.linkPrompt, arrowEdge: .bottom) {
                    LinkPopover(ctl: ctl, url: s.link, text: s.linkText, askText: !s.selection && s.link.isEmpty)
                }
            tool("minus", "Séparateur (⌥⌘H)", false) { ctl.run("hr") }

            if s.table {
                sep
                Menu {
                    Button("Ligne au-dessus") { ctl.run("rowBefore") }
                    Button("Ligne en dessous") { ctl.run("rowAfter") }
                    Button("Colonne à gauche") { ctl.run("colBefore") }
                    Button("Colonne à droite") { ctl.run("colAfter") }
                    Divider()
                    Button("Supprimer la ligne") { ctl.run("delRow") }
                    Button("Supprimer la colonne") { ctl.run("delCol") }
                    Button("Supprimer le tableau", role: .destructive) { ctl.run("delTable") }
                } label: {
                    Label("Tableau", systemImage: "tablecells.badge.ellipsis")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Spacer(minLength: 0)
            tool("keyboard", "Raccourcis clavier (⌘/)", false) { ctl.showShortcuts = true }
                .popover(isPresented: $ctl.showShortcuts, arrowEdge: .bottom) { ShortcutsHelp() }
        }
        .font(.system(size: 13))
    }

    private var sep: some View {
        Divider().frame(height: 16).padding(.horizontal, 6)
    }

    private func tool(_ icon: String, _ help: String, _ active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(active ? Color.accentColor.opacity(0.18) : .clear))
                .foregroundStyle(active ? Color.accentColor : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
    }
}

// MARK: - Page

enum RichEditorPage {
    static func json(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        let arr = String(decoding: data, as: UTF8.self)
        return String(arr.dropFirst().dropLast()).replacingOccurrences(of: "</", with: "<\\/")
    }

    static func html(markdown: String) -> String {
        template.replacingOccurrences(of: "__INITIAL__", with: json(markdown))
    }

    private static let template = #"""
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
:root { color-scheme: light dark; --fg: #1d1d1f; --muted: #86868b; --line: rgba(0,0,0,.12); --soft: rgba(0,0,0,.045); --accent: #0a84ff; }
@media (prefers-color-scheme: dark) { :root { --fg: #f2f2f7; --muted: #98989d; --line: rgba(255,255,255,.14); --soft: rgba(255,255,255,.06); } }
html, body { margin: 0; background: transparent; }
body { font: 14px/1.6 -apple-system, system-ui, sans-serif; color: var(--fg); }
#ed { outline: none; padding: 16px 28px 80px; min-height: calc(100vh - 100px); word-wrap: break-word; }
#ed.empty::before { content: "Écris ici… (- liste, [] tâche, # titre, > citation)"; color: var(--muted); position: absolute; pointer-events: none; }
p { margin: 0 0 6px; }
h1 { font-size: 22px; margin: 18px 0 8px; line-height: 1.25; }
h2 { font-size: 18px; margin: 14px 0 6px; line-height: 1.3; }
h3 { font-size: 15px; margin: 12px 0 4px; }
h1:first-child, h2:first-child, h3:first-child { margin-top: 0; }
ul, ol { margin: 0 0 6px; padding-left: 24px; }
li { margin: 2px 0; }
ul ul { list-style-type: circle; }
ul.todo { list-style: none; padding-left: 26px; }
ul.todo > li { position: relative; }
ul.todo > li::before { content: ""; position: absolute; left: -24px; top: 4px; width: 14px; height: 14px; border: 1.5px solid var(--muted); border-radius: 4px; box-sizing: border-box; cursor: pointer; }
ul.todo > li[data-checked="true"] { color: var(--muted); text-decoration: line-through; }
ul.todo > li[data-checked="true"]::before { background: #34c759; border-color: #34c759; }
ul.todo > li[data-checked="true"]::after { content: ""; position: absolute; left: -19.5px; top: 6px; width: 4px; height: 7px; border: solid #fff; border-width: 0 2px 2px 0; transform: rotate(45deg); pointer-events: none; }
ul.todo > li[data-checked="true"] ul, ul.todo > li[data-checked="true"] ol { color: var(--fg); text-decoration: none; }
blockquote { margin: 6px 0; padding: 8px 12px; border-left: 3px solid var(--accent); background: rgba(10,132,255,.08); border-radius: 0 8px 8px 0; }
blockquote p:last-child { margin-bottom: 0; }
pre { font: 12.5px/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--soft); padding: 10px 12px; border-radius: 8px; white-space: pre-wrap; margin: 6px 0; }
code { font: 12.5px ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--soft); padding: 1px 4px; border-radius: 4px; }
pre code { background: none; padding: 0; }
a { color: var(--accent); text-decoration: underline; text-underline-offset: 2px; }
hr { border: none; border-top: 1px solid var(--line); margin: 14px 0; }
img { max-width: 100%; border-radius: 8px; vertical-align: bottom; }
img:hover { box-shadow: 0 0 0 2px rgba(10,132,255,.35); }
table { border-collapse: collapse; margin: 8px 0; min-width: 50%; }
th, td { border: 1px solid var(--line); padding: 5px 9px; text-align: left; vertical-align: top; min-width: 60px; }
th { background: var(--soft); font-weight: 600; }
</style></head>
<body><div id="ed" contenteditable="true" spellcheck="true"></div>
<script>
const E = document.getElementById('ed');
const post = (type, o = {}) => window.webkit.messageHandlers.ed.postMessage(Object.assign({ type }, o));
document.execCommand('defaultParagraphSeparator', false, 'p');

// ---------- Markdown → HTML ----------
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
function inlineMd(s) {
  const stash = [];
  const put = h => '\u0001' + (stash.push(h) - 1) + '\u0001';
  s = s.replace(/`([^`]+)`/g, (m, c) => put('<code>' + esc(c) + '</code>'));
  s = s.replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g, (m, a, u) => put('<img alt="' + esc(a) + '" src="' + esc(u) + '">'));
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (m, t, u) => put('<a href="' + esc(u) + '">' + inlineMd(t) + '</a>'));
  s = s.replace(/<(\/?)u>/g, (m, c) => put('<' + c + 'u>'));
  s = s.replace(/<br\s*\/?>/g, () => put('<br>'));
  s = esc(s);
  s = s.replace(/\*\*(.+?)\*\*/g, '<b>$1</b>').replace(/__(.+?)__/g, '<b>$1</b>');
  s = s.replace(/~~(.+?)~~/g, '<s>$1</s>');
  s = s.replace(/(^|[^*\w])\*(?!\s)(.+?)\*(?!\w)/g, '$1<i>$2</i>').replace(/(^|[^\w])_(?!\s)(.+?)_(?!\w)/g, '$1<i>$2</i>');
  return s.replace(/\u0001(\d+)\u0001/g, (m, i) => stash[+i]);
}
const listRe = /^(\s*)([-*+•]|\d+[.)])\s+(\[[ xX]\](?:\s+|$))?(.*)$/;
function buildList(items, start, level) {
  let html = '', i = start;
  while (i < items.length && items[i].level >= level) {
    if (items[i].level > level) items[i].level = level;
    const type = items[i].type, tag = type === 'ol' ? 'ol' : 'ul';
    html += '<' + tag + (type === 'todo' ? ' class="todo"' : '') + '>';
    while (i < items.length && items[i].level === level && items[i].type === type) {
      const cur = items[i++];
      let li = inlineMd(cur.text) || '<br>';
      if (i < items.length && items[i].level > level) { const r = buildList(items, i, level + 1); li += r.html; i = r.i; }
      html += type === 'todo' ? '<li data-checked="' + cur.checked + '">' + li + '</li>' : '<li>' + li + '</li>';
    }
    html += '</' + tag + '>';
  }
  return { html, i };
}
const splitCells = r => r.replace(/^\|/, '').replace(/(?<!\\)\|$/, '').split(/(?<!\\)\|/).map(c => c.trim().replace(/\\\|/g, '|'));
function tableHtml(rows) {
  const data = rows.map(splitCells).filter(cs => !cs.every(c => /^:?-{2,}:?$/.test(c)));
  if (!data.length) return '';
  const n = Math.max(...data.map(r => r.length));
  let h = '<table>';
  data.forEach((r, ri) => {
    h += '<tr>';
    for (let k = 0; k < n; k++) { const t = ri === 0 ? 'th' : 'td'; h += '<' + t + '>' + (inlineMd(r[k] || '') || '<br>') + '</' + t + '>'; }
    h += '</tr>';
  });
  return h + '</table>';
}
function mdToHtml(md) {
  const lines = md.replace(/\r/g, '').split('\n'), out = [];
  let i = 0, m;
  while (i < lines.length) {
    const raw = lines[i], line = raw.trim();
    if (line.startsWith('```')) {
      const code = []; i++;
      while (i < lines.length && !lines[i].trim().startsWith('```')) code.push(lines[i++]);
      i++; out.push('<pre>' + (esc(code.join('\n')) || '<br>') + '</pre>'); continue;
    }
    if (line === '') { i++; continue; }
    if (/^(-{3,}|\*{3,}|_{3,})$/.test(line)) { out.push('<hr>'); i++; continue; }
    if ((m = line.match(/^(#{1,6})\s+(.*)$/))) { const l = Math.min(m[1].length, 3); out.push('<h' + l + '>' + (inlineMd(m[2]) || '<br>') + '</h' + l + '>'); i++; continue; }
    if (line.startsWith('>')) {
      const q = [];
      while (i < lines.length && lines[i].trim().startsWith('>')) q.push(lines[i++].trim().replace(/^>\s?/, ''));
      out.push('<blockquote>' + (mdToHtml(q.join('\n')) || '<p><br></p>') + '</blockquote>'); continue;
    }
    if (line.startsWith('|')) {
      const rows = [];
      while (i < lines.length && lines[i].trim().startsWith('|')) rows.push(lines[i++].trim());
      out.push(tableHtml(rows)); continue;
    }
    if (listRe.test(raw)) {
      const items = [];
      while (i < lines.length && (m = lines[i].match(listRe))) {
        items.push({ level: Math.floor(m[1].replace(/\t/g, '  ').length / 2), type: m[3] ? 'todo' : /\d/.test(m[2]) ? 'ol' : 'ul', checked: !!(m[3] && /x/i.test(m[3])), text: m[4] });
        i++;
      }
      out.push(buildList(items, 0, 0).html); continue;
    }
    out.push('<p>' + inlineMd(line) + '</p>'); i++;
  }
  return out.join('');
}

// ---------- HTML → Markdown ----------
const INLINE = new Set(['B', 'STRONG', 'I', 'EM', 'S', 'STRIKE', 'DEL', 'U', 'CODE', 'A', 'IMG', 'SPAN', 'FONT', 'BR', 'SUB', 'SUP', 'MARK', 'SMALL']);
const BLOCKSEL = 'p,div,ul,ol,h1,h2,h3,h4,h5,h6,table,pre,blockquote,hr';
function wrap(mk, inner, close = mk) {
  const m = inner.match(/^(\s*)([\s\S]*?)(\s*)$/);
  return m[2] ? m[1] + mk + m[2] + close + m[3] : inner;
}
function inl(node, ctx) {
  let s = '';
  node.childNodes.forEach(n => {
    if (n.nodeType === 3) { s += n.nodeValue.replace(/ /g, ' ').replace(/\n/g, ' '); return; }
    if (n.nodeType !== 1) return;
    const t = n.tagName;
    if (t === 'UL' || t === 'OL') return;
    const inner = () => inl(n, ctx);
    switch (t) {
      case 'B': case 'STRONG': s += wrap('**', inner()); break;
      case 'I': case 'EM': s += wrap('*', inner()); break;
      case 'S': case 'STRIKE': case 'DEL': s += wrap('~~', inner()); break;
      case 'U': s += wrap('<u>', inner(), '</u>'); break;
      case 'CODE': s += n.textContent ? '`' + n.textContent.replace(/ /g, ' ') + '`' : ''; break;
      case 'A': { const h = n.getAttribute('href') || '', x = inner(), m = x.match(/^(\s*)([\s\S]*?)(\s*)$/); s += h && m[2] ? m[1] + '[' + m[2] + '](' + h + ')' + m[3] : x; break; }
      case 'IMG': s += '![' + (n.getAttribute('alt') || '') + '](' + (n.getAttribute('src') || '') + ')'; break;
      case 'BR': s += ctx === 'p' ? '\n' : ' '; break;
      default: {
        let x = inner();
        const st = n.style || {};
        if (/bold|[6-9]00/.test(st.fontWeight || '')) x = wrap('**', x);
        if (st.fontStyle === 'italic') x = wrap('*', x);
        const deco = (st.textDecoration || '') + ' ' + (st.textDecorationLine || '');
        if (/line-through/.test(deco)) x = wrap('~~', x);
        if (/underline/.test(deco)) x = wrap('<u>', x, '</u>');
        s += INLINE.has(t) ? x : (ctx === 'p' ? '\n' : ' ') + x;
      }
    }
  });
  return s;
}
function list(el, depth) {
  const lines = [], todo = el.classList.contains('todo'), ol = el.tagName === 'OL';
  let k = 1;
  el.childNodes.forEach(c => {
    if (c.nodeType !== 1) return;
    if (c.tagName === 'UL' || c.tagName === 'OL') { lines.push(...list(c, depth + 1)); return; }
    if (c.tagName !== 'LI') return;
    const mk = todo ? '- [' + (c.dataset.checked === 'true' ? 'x' : ' ') + '] ' : ol ? (k++) + '. ' : '- ';
    lines.push('  '.repeat(depth) + mk + inl(c, 'cell').trim());
    c.querySelectorAll(':scope > ul, :scope > ol').forEach(sub => lines.push(...list(sub, depth + 1)));
  });
  return lines;
}
function table(t) {
  const rows = [...t.rows].map(r => [...r.cells].map(c => inl(c, 'cell').trim().replace(/\|/g, '\\|')));
  if (!rows.length) return '';
  const n = Math.max(...rows.map(r => r.length));
  rows.forEach(r => { while (r.length < n) r.push(''); });
  const line = r => '| ' + r.join(' | ') + ' |';
  return [line(rows[0]), '|' + ' --- |'.repeat(n), ...rows.slice(1).map(line)].join('\n');
}
function block(n) {
  const t = n.tagName;
  if (/^H[1-6]$/.test(t)) { const x = inl(n, 'cell').trim(); return x ? '#'.repeat(Math.min(+t[1], 3)) + ' ' + x : ''; }
  switch (t) {
    case 'UL': case 'OL': return list(n, 0).join('\n');
    case 'BLOCKQUOTE': return blocks(n).split('\n').map(l => l ? '> ' + l : '>').join('\n');
    case 'PRE': return '```\n' + n.textContent.replace(/ /g, ' ').replace(/\n$/, '') + '\n```';
    case 'TABLE': return table(n);
    case 'HR': return '---';
    default:
      if (n.querySelector(BLOCKSEL)) return blocks(n);
      return inl(n, 'p').split('\n').map(l => l.trim()).filter(l => l).join('\n');
  }
}
function blocks(root) {
  const out = [];
  let buf = null;
  const flush = () => { if (buf !== null) { const x = buf.trim(); if (x) out.push(x); buf = null; } };
  root.childNodes.forEach(n => {
    if (n.nodeType === 3 || (n.nodeType === 1 && INLINE.has(n.tagName))) {
      const tmp = document.createElement('span'); tmp.appendChild(n.cloneNode(true));
      buf = (buf || '') + inl(tmp, 'p'); return;
    }
    if (n.nodeType !== 1) return;
    flush();
    const md = block(n);
    if (md) out.push(md);
  });
  flush();
  return out.join('\n\n');
}
const htmlToMd = () => blocks(E);

// ---------- Editing ----------
let last = '', saved = null, lastState = '';
/// WebKit sometimes puts lists/tables inside a <p>: lift them out.
function normalize() {
  const bad = [...E.querySelectorAll('p')].filter(p => p.querySelector(':scope > ul, :scope > ol, :scope > table, :scope > pre, :scope > blockquote, :scope > h1, :scope > h2, :scope > h3, :scope > p, :scope > div'));
  if (!bad.length) return;
  const sel = getSelection(), r = sel.rangeCount ? sel.getRangeAt(0) : null;
  const pos = r && [r.startContainer, r.startOffset, r.endContainer, r.endOffset];
  bad.forEach(p => {
    const kids = [...p.childNodes].filter(k => k.nodeName !== 'BR' && !(k.nodeType === 3 && !k.nodeValue.trim()));
    p.replaceWith(...kids);
  });
  if (pos && E.contains(pos[0]) && E.contains(pos[2])) {
    try { const nr = document.createRange(); nr.setStart(pos[0], pos[1]); nr.setEnd(pos[2], pos[3]); sel.removeAllRanges(); sel.addRange(nr); } catch (e) {}
  }
}
function changed() {
  normalize();
  E.classList.toggle('empty', !E.textContent.trim() && !E.querySelector('img,table,hr,li'));
  const md = htmlToMd();
  if (md !== last) { last = md; post('change', { md }); }
}
function caretEl() {
  const sel = getSelection();
  if (!sel.rangeCount || !E.contains(sel.anchorNode)) return null;
  const n = sel.anchorNode;
  return n.nodeType === 1 ? n : n.parentElement;
}
function state() {
  const el = caretEl(); if (!el) return;
  const blk = el.closest('h1,h2,h3,blockquote,pre'), li = el.closest('li'), lst = li && li.parentElement;
  const st = {
    bold: document.queryCommandState('bold'), italic: document.queryCommandState('italic'),
    underline: document.queryCommandState('underline'), strike: document.queryCommandState('strikeThrough'),
    code: !!el.closest('code'), block: blk ? blk.tagName.toLowerCase() : 'p',
    list: lst ? (lst.classList.contains('todo') ? 'todo' : lst.tagName.toLowerCase()) : '',
    table: !!el.closest('td,th'),
    link: el.closest('a') ? (el.closest('a').getAttribute('href') || '') : '',
    linkText: el.closest('a') ? el.closest('a').textContent : '',
    selection: !getSelection().isCollapsed
  };
  const key = JSON.stringify(st);
  if (key !== lastState) { lastState = key; post('state', st); }
}
function restore() {
  const sel = getSelection();
  const r = sel.rangeCount && E.contains(sel.anchorNode) ? sel.getRangeAt(0).cloneRange() : saved;
  E.focus();
  if (r) { sel.removeAllRanges(); sel.addRange(r); }
}
function caretInto(el, atEnd) {
  const r = document.createRange(); r.selectNodeContents(el); r.collapse(!atEnd);
  const sel = getSelection(); sel.removeAllRanges(); sel.addRange(r);
}
function currentList() { const el = caretEl(); const li = el && el.closest('li'); return li ? li.parentElement : null; }
function makeTodo(ul) {
  if (!ul || ul.tagName !== 'UL') return;
  ul.classList.add('todo');
  [...ul.children].forEach(li => { if (li.tagName === 'LI' && !li.dataset.checked) li.dataset.checked = 'false'; });
}
function toggleCode() {
  const el = caretEl(); if (!el) return;
  const c = el.closest('code');
  if (c) { c.replaceWith(document.createTextNode(c.textContent)); return; }
  const text = getSelection().toString();
  if (text) document.execCommand('insertHTML', false, '<code>' + esc(text) + '</code>&#8203;');
}
function cellCtx() {
  const el = caretEl(); const cell = el && el.closest('td,th');
  if (!cell) return null;
  const row = cell.parentElement, tbl = cell.closest('table');
  return { cell, row, tbl, ci: cell.cellIndex, ri: row.rowIndex };
}
function newCell(tag) { const c = document.createElement(tag); c.innerHTML = '<br>'; return c; }
function tableCmd(name) {
  const c = cellCtx(); if (!c) return;
  const { row, tbl, ci, ri } = c;
  if (name === 'rowBefore' || name === 'rowAfter') {
    const tr = document.createElement('tr');
    for (let k = 0; k < row.cells.length; k++) tr.appendChild(newCell(ri === 0 && name === 'rowBefore' ? 'th' : 'td'));
    if (name === 'rowBefore' && ri === 0) { [...row.cells].forEach(x => { const d = newCell('td'); d.innerHTML = x.innerHTML; x.replaceWith(d); }); }
    name === 'rowAfter' ? row.after(tr) : row.before(tr);
    caretInto(tr.cells[Math.min(ci, tr.cells.length - 1)]);
  } else if (name === 'colBefore' || name === 'colAfter') {
    [...tbl.rows].forEach((r, i) => {
      const ref = r.cells[Math.min(ci, r.cells.length - 1)], x = newCell(i === 0 ? 'th' : 'td');
      name === 'colAfter' ? ref.after(x) : ref.before(x);
    });
    caretInto(row.cells[name === 'colAfter' ? ci + 1 : ci]);
  } else if (name === 'delRow') {
    if (tbl.rows.length <= 1) return tableCmd('delTable');
    const next = tbl.rows[ri + 1] || tbl.rows[ri - 1];
    if (ri === 0) [...next.cells].forEach(x => { const h = newCell('th'); h.innerHTML = x.innerHTML; x.replaceWith(h); });
    row.remove(); caretInto(next.cells[Math.min(ci, next.cells.length - 1)]);
  } else if (name === 'delCol') {
    if (row.cells.length <= 1) return tableCmd('delTable');
    [...tbl.rows].forEach(r => { if (r.cells[ci]) r.cells[ci].remove(); });
    caretInto(row.cells[Math.max(0, ci - 1)]);
  } else if (name === 'delTable') {
    const p = document.createElement('p'); p.innerHTML = '<br>';
    tbl.replaceWith(p); caretInto(p);
  }
}
function insertImage(src) {
  const el = caretEl();
  const blk = el && el.closest('p,h1,h2,h3,li,td,th,blockquote');
  const html = '<img src="' + esc(src) + '">';
  if (blk && blk.tagName === 'P' && !blk.textContent.trim() && !blk.querySelector('img')) {
    blk.innerHTML = html;
    const p = document.createElement('p'); p.innerHTML = '<br>'; blk.after(p); caretInto(p);
  } else {
    document.execCommand('insertHTML', false, html);
  }
}

window.ed = {
  cmd(name, arg) {
    restore();
    switch (name) {
      case 'bold': case 'italic': case 'underline': document.execCommand(name); break;
      case 'strike': document.execCommand('strikeThrough'); break;
      case 'code': toggleCode(); break;
      case 'block': {
        const el = caretEl(); const cur = el && el.closest('h1,h2,h3,blockquote,pre');
        const same = cur && cur.tagName.toLowerCase() === arg;
        document.execCommand('formatBlock', false, same || arg === 'p' ? 'p' : arg);
        break;
      }
      case 'ul': {
        const l = currentList();
        if (l && l.classList.contains('todo')) { l.classList.remove('todo'); [...l.children].forEach(li => li.removeAttribute('data-checked')); }
        else document.execCommand('insertUnorderedList');
        break;
      }
      case 'ol': document.execCommand('insertOrderedList'); break;
      case 'todo': {
        const l = currentList();
        if (l && l.classList.contains('todo')) document.execCommand('insertUnorderedList');
        else if (l && l.tagName === 'UL') makeTodo(l);
        else { document.execCommand('insertUnorderedList'); makeTodo(currentList()); }
        break;
      }
      case 'indent': document.execCommand('indent'); fixNested(); break;
      case 'outdent': document.execCommand('outdent'); break;
      case 'hr': document.execCommand('insertHorizontalRule'); break;
      case 'table': {
        let h = '<table><tr><th><br></th><th><br></th><th><br></th></tr>';
        for (let r = 0; r < 2; r++) h += '<tr><td><br></td><td><br></td><td><br></td></tr>';
        document.execCommand('insertHTML', false, h.replace('<table>', '<table id="new-table">') + '</table><p><br></p>');
        const t = document.getElementById('new-table');
        if (t) { t.removeAttribute('id'); caretInto(t.rows[0].cells[0]); }
        break;
      }
      case 'image': insertImage(arg); break;
      case 'check': {
        const el = caretEl(), li = el && el.closest('ul.todo > li');
        if (li) li.dataset.checked = li.dataset.checked === 'true' ? 'false' : 'true';
        else { const l = currentList(); if (!l) { document.execCommand('insertUnorderedList'); makeTodo(currentList()); } else if (l.tagName === 'UL') makeTodo(l); }
        break;
      }
      case 'link': {
        const o = JSON.parse(arg), sel = getSelection(), el = caretEl(), a = el && el.closest('a');
        if (!o.url) { if (a) a.replaceWith(...a.childNodes); else document.execCommand('unlink'); break; }
        if (a) {
          a.setAttribute('href', o.url);
          if (o.text && o.text !== a.textContent) a.textContent = o.text;
        } else if (!sel.isCollapsed) {
          document.execCommand('createLink', false, o.url);
        } else {
          document.execCommand('insertHTML', false, '<a href="' + esc(o.url) + '">' + esc(o.text || o.url) + '</a>&nbsp;');
        }
        break;
      }
      default: tableCmd(name);
    }
    changed(); state();
  }
};
/// A list nested by `indent` inherits the todo style of its parent.
function fixNested() {
  E.querySelectorAll('ul.todo ul:not(.todo)').forEach(u => { if (u.parentElement.closest('ul').classList.contains('todo')) makeTodo(u); });
}

const SHORTCUTS = [
  [/^[-*]$/, 'ul'], [/^1[.)]$/, 'ol'], [/^\[ ?\]$/, 'todo'], [/^\[x\]$/i, 'todoDone'],
  [/^#$/, 'h1'], [/^##$/, 'h2'], [/^###$/, 'h3'], [/^>$/, 'blockquote'], [/^```$/, 'pre']
];
E.addEventListener('beforeinput', e => {
  if (e.inputType !== 'insertText' || e.data !== ' ') return;
  const el = caretEl(); const p = el && el.closest('p,li');
  if (!p || (p.tagName === 'LI' && p.closest('ul.todo'))) return;
  const txt = p.textContent.replace(/ /g, ' ');
  const sel = getSelection(); const r = sel.getRangeAt(0).cloneRange(); r.setStart(p, 0);
  if (r.toString().replace(/ /g, ' ') !== txt) return; // caret must be at the end of the trigger
  const hit = SHORTCUTS.find(([re]) => re.test(txt.trim()));
  if (!hit || txt !== txt.trim() || (p.tagName === 'LI' && hit[1] !== 'todo' && hit[1] !== 'todoDone')) return;
  e.preventDefault();
  p.innerHTML = '<br>'; caretInto(p);
  const k = hit[1];
  if (k === 'todo' || k === 'todoDone') {
    if (p.tagName === 'LI' && p.parentElement.tagName === 'UL') makeTodo(p.parentElement);
    else { document.execCommand('insertUnorderedList'); makeTodo(currentList()); }
    const li = caretEl() && caretEl().closest('li'); if (li && k === 'todoDone') li.dataset.checked = 'true';
  } else if (k === 'ul') document.execCommand('insertUnorderedList');
  else if (k === 'ol') document.execCommand('insertOrderedList');
  else document.execCommand('formatBlock', false, k);
  changed(); state();
});
E.addEventListener('input', e => {
  if (e.inputType === 'insertParagraph') {
    const el = caretEl(); const li = el && el.closest('ul.todo > li');
    if (li && !li.textContent.trim()) li.dataset.checked = 'false';
  }
  changed();
});
E.addEventListener('keydown', e => {
  if (e.metaKey && !e.ctrlKey) {
    // Letters follow the layout (e.key); digits use the physical key (e.code) so ⇧/⌥ work on AZERTY too.
    const letter = e.altKey ? (e.code.startsWith('Key') ? e.code.slice(3).toLowerCase() : '') : e.key.toLowerCase();
    const digit = e.code.startsWith('Digit') ? e.code.slice(5) : (e.code.startsWith('Numpad') ? e.code.slice(6) : '');
    const mods = (e.shiftKey ? 'S' : '') + (e.altKey ? 'A' : '');
    const run = (name, arg) => { e.preventDefault(); if (name === 'linkPrompt' || name === 'pickImage' || name === 'help') post(name); else ed.cmd(name, arg); };
    const keys = {
      '': { b: ['bold'], i: ['italic'], u: ['underline'], e: ['code'], k: ['linkPrompt'] },
      'S': { x: ['strike'] },
      'A': { t: ['table'], i: ['pickImage'], h: ['hr'] }
    };
    const digits = {
      'S': { 7: ['ol'], 8: ['ul'], 9: ['todo'] },
      'A': { 0: ['block', 'p'], 1: ['block', 'h1'], 2: ['block', 'h2'], 3: ['block', 'h3'], 4: ['block', 'blockquote'], 5: ['block', 'pre'] }
    };
    const hit = (digit && digits[mods] && digits[mods][digit]) || (letter && keys[mods] && keys[mods][letter]);
    if (hit) { run(hit[0], hit[1]); return; }
    if (!mods && e.key === 'Enter') { e.preventDefault(); ed.cmd('check'); return; }
    if (!mods && e.key === '/') { run('help'); return; }
  }
  if (e.key === 'Tab') {
    e.preventDefault();
    const c = cellCtx();
    if (c) {
      const cells = [...c.tbl.querySelectorAll('th,td')], i = cells.indexOf(c.cell) + (e.shiftKey ? -1 : 1);
      if (i >= cells.length) { tableCmd('rowAfter'); caretInto(c.tbl.rows[c.tbl.rows.length - 1].cells[0]); changed(); }
      else if (i >= 0) caretInto(cells[i], true);
      return;
    }
    if (currentList()) ed.cmd(e.shiftKey ? 'outdent' : 'indent');
  }
});
E.addEventListener('mousedown', e => {
  const li = e.target.closest && e.target.closest('ul.todo > li');
  if (li && e.clientX < li.getBoundingClientRect().left) {
    e.preventDefault();
    li.dataset.checked = li.dataset.checked === 'true' ? 'false' : 'true';
    changed();
  }
});
E.addEventListener('click', e => {
  const a = e.target.closest && e.target.closest('a');
  if (a && e.metaKey) { e.preventDefault(); post('open', { url: a.href }); }
});
function sendImages(files) {
  let any = false;
  [...files].forEach(f => {
    if (!f.type.startsWith('image/')) return;
    any = true;
    const rd = new FileReader(); rd.onload = () => post('image', { data: rd.result }); rd.readAsDataURL(f);
  });
  return any;
}
E.addEventListener('paste', e => {
  const dt = e.clipboardData; if (!dt) return;
  if (dt.files && dt.files.length && sendImages(dt.files)) { e.preventDefault(); return; }
  const html = dt.getData('text/html'), text = dt.getData('text/plain');
  if (caretEl() && caretEl().closest('pre')) { e.preventDefault(); document.execCommand('insertText', false, text); return; }
  e.preventDefault();
  if (html) {
    const tmp = document.createElement('div'); tmp.innerHTML = html;
    tmp.querySelectorAll('script,style,meta,link').forEach(x => x.remove());
    document.execCommand('insertHTML', false, mdToHtml(blocks(tmp)));
  } else if (text.includes('\n')) {
    document.execCommand('insertHTML', false, mdToHtml(text));
  } else {
    document.execCommand('insertText', false, text);
  }
  changed();
});
document.addEventListener('dragover', e => e.preventDefault());
document.addEventListener('drop', e => {
  if (e.dataTransfer && e.dataTransfer.files.length) {
    e.preventDefault();
    if (document.caretRangeFromPoint) { const r = document.caretRangeFromPoint(e.clientX, e.clientY); if (r) { const s = getSelection(); s.removeAllRanges(); s.addRange(r); } }
    sendImages(e.dataTransfer.files);
  }
});
document.addEventListener('selectionchange', () => {
  const sel = getSelection();
  if (sel.rangeCount && E.contains(sel.anchorNode)) saved = sel.getRangeAt(0).cloneRange();
  state();
});
document.addEventListener('click', e => { if (e.target === document.body || e.target === document.documentElement) { E.focus(); caretInto(E.lastElementChild || E, true); } });

E.innerHTML = mdToHtml(__INITIAL__) || '<p><br></p>';
if (!E.lastElementChild || ['TABLE', 'UL', 'OL', 'PRE', 'BLOCKQUOTE', 'HR'].includes(E.lastElementChild.tagName)) E.insertAdjacentHTML('beforeend', '<p><br></p>');
last = htmlToMd();
E.classList.toggle('empty', !E.textContent.trim() && !E.querySelector('img,table,hr,li'));
</script></body></html>
"""#
}
