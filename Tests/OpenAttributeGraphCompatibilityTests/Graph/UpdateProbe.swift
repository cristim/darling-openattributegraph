//
//  DescribeProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements for the graph and stack descriptions, never for a pull request: prints "PROBE dNN <value>", asserts nothing.
//  To run it, commit it as Graph/UpdateProbe.swift on a probe/* branch: probe.sh runs each g_ test in its own process.
//  A missing last line ("end") means an abort or the alarm: that is a result.
//  Clean room: everything the framework says goes through clean(), which prints only dictionary keys, counts, types, DOT
//  keywords and our own names; any other word is printed as <length:shape>. stderr is closed in scene() for that reason.
//  Publish only the PROBE lines. The C signatures are in no public header, so they are guesses.

import Foundation
import Testing

private typealias Handle = UnsafeMutableRawPointer

private func probe(_ name: String, _ value: Any) {
    print("PROBE \(name) \(value)")
    fflush(stdout)
}

private func symbol<T>(_ name: String, _: T.Type) -> T {
    guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else {
        probe("missing", name)
        fatalError("missing symbol")
    }
    return unsafeBitCast(address, to: T.self)
}

private func handle(_ object: AnyObject) -> Handle { Unmanaged.passUnretained(object).toOpaque() }

// MARK: - Sanitizing

private let knownWords: Set<String> = [
    "digraph", "graph", "subgraph", "node", "edge", "label", "shape", "style", "color", "fillcolor", "fontcolor",
    "fontname", "fontsize", "penwidth", "peripheries", "rankdir", "box", "ellipse", "record", "dashed", "dotted", "bold",
    "solid", "filled", "rounded", "red", "blue", "green", "black", "gray", "grey", "white", "true", "false", "nil", "null",
    "Int", "Bool", "String", "Swift", "OpenAttributeGraphCompatibilityTests", "UpdateProbe", "more", "n",
    // Guesses to confirm: printed only where the output has the same word.
    "inputs", "changed", "ag", "json", "gzon", "External", "external", "value", "Wrote", "data", "to",
    "cyan", "pink", "gold", "lime", "teal", "plum",
]

private func wordShape(_ word: String) -> String {
    var classes = ""
    for c in word {
        let k: Character = c.isUppercase ? "A" : c.isLowercase ? "a" : c.isNumber ? "9" : "_"
        if classes.last != k { classes.append(k) }
    }
    return "<\(word.count):\(classes.prefix(12))>"
}

private func isOurs(_ word: String) -> Bool {
    if knownWords.contains(word) || word.hasPrefix("Probe") { return true }
    var digits = Substring(word)
    if digits.hasPrefix("_") { digits = digits.dropFirst() }
    return !digits.isEmpty && digits.count <= 7 && digits.allSatisfy { $0.isASCII && $0.isNumber }
}

private func clean(_ text: String) -> String {
    var out = ""
    var word = ""
    func flush() {
        if word.isEmpty { return }
        if !isOurs(word) {
            out += wordShape(word)
        } else if word.count > 40 {
            out += "\(word.prefix(12))(\(word.count))"
        } else {
            out += word
        }
        word = ""
    }
    for scalar in text.unicodeScalars {
        if scalar.isASCII && (scalar.properties.isAlphabetic || (scalar.value >= 48 && scalar.value <= 57) || scalar == "_") {
            word.unicodeScalars.append(scalar)
            continue
        }
        flush()
        if scalar == "\n" {
            out += "\\n"
        } else if scalar.value >= 32 && scalar.value < 127 {
            out.unicodeScalars.append(scalar)
        } else {
            out += "<u\(scalar.value)>"
        }
    }
    flush()
    return out
}

private func cleanKey(_ key: String) -> String {
    let plain = !key.isEmpty && key.count <= 32 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_" || $0 == "-") }
    return plain || isOurs(key) ? key : clean(key)
}

private func cleanLines(_ question: String, _ label: String, _ text: String, limit: Int = 80) {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    probe(question, "\(label) bytes=\(text.utf8.count) lines=\(lines.count)")
    for (index, line) in lines.prefix(limit).enumerated() {
        probe(question, "\(label)[\(index)] \(clean(String(line)).prefix(300))")
    }
}

private var walked = 0

