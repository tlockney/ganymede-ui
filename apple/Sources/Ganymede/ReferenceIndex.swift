import Foundation
import Observation

/// `reference-index.json`, built beside `reference.html` (#1160): every page of
/// the bundled offline reference, and the headings a navigator can list.
///
/// The web build writes it from the same Markdown the page renders
/// (`scripts/reference-docs.ts`), so an entry's `anchor` is the `id` the page
/// gives its heading, and `?page=<id>#<anchor>` scrolls straight to it.
struct ReferenceIndex: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Identifiable, Sendable {
        /// The heading as the page renders it, without Markdown markup.
        let title: String
        /// The heading's `id`, and the `#fragment` that reaches it.
        let anchor: String
        /// 2 for a page's own sections, 3 for what sits under them.
        let level: Int?

        var id: String { anchor }

        /// Whether this heading is one of the page's sections, not a
        /// subsection: the navigator indents the ones that are not.
        var isSubsection: Bool { level == 3 }
    }

    struct Page: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        /// The bundled page that shows it, selected with `?page=<id>`.
        let file: String
        let entries: [Entry]
    }

    let version: Int
    let pages: [Page]

    /// The name the web build emits into `web/`, beside `reference.html`.
    static let fileName = "reference-index.json"

    /// Reads the index under `root` (the app's bundled `web/`). Nil when the
    /// build has none, or it is unreadable or from a newer schema: the
    /// navigator says the reference has no contents rather than guessing.
    static func load(in root: URL?) -> ReferenceIndex? {
        guard let root else { return nil }
        let file = root.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let index = try? JSONDecoder().decode(ReferenceIndex.self, from: data),
              index.version == 1
        else { return nil }
        return index
    }

    /// The pages that hold `query`, each with only its matching headings; a
    /// page whose own title matches keeps all of them. An empty query keeps
    /// every page, as the reference page itself lists them.
    func filtered(_ query: String) -> [Page] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return pages }
        return pages.compactMap { page in
            if Self.matches(page.title, query: trimmed) { return page }
            let entries = page.entries.filter {
                Self.matches($0.title, query: trimmed) || Self.matches($0.anchor, query: trimmed)
            }
            guard !entries.isEmpty else { return nil }
            return Page(id: page.id, title: page.title, file: page.file, entries: entries)
        }
    }

    /// Case- and accent-insensitive: "display" finds `display(obj)`, and
    /// "Obj" finds it too.
    static func matches(_ text: String, query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// The page and heading Help › API Reference shows (#1160): the navigator's
/// selection, which every reference window, sheet and screen follows.
@MainActor
@Observable
final class APIReferenceNavigator {
    static let shared = APIReferenceNavigator()

    /// The bundled reference's headings, or nil when the build has no index.
    let index: ReferenceIndex?

    /// The bundled page to show, at the heading the navigator last opened.
    private(set) var destination: URL = APIReferenceResources.pageURL

    init(index: ReferenceIndex? = APIReferenceResources.bundledRoot().flatMap(ReferenceIndex.load(in:))) {
        self.index = index
    }

    /// Points the reference at `page` and, when given, one of its headings.
    func open(page: ReferenceIndex.Page, anchor: ReferenceIndex.Entry? = nil) {
        destination = APIReferenceResources.pageURL(page: page.id, anchor: anchor?.anchor)
    }
}
