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
    func g_deferredSearch() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("deferredSearch", "start")
        let source = make(a, 1)
        let reader = sum(b, source)
        let outer = sum(a, reader)
        name(source.identifier, "source"); name(reader.identifier, "reader"); name(outer.identifier, "outer")
        _ = outer.value
        let was = graph.beginDeferringSubgraphInvalidation()
        probe("deferredSearch.during", n.search(source.identifier, .searchOutputs) { if b.isValid { b.invalidate() } })
        probe("deferredSearch.after", n.search(source.identifier, .searchOutputs))
        probe("deferredSearch.fromIt", n.search(reader.identifier, .searchInputs))
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        probe("deferredSearch.ended", n.search(source.identifier, .searchOutputs))
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_invalidateGiven() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("invalidateGiven", "start")
        let source = make(a, 1)
        let reader = sum(b, source)
        let outer = sum(a, reader)
        name(source.identifier, "source"); name(reader.identifier, "reader"); name(outer.identifier, "outer")
        _ = outer.value
        probe("invalidateGiven", n.search(reader.identifier, .searchOutputs) { if b.isValid { b.invalidate() } })
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_invalidateGivenDeferred() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("invalidateGivenDeferred", "start")
        let source = make(a, 1)
        let reader = sum(b, source)
        let outer = sum(a, reader)
        name(source.identifier, "source"); name(reader.identifier, "reader"); name(outer.identifier, "outer")
        _ = outer.value
        let was = graph.beginDeferringSubgraphInvalidation()
        probe("invalidateGivenDeferred", n.search(reader.identifier, .searchOutputs) { if b.isValid { b.invalidate() } })
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_orphanIndirect() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("orphanIndirect", "start")
        let source = make(b, 1)
        let indirect = a.apply { IndirectAttribute(source: source) }
        let reader = sum(a, indirect.projectedValue)
        name(source.identifier, "source"); name(indirect.identifier, "indirect"); name(reader.identifier, "reader")
        _ = reader.value
        b.invalidate()
        probe("orphanIndirect.inputs", n.search(reader.identifier, .searchInputs))
        probe("orphanIndirect.fromIndirect", n.search(indirect.identifier, .searchOutputs))
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_indirectOrder() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("indirectOrder", "start")
        let p = make(a, 1), q = make(a, 2)
        let indirect = a.apply { IndirectAttribute(source: p) }
        let reader = sum(a, q, indirect.projectedValue)
        name(p.identifier, "p"); name(q.identifier, "q"); name(indirect.identifier, "indirect"); name(reader.identifier, "reader")
        _ = reader.value
        probe("indirectOrder", n.search(reader.identifier, .searchInputs))
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_droppedInput() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("droppedInput", "start")
        let p = make(a, 1), q = make(a, 2), useQ = make(a, 0)
        let reader = a.apply { Attribute(Sum { useQ.value == 0 ? [p] : [q] }) }
        name(p.identifier, "p"); name(q.identifier, "q"); name(useQ.identifier, "useQ"); name(reader.identifier, "reader")
        _ = reader.value
        useQ.value = 1
        probe("droppedInput.dirty", n.search(reader.identifier, .searchInputs))
        _ = reader.value
        probe("droppedInput.inputs", n.search(reader.identifier, .searchInputs))
        probe("droppedInput.outputs", n.search(p.identifier, .searchOutputs))
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_childOrder() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("childOrder", "start")
        a.addChild(b); a.addChild(c); a.addChild(d)
        b.invalidate()
        probe("childOrder.childInvalidated", n.tree(a))
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_childOrderShared() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("childOrderShared", "start")
        let other = Subgraph(graph: graph)
        a.addChild(b); a.addChild(c); a.addChild(d)
        other.addChild(b)
        other.invalidate()
        probe("childOrder.otherParentInvalidated", n.tree(a))
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_removeTags() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("removeTags", "start")
        a.addChild(b, tag: 1); a.addChild(c, tag: 2); a.addChild(d, tag: 3)
        a.removeChild(b)
        var tags: [UInt8] = []
        for index in 0 ..< a.childCount { var tag: UInt8 = 99; _ = a.child(at: index, tag: &tag); tags.append(tag) }
        probe("removeTags", "\(n.tree(a)) \(tags)")
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_madeInOtherSubgraph() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("madeInOtherSubgraph", "start")
        var made: Attribute<Int>?
        let rule = a.apply { Attribute(Closure(body: { () -> Int in
            b.apply { let new = Attribute(value: 1); new.flags = flag; made = new }
            return 1
        })) }
        _ = rule.value
        var seen: [String] = []
        a.forEach(flag) { seen.append($0.rawValue == made!.identifier.rawValue ? "a:made" : "a:other") }
        b.forEach(flag) { seen.append($0.rawValue == made!.identifier.rawValue ? "b:made" : "b:other") }
        probe("madeInOther", "a \(a.intersects(flags: flag)) b \(b.intersects(flags: flag)) \(seen)")
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_flagsOnIndirect() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("flagsOnIndirect", "start")
        let source = make(a, 1)
        let indirect = b.apply { IndirectAttribute(source: source) }
        indirect.identifier.flags = flag
        let part = c.apply { source.unsafeOffset(at: 0, as: Int.self) }
        probe("flagsOnIndirect", "source \(source.identifier.flags.rawValue) a \(a.intersects(flags: flag)) b \(b.intersects(flags: flag)) c \(c.intersects(flags: flag))")
        withExtendedLifetime(part) {}
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }

    @Test
    func g_flagsOnOffset() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let flag = AnyAttribute.Flags(rawValue: 1)
        _ = flag
        func name(_ attribute: AnyAttribute, _ name: String) { n.attributes.append((attribute.rawValue, name)) }
        probe("flagsOnOffset", "start")
        let source = make(a, 1)
        let part = c.apply { source.unsafeOffset(at: 0, as: Int.self) }
        part.identifier.flags = flag
        probe("flagsOnOffset", "source \(source.identifier.flags.rawValue) a \(a.intersects(flags: flag)) c \(c.intersects(flags: flag))")
        withExtendedLifetime((graph, n, a, b, c, d)) {}
    }
}