/// Prints the structure of a property list or JSON object.
private func walk(_ question: String, _ path: String, _ value: Any, depth: Int = 0) {
    walked += 1
    if walked > 400 { return }
    if let dictionary = value as? NSDictionary {
        let keys = dictionary.allKeys.map { ($0 as? String) ?? "?" }.sorted()
        probe(question, "\(path) dict count=\(keys.count) keys=\(keys.map(cleanKey))")
        guard depth < 6 else { return }
        for key in keys {
            if let child = dictionary.object(forKey: key) { walk(question, "\(path).\(cleanKey(key))", child, depth: depth + 1) }
        }
    } else if let array = value as? NSArray {
        probe(question, "\(path) array count=\(array.count)")
        guard depth < 6 else { return }
        for (index, child) in array.prefix(12).enumerated() {
            walk(question, "\(path)[\(index)]", child, depth: depth + 1)
        }
    } else if let string = value as? NSString {
        let text = string as String
        probe(question, "\(path) string length=\(text.utf8.count) \"\(clean(String(text.prefix(200))))\"")
    } else if let number = value as? NSNumber {
        let type = String(cString: number.objCType)
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            probe(question, "\(path) bool \(number.boolValue)")
        } else if abs(number.doubleValue) < 10_000_000 {
            probe(question, "\(path) number(\(type)) \(number)")
        } else {
            probe(question, "\(path) number(\(type)) big")
        }
    } else {
        probe(question, "\(path) other \(clean(String(describing: type(of: value))))")
    }
}

// MARK: - Entry points

/// The value of an exported CFString constant.
private func constant(_ name: String) -> NSString {
    let variable = symbol(name, UnsafeMutableRawPointer.self)
    let string = variable.assumingMemoryBound(to: UnsafeRawPointer.self).pointee
    return Unmanaged<NSString>.fromOpaque(string).takeUnretainedValue()
}

private func options(_ format: String?, _ extra: [(String, Any)] = []) -> NSMutableDictionary {
    let result = NSMutableDictionary()
    if let format { result.setObject(format, forKey: constant("AGDescriptionFormat")) }
    for (key, value) in extra {
        // A key that starts with AG names an exported constant; anything else is literal.
        result.setObject(value, forKey: key.hasPrefix("AG") ? constant(key) : key as NSString)
    }
    return result
}

private func describe(_ graph: Handle?, _ options: NSDictionary?) -> AnyObject? {
    typealias F = @convention(c) (Handle?, UnsafeRawPointer?) -> UnsafeRawPointer?
    let dictionary = options.map { UnsafeRawPointer(Unmanaged.passUnretained($0).toOpaque()) }
    guard let result = symbol("AGGraphDescription", F.self)(graph, dictionary) else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(result).takeUnretainedValue()
}

private func show(_ question: String, _ label: String, _ graph: Handle?, _ options: NSDictionary?) {
    probe(question, "asking \(label)")
    guard let result = describe(graph, options) else {
        probe(question, "\(label) nil")
        return
    }
    walked = 0
    if let text = result as? NSString {
        cleanLines(question, label, text as String)
    } else {
        probe(question, "\(label) mutable=\(result is NSMutableDictionary)")
        walk(question, label, result)
    }
}

private func addInput(_ attribute: AnyAttribute, _ input: AnyAttribute) {
    typealias F = @convention(c) (UInt32, UInt32, UInt32, Int) -> Void
    symbol("AGGraphAddInput", F.self)(attribute.rawValue, input.rawValue, 0, 0)
}

extension Graph {
    @_silgen_name("$sSo10AGGraphRefa14AttributeGraphE16stackDescription9maxFramesSSSi_tFZ")
    static func probeStackDescription(maxFrames: Int) -> String

    @_silgen_name("$sSo10AGGraphRefa14AttributeGraphE10printStack9maxFramesySi_tFZ")
    static func probePrintStack(maxFrames: Int)

    @_silgen_name("$sSo10AGGraphRefa14AttributeGraphE19graphvizDescription13includeValuesSSSb_tF")
    func probeGraphviz(includeValues: Bool) -> String

    @_silgen_name("$sSo10AGGraphRefa14AttributeGraphE5print13includeValuesySb_tF")
    func probePrint(includeValues: Bool)

    @_silgen_name("$sSo10AGGraphRefa14AttributeGraphE11archiveJSON4nameySSSg_tF")
    func probeArchiveJSON(name: String?)
}

