import Foundation
import MCP

let findDefaultLimit = 30
let findMaxLimit = 200

/// The elements of a read that match `text` (part of the text, any case) and `role` (prefix), at most `limit`
/// as dump lines (the `#id` ends each one), with how many matched in all. Without a text, every element that has
/// one and the role. At least one of the two is required.
func findLines(in elements: [EnrichedElementData], text: String?, role: String?, limit: Int) throws -> (
    lines: [String], total: Int
) {
    let text = text?.isEmpty == false ? text : nil
    let role = role?.isEmpty == false ? role : nil
    guard text != nil || role != nil else {
        throw MCPError.invalidParams("handsfree_find needs `text`, `role` or both")
    }
    let matches = rankElementMatches(elements, search: text ?? "", role: role)
    return (matches.prefix(max(0, limit)).map { formatElementLine($0, prefix: "") }, matches.count)
}

/// What the tool answers: the count, then the lines; a hint when nothing matched.
func findResponseText(lines: [String], total: Int) -> String {
    guard total > 0 else { return "found: 0 of 0\nnothing matches; try without role or with onlyVisible: false" }
    return (["found: \(lines.count) of \(total)"] + lines).joined(separator: "\n")
}

/// `handsfree_find`: a fresh read of the app, searched here, answered inline. No file, no screenshot, no guard.
func runFind(arguments: [String: Value]?) async throws -> String {
    let pid = try requirePid(try getPid(from: arguments), for: "find")
    let text = try getOptionalString(from: arguments, key: "text")
    let role = try getOptionalString(from: arguments, key: "role")
    let onlyVisible = try getOptionalBool(from: arguments, key: "onlyVisible") ?? true
    let limit = min(max(try getOptionalInt(from: arguments, key: "limit") ?? findDefaultLimit, 1), findMaxLimit)
    let elements = try await Task { @MainActor () throws -> [EnrichedElementData] in
        let read = try traverseApp(pid: pid)
        var windows = getAllWindowBoundsFromTraversal(read)
        if windows.isEmpty { windows = getAllWindowBoundsFromAPI(pid: pid) }
        let enriched = enrichResponseData(read, windowBounds: nil, allWindowBounds: windows).elements
        return onlyVisible ? enriched.filter { $0.in_viewport == true } : enriched
    }.value
    let found = try findLines(in: elements, text: text, role: role, limit: limit)
    return findResponseText(lines: found.lines, total: found.total)
}
