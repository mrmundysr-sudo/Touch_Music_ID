import Foundation

/// Preserves DASH structure, resolves inherited BaseURL elements, and maps segment URLs/templates through the header bridge.
enum DASHBridge {
    final class Node {
        let name: String; let attributes: [String: String]
        var children: [Part] = []
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
        var text: String { children.compactMap { if case .text(let value) = $0 { return value }; return nil }.joined() }
        var localName: String { name.components(separatedBy: ":").last ?? name }
    }
    enum Part { case node(Node), text(String) }
    private final class Reader: NSObject, XMLParserDelegate {
        var root: Node?, stack: [Node] = [], count = 0
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes attrs: [String: String]) {
            count += 1
            guard count <= 100000, stack.count < 100 else { parser.abortParsing(); return }
            let node = Node(name, attrs)
            if let parent = stack.last { parent.children.append(.node(node)) } else { root = node }
            stack.append(node)
        }
        func parser(_ parser: XMLParser, foundCharacters value: String) { stack.last?.children.append(.text(value)) }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { stack.last?.children.append(.text(String(decoding: CDATABlock, as: UTF8.self))) }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { _ = stack.popLast() }
    }
    static func rewrite(_ xml: String, base: URL, map: (String, URL) -> String?) throws -> String {
        guard xml.utf8.count <= 5 * 1024 * 1024 else { throw AppError.message("DASH manifest exceeds 5 MB.") }
        let reader = Reader(), parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = reader; parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = reader.root, root.localName == "MPD" else { throw AppError.message("The DASH manifest is invalid.") }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + render(root, inherited: base, templates: [], map: map)
    }
    private static func escape(_ text: String) -> String { text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
    private static func render(_ node: Node, inherited: URL, templates: [Node], map: (String, URL) -> String?) -> String {
        let bases = node.children.compactMap { part -> Node? in if case .node(let child) = part, child.localName == "BaseURL" { return child }; return nil }
        let effective = bases.first.flatMap { URL(string: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: inherited)?.absoluteURL } ?? inherited
        let localTemplates = node.children.compactMap { part -> Node? in
            if case .node(let child) = part, ["SegmentTemplate", "SegmentList", "SegmentBase"].contains(child.localName) { return child }; return nil
        }
        let inheritedTemplates = localTemplates.isEmpty ? templates : localTemplates
        let urls: Set<String> = ["media", "initialization", "sourceURL", "index", "xlink:href"]
        var attributes = node.attributes
        for (key, value) in attributes where urls.contains(key) { if let rewritten = map(value, effective) { attributes[key] = rewritten } }
        var out = "<" + node.name + attributes.keys.sorted().map { " \($0)=\"\(escape(attributes[$0] ?? ""))\"" }.joined() + ">"
        var emittedBase = false
        for part in node.children {
            switch part {
            case .text(let text): out += escape(text)
            case .node(let child):
                if child.localName == "BaseURL" {
                    // Multiple BaseURL elements are alternatives; select one deterministic route.
                    if !emittedBase { out += "<\(child.name)>\(escape(map(effective.absoluteString, inherited) ?? effective.absoluteString))</\(child.name)>"; emittedBase = true }
                } else { out += render(child, inherited: effective, templates: inheritedTemplates, map: map) }
            }
        }
        if node.localName == "Representation", !bases.isEmpty, localTemplates.isEmpty {
            // An inherited relative template is evaluated against this representation's own BaseURL.
            for template in templates { out += render(template, inherited: effective, templates: [], map: map) }
        }
        return out + "</" + node.name + ">"
    }
}
