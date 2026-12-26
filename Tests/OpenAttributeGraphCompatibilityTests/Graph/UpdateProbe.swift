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
    func g_bothWays() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph)
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("bothWays", "start")
        let p = make(a, 1), q = make(a, 2)
        let indirect = a.apply { IndirectAttribute(source: p) }
        let reader = sum(a, p, q, indirect.projectedValue)
        let late = make(a, 3)
        let around = a.apply { IndirectAttribute(source: late) }
        let second = make(a, 4)
        let reader2 = sum(a, around.projectedValue, second, late)
        name(p.identifier, "p"); name(q.identifier, "q"); name(indirect.identifier, "indirect"); name(reader.identifier, "reader")
        name(late.identifier, "late"); name(second.identifier, "second"); name(reader2.identifier, "reader2")
        _ = reader.value
        _ = reader2.value
        probe("bothWays.first", n.search(reader.identifier, .searchInputs))
        probe("bothWays.second", n.search(reader2.identifier, .searchInputs))
        withExtendedLifetime((graph, n, a, b, c)) {}
    }

    @Test
    func g_insideRule() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph)
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("insideRule", "start")
        let source = make(a, 1)
        let reader = sum(b, source)
        let outer = sum(a, reader)
        name(source.identifier, "source"); name(reader.identifier, "reader"); name(outer.identifier, "outer")
        _ = outer.value
        let rule = make(a, rule: {
            probe("insideRule.before", n.search(source.identifier, .searchOutputs))
            b.invalidate()
            probe("insideRule.invalidated", n.search(source.identifier, .searchOutputs))
            return 1
        })
        _ = rule.value
        probe("insideRule.after", n.search(source.identifier, .searchOutputs))
        withExtendedLifetime((graph, n, a, b, c)) {}
    }

    @Test
    func g_deferredOffset() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph)
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("deferredOffset", "start")
        let source = make(a, 1)
        let view = b.apply { source.unsafeOffset(at: 0, as: Int.self) }
        let reader = sum(a, view)
        name(source.identifier, "source"); name(view.identifier, "view"); name(reader.identifier, "reader")
        _ = reader.value
        let was = graph.beginDeferringSubgraphInvalidation()
        b.invalidate()
        probe("deferredOffset.reader", n.search(reader.identifier, .searchInputs))
        probe("deferredOffset.source", n.search(source.identifier, .searchOutputs))
        probe("deferredOffset.view", n.search(view.identifier, .searchOutputs))
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        probe("deferredOffset.ended", n.search(reader.identifier, .searchInputs))
        withExtendedLifetime((graph, n, a, b, c)) {}
    }

    @Test
    func g_deferredIndirect() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph)
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("deferredIndirect", "start")
        let source = make(a, 1)
        let view = b.apply { IndirectAttribute(source: source).projectedValue }
        let reader = sum(a, view)
        name(source.identifier, "source"); name(view.identifier, "view"); name(reader.identifier, "reader")
        _ = reader.value
        let was = graph.beginDeferringSubgraphInvalidation()
        b.invalidate()
        probe("deferredIndirect.reader", n.search(reader.identifier, .searchInputs))
        probe("deferredIndirect.source", n.search(source.identifier, .searchOutputs))
        probe("deferredIndirect.view", n.search(view.identifier, .searchOutputs))
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        probe("deferredIndirect.ended", n.search(reader.identifier, .searchInputs))
        withExtendedLifetime((graph, n, a, b, c)) {}
    }

    @Test
    func g_offsetOfDestroyed() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph)
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("offsetOfDestroyed", "start")
        let source = make(b, 1)
        let view = a.apply { source.unsafeOffset(at: 0, as: Int.self) }
        let reader = sum(a, view)
        name(source.identifier, "source"); name(view.identifier, "view"); name(reader.identifier, "reader")
        _ = reader.value
        b.invalidate()
        probe("offsetOfDestroyed.reader", n.search(reader.identifier, .searchInputs))
        probe("offsetOfDestroyed.view", n.search(view.identifier, .searchOutputs))
        withExtendedLifetime((graph, n, a, b, c)) {}
    }

    @Test
    func g_destroyedStartName() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph)
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("destroyedStartName", "start")
        let source = make(b, 1)
        name(source.identifier, "source")
        b.invalidate()
        _ = source.identifier.breadthFirstSearch(options: .searchOutputs) { probe("destroyedStart.id", "same=\($0 == source.identifier) nil=\($0 == .nil)"); return false }
        withExtendedLifetime((graph, n, a, b, c)) {}
    }
}
