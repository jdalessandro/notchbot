import Foundation

/// Where a session sits in a family of spawned sessions (task cards, swarms, side questions). Hooks don't say which
/// session started another; Claude Desktop's session records do.
public struct SessionLineage: Sendable, Equatable {
    /// Shared by a root session and everything spawned from it, directly or not.
    public var group: String
    /// The root session's title.
    public var title: String
    public var isRoot: Bool

    public init(group: String, title: String, isRoot: Bool) {
        self.group = group; self.title = title; self.isRoot = isRoot
    }

    /// The fields of one Claude Desktop session record that lineage needs. The format is Claude's own and undocumented,
    /// so anything missing or reshaped just leaves a session ungrouped.
    public struct Record: Sendable, Equatable {
        public var id: String
        /// The `session_id`s hooks have reported for it: the current one, then earlier ones (after a clear or resume).
        public var cliIds: [String]
        public var title: String?
        public var parentId: String?

        public init(id: String, cliIds: [String], title: String?, parentId: String?) {
            self.id = id; self.cliIds = cliIds; self.title = title; self.parentId = parentId
        }

        public static func parse(_ data: Data) -> Record? {
            // Not `JSONValue`: these records run to hundreds of kilobytes.
            guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let id = o["sessionId"] as? String,
                let cli = o["cliSessionId"] as? String, !cli.isEmpty
            else { return nil }
            return Record(
                id: id, cliIds: [cli] + (o["priorCliSessionIds"] as? [String] ?? []), title: o["title"] as? String,
                parentId: (o["spawnedFrom"] as? [String: Any])?["sessionId"] as? String)
        }
    }

    /// Lineage by `session_id`, for the sessions that belong to a family. A session that neither was spawned nor has
    /// spawned anything has none, and neither does one whose parent's record is gone.
    public static func resolve(_ records: [Record]) -> [String: SessionLineage] {
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func root(of r: Record) -> Record {
            var current = r
            var seen: Set<String> = [r.id]
            while let p = current.parentId.flatMap({ byId[$0] }), seen.insert(p.id).inserted { current = p }
            return current
        }
        let roots = records.map { ($0, root(of: $0)) }
        let parents = Set(roots.filter { $0.0.id != $0.1.id }.map { $0.1.id })
        var out: [String: SessionLineage] = [:]
        for (r, top) in roots where parents.contains(top.id) {
            guard let title = top.title, !title.isEmpty else { continue }
            let lineage = SessionLineage(group: top.id, title: title, isRoot: r.id == top.id)
            for cli in r.cliIds { out[cli] = lineage }
        }
        return out
    }
}