/// What `body` writes to stdout and stderr, which is printed cleaned.
private func captured(_ question: String, _ label: String, _ body: () -> Void) {
    fflush(stdout)
    guard let file = tmpfile() else { return probe(question, "no capture file") }
    let out = dup(1)
    let err = dup(2)
    dup2(fileno(file), 1)
    dup2(fileno(file), 2)
    body()
    fflush(stdout)
    fflush(stderr)
    dup2(out, 1)
    dup2(err, 2)
    close(out)
    close(err)
    rewind(file)
    var bytes = [UInt8](repeating: 0, count: 65536)
    let count = fread(&bytes, 1, bytes.count, file)
    fclose(file)
    cleanLines(question, label, String(decoding: bytes[0 ..< count], as: UTF8.self))
}

// MARK: - Rules and values

private var runs: [String: Int] = [:]

/// A stateful rule whose body is a closure; `n` counts its runs from 1.
private struct ProbeStep: StatefulRule {
    typealias Value = Int

    let label: String
    let body: (Int) -> Int

    mutating func updateValue() {
        let n = (runs[label] ?? 0) + 1
        runs[label] = n
        value = body(n)
    }
}

private func rule(_ label: String, _ body: @escaping (Int) -> Int) -> Attribute<Int> {
    Attribute(ProbeStep(label: label, body: body))
}

private struct ProbeSum: Rule {
    let left: Attribute<Int>
    let right: Attribute<Int>
    var value: Int { left.value + right.value }
}

private struct ProbePair {
    var first: Int
    var second: Int
}

private var descriptionCalls: [String] = []

private struct ProbeCustom: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        descriptionCalls.append("description current=\(AnyAttribute.current != nil)")
        return "ProbeDescription"
    }

    var debugDescription: String {
        descriptionCalls.append("debugDescription current=\(AnyAttribute.current != nil)")
        return "ProbeDebug"
    }
}

private struct ProbeDebugOnly: CustomDebugStringConvertible {
    var debugDescription: String { "ProbeDebugOnly" }
}

private struct ProbeReading: CustomStringConvertible {
    let other: Attribute<Int>
    var description: String {
        descriptionCalls.append("reading")
        return "ProbeRead\(other.value)"
    }
}

/// A graph and an applied subgraph, under an alarm.
private func scene(_ question: String, _ body: (Graph, Subgraph) -> Void) {
    alarm(30)
    freopen("/dev/null", "w", stderr)
    let graph = Graph()
    let subgraph = Subgraph(graph: graph)
    subgraph.apply { body(graph, subgraph) }
    withExtendedLifetime((graph, subgraph)) {}
    probe(question, "end")
}

private func ids(_ question: String, _ named: [(String, AnyAttribute)]) {
    probe(question, "ids " + named.map { "\($0.0)=\($0.1.rawValue)" }.joined(separator: " "))
}

/// input -> sum (evaluated) <- other, an unevaluated rule, an offset, an indirect, an explicit input.
private func mixed(_ question: String, _ body: (Graph) -> Void) {
    scene(question) { graph, _ in
        let input = Attribute(value: 1234)
        let other = Attribute(value: 4321)
        let sum = Attribute(ProbeSum(left: input, right: other))
        _ = sum.value
        let idle = rule("idle") { _ in input.value }
        let pair = Attribute(value: ProbePair(first: 11, second: 22))
        let offset = pair[keyPath: \ProbePair.second]
        let indirect = IndirectAttribute(source: input)
        let user = rule("user") { _ in offset.value + indirect.wrappedValue }
        addInput(user.identifier, other.identifier)
        _ = user.value
        ids(question, [
            ("input", input.identifier), ("other", other.identifier), ("sum", sum.identifier), ("idle", idle.identifier),
            ("pair", pair.identifier), ("offset", offset.identifier), ("indirect", indirect.identifier),
            ("user", user.identifier),
        ])
        body(graph)
        probe(question, "runs idle=\(runs["idle"] ?? 0) user=\(runs["user"] ?? 0)")
        input.value = 99
        probe(question, "after change of input")
        body(graph)
        probe(question, "runs idle=\(runs["idle"] ?? 0) user=\(runs["user"] ?? 0)")
        withExtendedLifetime((idle, indirect)) {}
    }
}

