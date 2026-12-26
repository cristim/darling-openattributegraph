//
//  UpdateProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements of search and the subgraph tree only, never for a pull request: prints "PROBE <name> <value>", asserts nothing.

import Foundation
import Testing

private func probe(_ name: String, _ value: Any) {
    print("PROBE \(name) \(value)")
    fflush(stdout)
}

private final class Log {
    var runs = 0
    var outer = 0
}

private struct Double_: Rule, Hashable {
    let source: Attribute<Int>
    let log: Log
    var key = 0
    var value: Int {
        log.runs += 1
        return source.value * 2
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source && lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(source.identifier.rawValue) }
}

private struct Parity: Rule, Hashable {
    let source: Attribute<Int>
    let log: Log
    var value: Int {
        log.runs += 1
        return source.value % 2
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source }
    func hash(into hasher: inout Hasher) { hasher.combine(source.identifier.rawValue) }
}

private struct Closure<Value>: Rule {
    let body: () -> Value
    var value: Value { body() }
}

private func make(_ subgraph: Subgraph, _ value: Int) -> Attribute<Int> {
    subgraph.apply { Attribute(value: value) }
}

private func make(_ subgraph: Subgraph, rule: @escaping () -> Int) -> Attribute<Int> {
    subgraph.apply { Attribute(Closure(body: rule)) }
}

private func counts(_ graph: Graph) -> String {
    "nodes=\(graph.counter(for: .nodes)) transactions=\(graph.counter(for: .transactions)) updates=\(graph.counter(for: .updates))"
}


private struct Sum: Rule {
    let inputs: () -> [Attribute<Int>]
    var value: Int { inputs().reduce(0) { $0 + $1.value } }
}

private func sum(_ subgraph: Subgraph, _ inputs: Attribute<Int>...) -> Attribute<Int> {
    subgraph.apply { Attribute(Sum { inputs }) }
}

private struct Names {
    var attributes: [(UInt32, String)] = []
    var subgraphs: [(Subgraph, String)] = []
    func of(_ attribute: AnyAttribute) -> String {
        attributes.first { $0.0 == attribute.rawValue }?.1 ?? "other"
    }
    func of(_ subgraph: Subgraph?) -> String {
        guard let subgraph else { return "nil" }
        return subgraphs.first { $0.0 === subgraph }?.1 ?? "other"
    }
    func search(_ start: AnyAttribute, _ options: SearchOptions, stop: String? = nil, _ act: () -> Void = {}) -> String {
        var seen: [String] = []
        let found = start.breadthFirstSearch(options: options) {
            seen.append(of($0))
            act()
            return of($0) == stop
        }
        return "\(found) \(seen.joined(separator: ","))"
    }
    func tree(_ subgraph: Subgraph) -> String {
        let children = (0 ..< subgraph.childCount).map { of(subgraph.child(at: $0, tag: nil)) }
        let parents = (0 ..< Int64(subgraph.parentCount)).map { of(subgraph.parent(at: $0)) }
        return "children=[\(children.joined(separator: ","))] parents=[\(parents.joined(separator: ","))] valid=\(subgraph.isValid)"
    }
}

private func pointer(_ subgraph: Subgraph) -> UnsafeMutableRawPointer { Unmanaged.passUnretained(subgraph).toOpaque() }
private func symbol(_ name: String) -> UnsafeMutableRawPointer? { dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) }

private func move(_ child: Subgraph, _ parent: Subgraph?) -> Bool {
    guard let function = symbol("AGSubgraphMove") else { return false }
    typealias Move = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Void
    unsafeBitCast(function, to: Move.self)(pointer(child), parent.map(pointer))
    return true
}

private func index(_ subgraph: Subgraph) -> UInt32? {
    guard let function = symbol("AGSubgraphGetIndex") else { return nil }
    typealias Get = @convention(c) (UnsafeMutableRawPointer) -> UInt32
    return unsafeBitCast(function, to: Get.self)(pointer(subgraph))
}

private func setIndex(_ subgraph: Subgraph, _ value: UInt32) {
    guard let function = symbol("AGSubgraphSetIndex") else { return }
    typealias Set = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void
    unsafeBitCast(function, to: Set.self)(pointer(subgraph), value)
}


private func move3(_ first: Subgraph?, _ second: Subgraph?, _ third: Subgraph?) {
    guard let function = symbol("AGSubgraphMove") else { return }
    typealias Move = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    unsafeBitCast(function, to: Move.self)(first.map(pointer), second.map(pointer), third.map(pointer))
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    @Test
    func g_evaluatedUnderOther() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph)
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("evaluatedUnderOther", "start")
        var made: Attribute<Int>?
        let rule = a.apply { Attribute(Closure(body: { () -> Int in
            let new = Attribute(value: 1)
            new.flags = flag
            made = new
            return 1
        })) }
        _ = b.apply { rule.value }
        var seen: [String] = []
        a.forEach(flag) { seen.append($0 == made!.identifier ? "a:made" : "a:other") }
        b.forEach(flag) { seen.append($0 == made!.identifier ? "b:made" : "b:other") }
        probe("evaluatedUnderOther", "a \(a.intersects(flags: flag)) b \(b.intersects(flags: flag)) \(seen)")
        withExtendedLifetime((graph, n, a, b)) {}
    }

    @Test
    func g_twoOffsets() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph)
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("twoOffsets", "start")
        let source = make(a, 1)
        let first = a.apply { source.unsafeOffset(at: 0, as: Int.self) }
        let q = make(a, 2)
        let second = a.apply { source.unsafeOffset(at: 0, as: Int.self) }
        let forward = sum(a, first, q, second), backward = sum(a, second, q, first), only = sum(a, second, q)
        name(source.identifier, "source"); name(q.identifier, "q"); name(forward.identifier, "forward"); name(backward.identifier, "backward"); name(only.identifier, "only")
        _ = forward.value
        _ = backward.value
        _ = only.value
        probe("twoOffsets.forward", n.search(forward.identifier, .searchInputs))
        probe("twoOffsets.backward", n.search(backward.identifier, .searchInputs))
        probe("twoOffsets.only", n.search(only.identifier, .searchInputs))
        withExtendedLifetime((graph, n, a, b)) {}
    }

    @Test
    func g_indirectLeadsOn() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph)
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("indirectLeadsOn", "start")
        let source = make(a, 1)
        let indirect = a.apply { IndirectAttribute(source: source) }
        let one = sum(a, indirect.projectedValue), two = sum(a, indirect.projectedValue), direct = sum(a, source)
        name(source.identifier, "source"); name(indirect.identifier, "indirect"); name(one.identifier, "one"); name(two.identifier, "two"); name(direct.identifier, "direct")
        _ = one.value
        _ = two.value
        _ = direct.value
        probe("indirectLeadsOn", n.search(one.identifier, [.searchInputs, .searchOutputs]))
        withExtendedLifetime((graph, n, a, b)) {}
    }

    @Test
    func g_indirectLeadsOnOrphan() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph)
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("indirectLeadsOnOrphan", "start")
        let source = make(b, 1)
        let indirect = a.apply { IndirectAttribute(source: source) }
        let one = sum(a, indirect.projectedValue), two = sum(a, indirect.projectedValue)
        name(source.identifier, "source"); name(indirect.identifier, "indirect"); name(one.identifier, "one"); name(two.identifier, "two")
        _ = one.value
        _ = two.value
        b.invalidate()
        probe("indirectLeadsOnOrphan", n.search(one.identifier, [.searchInputs, .searchOutputs]))
        withExtendedLifetime((graph, n, a, b)) {}
    }

    @Test
    func g_invalidateAgain() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph)
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("invalidateAgain", "start")
        make(b, 1).flags = flag
        let was = graph.beginDeferringSubgraphInvalidation()
        b.invalidate()
        b.invalidate()
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        b.invalidate()
        probe("invalidateAgain", "\(b.isValid)")
        withExtendedLifetime((graph, n, a, b)) {}
    }
}