private func values(_ question: String, _ extra: [(String, Any)]) {
    scene(question) { graph, _ in
        let custom = Attribute(value: ProbeCustom())
        let debug = Attribute(value: ProbeDebugOnly())
        let long = Attribute(value: "Probe" + String(repeating: "x", count: 5000))
        let text = Attribute(value: "Probe \"quoted\"\nline \\ Probe\u{e9}")
        let number = Attribute(value: 4242)
        ids(question, [
            ("custom", custom.identifier), ("debug", debug.identifier), ("long", long.identifier),
            ("text", text.identifier), ("number", number.identifier),
        ])
        show(question, "dict", handle(graph), options("graph/dict", extra))
        show(question, "dot", handle(graph), options("graph/dot", extra))
        probe(question, "description calls \(descriptionCalls)")
    }
}

// MARK: - Stack frames

private protocol ProbeMarker {}

private func frames(_ question: String, _ label: String, _ indices: [Int] = [0, 1, 2]) {
    for index in indices {
        let name = "\(label) frame\(index)"
        let result = describe(nil, options("stack/frame", [("frame_index", index)]))
        guard let dictionary = result as? NSDictionary else {
            probe(question, "\(name) \(result == nil ? "nil" : "not a dictionary")")
            continue
        }
        walked = 0
        walk(question, name, dictionary)
        let selfType = (dictionary as? [String: Any])?["self-type"]
        if let selfType {
            let type = selfType as? Any.Type
            probe(question, "\(name) self-type isType=\(type != nil) marker=\(selfType is ProbeMarker.Type) " +
                "ours=\(type.map { "\($0)".hasPrefix("Probe") } ?? false) name=\(clean(type.map { "\($0)" } ?? ""))")
        }
    }
}

private struct ProbeFrame: StatefulRule, ProbeMarker {
    typealias Value = Int

    let question: String
    @Attribute var first: Int
    @Attribute var second: Int
    let readsSecond: Attribute<Bool>

    mutating func updateValue() {
        frames(question, "before reads", [0])
        var v = first
        frames(question, "after first", [0])
        if readsSecond.value { v += second }
        frames(question, "after all", [0, 1])
        value = v
    }
}

private struct ProbeOuter: Rule, ProbeMarker {
    let inner: Attribute<Int>
    var value: Int { inner.value }
}

extension ProbeSum: ProbeMarker {}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // d01: the key strings.
    @Test func g_d01_keys() {
        for name in ["AGDescriptionFormat", "AGDescriptionIncludeValues", "AGDescriptionMaxFrames",
                     "AGDescriptionTruncationLimit"] {
            probe("d01", "\(name)=\(cleanKey(constant(name) as String))")
        }
        probe("d01", "end")
    }

    // d02-d05: empty cases and which graphs are listed.
    @Test func g_d02_noGraphAtAll() {
        alarm(20)
        freopen("/dev/null", "w", stderr)
        show("d02", "dict nil", nil, options("graph/dict"))
        show("d02", "dict nil all", nil, options("graph/dict", [("all_graphs", true)]))
        probe("d02", "end")
    }
    @Test func g_d03_emptyGraph() {
        scene("d03") { graph, _ in
            show("d03", "dict graph", handle(graph), options("graph/dict"))
            show("d03", "dot graph", handle(graph), options("graph/dot"))
            show("d03", "dict nil", nil, options("graph/dict"))
        }
    }
    @Test func g_d04_severalGraphs() {
        scene("d04") { graph, _ in
            let a = Attribute(value: 1)
            let shared = Graph(shared: graph)
            let sharedSubgraph = Subgraph(graph: shared)
            let b = sharedSubgraph.apply { Attribute(value: 2) }
            let separate = Graph()
            let separateSubgraph = Subgraph(graph: separate)
            let c = separateSubgraph.apply { Attribute(value: 3) }
            let empty = Graph()
            ids("d04", [("a", a.identifier), ("shared", b.identifier), ("separate", c.identifier)])
            show("d04", "graph", handle(graph), options("graph/dict"))
            show("d04", "shared", handle(shared), options("graph/dict"))
            show("d04", "nil", nil, options("graph/dict"))
            show("d04", "nil all", nil, options("graph/dict", [("all_graphs", true)]))
            show("d04", "graph all", handle(graph), options("graph/dict", [("all_graphs", true)]))
            withExtendedLifetime((sharedSubgraph, separate, separateSubgraph, empty)) {}
        }
    }
    @Test func g_d05_nilGraphDot() {
        scene("d05") { _, _ in
            let a = Attribute(value: 1)
            show("d05", "dot nil", nil, options("graph/dot"))
            show("d05", "dot nil all", nil, options("graph/dot", [("all_graphs", true)]))
            withExtendedLifetime(a) {}
        }
    }

    // d06-d07: the layout of a graph with every kind of attribute, before and after a change.
    @Test func g_d06_dict() {
        mixed("d06") { graph in show("d06", "dict", handle(graph), options("graph/dict")) }
    }
    @Test func g_d07_dot() {
        mixed("d07") { graph in show("d07", "dot", handle(graph), options("graph/dot")) }
    }

    // d08-d11: values and truncation.
    @Test func g_d08_noValueOption() { values("d08", []) }
    @Test func g_d09_values() { values("d09", [("AGDescriptionIncludeValues", true)]) }
    @Test func g_d10_truncated() {
        values("d10", [("AGDescriptionIncludeValues", true), ("AGDescriptionTruncationLimit", 8)])
    }
    @Test func g_d11_truncatedZero() {
        values("d11", [("AGDescriptionIncludeValues", true), ("AGDescriptionTruncationLimit", 0)])
    }

    // d12-d15: wrong arguments, one abort per test.
    @Test func g_d12_unknownFormat() {
        scene("d12") { graph, _ in
            show("d12", "unknown", handle(graph), options("probe/unknown"))
            show("d12", "nil unknown", nil, options("probe/unknown"))
        }
    }
    @Test func g_d13_noFormat() {
        scene("d13") { graph, _ in
            show("d13", "empty", handle(graph), options(nil))
            show("d13", "number", handle(graph), options(nil, [("AGDescriptionFormat", 3)]))
        }
    }
    @Test func g_d14_nullOptions() {
        scene("d14") { graph, _ in show("d14", "null options", handle(graph), nil) }
    }
    @Test func g_d15_invalidatedGraph() {
        scene("d15") { graph, _ in
            _ = Attribute(value: 1)
            typealias F = @convention(c) (Handle) -> Void
            symbol("AGGraphInvalidate", F.self)(handle(graph))
            show("d15", "dict", handle(graph), options("graph/dict"))
            show("d15", "dot", handle(graph), options("graph/dot"))
        }
    }

    // d16-d18: destroyed attributes, and a description from inside a rule.
    @Test func g_d16_destroyed() {
        scene("d16") { graph, _ in
            let input = Attribute(value: 1)
            let child = Subgraph(graph: graph)
            let gone = child.apply { rule("gone") { _ in input.value } }
            _ = gone.value
            let survivor = rule("survivor") { _ in gone.value }
            _ = survivor.value
            ids("d16", [("input", input.identifier), ("gone", gone.identifier), ("survivor", survivor.identifier)])
            child.invalidate()
            show("d16", "dict", handle(graph), options("graph/dict"))
            show("d16", "dot", handle(graph), options("graph/dot"))
        }
    }
    @Test func g_d17_duringUpdate() {
        scene("d17") { graph, _ in
            let input = Attribute(value: 1)
            let a = rule("a") { n in
                let v = input.value
                show("d17", "dict run\(n)", handle(graph), options("graph/dict", [("AGDescriptionIncludeValues", true)]))
                return v
            }
            ids("d17", [("input", input.identifier), ("a", a.identifier)])
            probe("d17", "value=\(a.value)")
            input.value = 2
            probe("d17", "value=\(a.value) runs=\(runs["a"] ?? 0)")
        }
    }
    @Test func g_d18_valueThatReads() {
        scene("d18") { graph, _ in
            let other = Attribute(value: 1)
            let input = Attribute(value: ProbeReading(other: other))
            let a = rule("a") { n in
                show("d18", "dot run\(n)", handle(graph), options("graph/dot", [("AGDescriptionIncludeValues", true)]))
                return n
            }
            ids("d18", [("other", other.identifier), ("input", input.identifier), ("a", a.identifier)])
            probe("d18", "value=\(a.value)")
            other.value = 2
            probe("d18", "value=\(a.value) runs=\(runs["a"] ?? 0) calls=\(descriptionCalls)")
        }
    }

    // d19-d23: the archive.
    @Test func g_d19_archiveDefaultName() {
        archive("d19") { _ in
            typealias F = @convention(c) (UnsafePointer<CChar>?) -> Void
            symbol("AGGraphArchiveJSON", F.self)(nil)
        }
    }
    @Test func g_d20_archiveName() {
        archive("d20") { _ in
            typealias F = @convention(c) (UnsafePointer<CChar>?) -> Void
            "ProbeArchive.json".withCString { symbol("AGGraphArchiveJSON", F.self)($0) }
        }
    }
    @Test func g_d21_archive2False() { archive2("d21", false) }
    @Test func g_d22_archive2True() { archive2("d22", true) }
    @Test func g_d23_archiveSwift() {
        archive("d23") { graph in
            graph.probeArchiveJSON(name: "ProbeSwiftArchive")
            graph.probeArchiveJSON(name: nil)
        }
    }

    // d24-d30: stack/frame, what _printChanges asks.
    @Test func g_d24_frameOutside() {
        scene("d24") { _, _ in
            _ = Attribute(value: 1).value
            frames("d24", "outside", [0, -1, 100])
        }
    }
    @Test func g_d25_frameRuns() {
        scene("d25") { _, _ in
            let first = Attribute(value: 1)
            let second = Attribute(value: 2)
            let flag = Attribute(value: true)
            let a = Attribute(ProbeFrame(question: "d25", first: first, second: second, readsSecond: flag))
            ids("d25", [("first", first.identifier), ("second", second.identifier), ("flag", flag.identifier),
                        ("rule", a.identifier)])
            probe("d25", "value=\(a.value)")
            probe("d25", "change first")
            first.value = 5
            probe("d25", "value=\(a.value)")
            probe("d25", "second no longer read")
            flag.value = false
            probe("d25", "value=\(a.value)")
            probe("d25", "change second and first")
            second.value = 7
            first.value = 6
            probe("d25", "value=\(a.value)")
        }
    }
    @Test func g_d26_frameNested() {
        scene("d26") { _, _ in
            let input = Attribute(value: 1)
            let inner = rule("inner") { n in
                let v = input.value
                frames("d26", "run\(n)", [0, 1, 2])
                return v
            }
            let outer = Attribute(ProbeOuter(inner: inner))
            ids("d26", [("input", input.identifier), ("inner", inner.identifier), ("outer", outer.identifier)])
            probe("d26", "value=\(outer.value)")
            input.value = 2
            probe("d26", "value=\(outer.value)")
        }
    }
    @Test func g_d27_frameThroughOthers() {
        scene("d27") { _, _ in
            let pair = Attribute(value: ProbePair(first: 1, second: 2))
            let offset = pair[keyPath: \ProbePair.second]
            let source = Attribute(value: 3)
            let indirect = IndirectAttribute(source: source)
            let explicit = Attribute(value: 4)
            var me: AnyAttribute?
            let a = rule("a") { n in
                let v = offset.value + indirect.wrappedValue
                me = AnyAttribute.current
                frames("d27", "run\(n)", [0])
                return v
            }
            addInput(a.identifier, explicit.identifier)
            ids("d27", [("pair", pair.identifier), ("offset", offset.identifier), ("source", source.identifier),
                        ("indirect", indirect.identifier), ("explicit", explicit.identifier), ("a", a.identifier)])
            probe("d27", "value=\(a.value) me=\(me?.rawValue ?? 0)")
            explicit.value = 40
            probe("d27", "value=\(a.value)")
            pair.value = ProbePair(first: 1, second: 20)
            probe("d27", "value=\(a.value)")
            withExtendedLifetime(indirect) {}
        }
    }
    @Test func g_d28_frameWithoutUpdate() {
        scene("d28") { _, _ in
            let a = rule("a") { n in
                Graph.withoutUpdate { frames("d28", "hidden", [0]) }
                return n
            }
            probe("d28", "value=\(a.value)")
        }
    }
    @Test func g_d29_frameBadIndex() {
        scene("d29") { _, _ in
            let a = rule("a") { n in
                show("d29", "no index", nil, options("stack/frame"))
                frames("d29", "bad", [-1, 100])
                return n
            }
            probe("d29", "value=\(a.value)")
        }
    }
    @Test func g_d30_frameWithGraph() {
        scene("d30") { graph, _ in
            let a = rule("a") { n in
                show("d30", "with graph", handle(graph), options("stack/frame", [("frame_index", 0)]))
                let other = Graph()
                show("d30", "other graph", handle(other), options("stack/frame", [("frame_index", 0)]))
                return n
            }
            probe("d30", "value=\(a.value)")
        }
    }

    // d31-d35: the Swift text descriptions.
    @Test func g_d31_stackOutside() {
        scene("d31") { _, _ in
            cleanLines("d31", "outside", Graph.probeStackDescription(maxFrames: 4))
            captured("d31", "print outside") { Graph.probePrintStack(maxFrames: 4) }
        }
    }
    @Test func g_d32_stackNested() {
        scene("d32") { _, _ in
            let input = Attribute(value: 1)
            let inner = rule("inner") { _ in
                let v = input.value
                for limit in [8, 2, 1, 0, -1] {
                    cleanLines("d32", "max\(limit)", Graph.probeStackDescription(maxFrames: limit))
                }
                captured("d32", "print8") { Graph.probePrintStack(maxFrames: 8) }
                return v
            }
            let middle = Attribute(ProbeOuter(inner: inner))
            let outer = Attribute(ProbeOuter(inner: middle))
            ids("d32", [("input", input.identifier), ("inner", inner.identifier), ("middle", middle.identifier),
                        ("outer", outer.identifier)])
            probe("d32", "value=\(outer.value)")
        }
    }
    @Test func g_d33_graphviz() {
        mixed("d33") { graph in
            cleanLines("d33", "without", graph.probeGraphviz(includeValues: false))
            cleanLines("d33", "with", graph.probeGraphviz(includeValues: true))
        }
    }
    @Test func g_d34_print() {
        mixed("d34") { graph in
            captured("d34", "print") { graph.probePrint(includeValues: true) }
        }
    }
    @Test func g_d35_graphvizValues() {
        scene("d35") { graph, _ in
            _ = Attribute(value: ProbeCustom()).identifier
            _ = Attribute(value: "Probe" + String(repeating: "x", count: 5000)).identifier
            cleanLines("d35", "with", graph.probeGraphviz(includeValues: true))
            probe("d35", "description calls \(descriptionCalls)")
        }
    }
}

// MARK: - Archive files

private func listing(_ directory: String) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
}

/// The bytes of a gzip file, through libz so that the test target needs no new import.
private func gunzip(_ path: String) -> Data? {
    typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> OpaquePointer?
    typealias Read = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, UInt32) -> Int32
    typealias Close = @convention(c) (OpaquePointer) -> Int32
    guard dlopen("/usr/lib/libz.dylib", RTLD_NOW) != nil,
          let file = symbol("gzopen", Open.self)(path, "rb") else { return nil }
    defer { _ = symbol("gzclose", Close.self)(file) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while data.count < 16_000_000 {
        let count = buffer.withUnsafeMutableBytes { symbol("gzread", Read.self)(file, $0.baseAddress!, 65536) }
        if count <= 0 { break }
        data.append(contentsOf: buffer[0 ..< Int(count)])
    }
    return data
}

private func archive(_ question: String, _ write: @escaping (Graph) -> Void) {
    scene(question) { graph, _ in
        let input = Attribute(value: 1234)
        let sum = Attribute(ProbeSum(left: input, right: input))
        _ = sum.value
        ids(question, [("input", input.identifier), ("sum", sum.identifier)])
        let directories = [("tmpdir", NSTemporaryDirectory()), ("tmp", "/tmp/"),
                           ("cwd", FileManager.default.currentDirectoryPath + "/")]
        let before = directories.map { listing($0.1) }
        captured(question, "output") { write(graph) }
        for (index, (label, directory)) in directories.enumerated() {
            for name in listing(directory).subtracting(before[index]).sorted() {
                let path = directory + name
                let raw = FileManager.default.contents(atPath: path) ?? Data()
                let compressed = raw.starts(with: [0x1f, 0x8b])
                probe(question, "new file in \(label) name=\(clean(name)) bytes=\(raw.count) gzip=\(compressed)")
                guard let data = compressed ? gunzip(path) : raw,
                      let object = try? JSONSerialization.jsonObject(with: data) else {
                    probe(question, "not JSON, starts \(clean(String(decoding: raw.prefix(16), as: UTF8.self)))")
                    continue
                }
                walked = 0
                walk(question, "file", object)
            }
        }
    }
}

private func archive2(_ question: String, _ flag: Bool) {
    archive(question) { _ in
        typealias F = @convention(c) (UnsafePointer<CChar>?, Bool) -> Void
        "ProbeArchive2.json".withCString { symbol("AGGraphArchiveJSON2", F.self)($0, flag) }
    }
}
