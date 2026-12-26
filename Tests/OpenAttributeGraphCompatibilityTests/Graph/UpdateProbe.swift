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
    func g_askInvalidChildren() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("askInvalidChildren", "start")
        b.invalidate()
        probe("askInvalid.valid", "b=\(b.isValid)")
        probe("askInvalid.childCount", b.childCount)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_askInvalidParents() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("askInvalidParents", "start")
        b.invalidate()
        probe("askInvalid.parentCount", b.parentCount)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_addInvalidChild() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("addInvalidChild", "start")
        b.invalidate()
        a.addChild(b)
        probe("addInvalidChild", "a=\(a.isValid) b=\(b.isValid)")
        probe("addInvalidChild.count", a.childCount)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_addToInvalidParent() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("addToInvalidParent", "start")
        a.invalidate()
        a.addChild(b)
        probe("addToInvalidParent", "a=\(a.isValid) b=\(b.isValid)")
        probe("addToInvalidParent.parents", b.parentCount)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_cycleInvalidated() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("cycleInvalidated", "start")
        a.addChild(b)
        b.addChild(a)
        a.invalidate()
        probe("cycleInvalidated", "a=\(a.isValid) b=\(b.isValid)")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_selfInvalidated() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("selfInvalidated", "start")
        a.addChild(a)
        a.invalidate()
        probe("selfInvalidated", "a=\(a.isValid)")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_oneOfTwoParents() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("oneOfTwoParents", "start")
        a.addChild(c)
        b.addChild(c)
        a.invalidate()
        probe("oneOfTwoParents", "a=\(a.isValid) b=\(b.isValid) c=\(c.isValid)")
        probe("oneOfTwoParents.children", b.childCount)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_childInvalidated() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("childInvalidated", "start")
        a.addChild(b)
        a.addChild(c)
        b.invalidate()
        probe("childInvalidated", "a=\(a.isValid) b=\(b.isValid) c=\(c.isValid)")
        probe("childInvalidated.children", a.childCount)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_intersectsInvalid() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("intersectsInvalid", "start")
        make(b, 1).flags = AnyAttribute.Flags(rawValue: 1)
        b.invalidate()
        probe("intersectsInvalid", b.intersects(flags: AnyAttribute.Flags(rawValue: 1)))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveChildOldNew() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("moveChildOldNew", "start")
        a.addChild(c, tag: 5)
        a.addChild(d)
        move3(c, a, b)
        probe("moveChildOldNew", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveChildOldNew.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveChildNewOld() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("moveChildNewOld", "start")
        a.addChild(c, tag: 5)
        a.addChild(d)
        move3(c, b, a)
        probe("moveChildNewOld", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveChildNewOld.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveOldChildNew() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("moveOldChildNew", "start")
        a.addChild(c, tag: 5)
        a.addChild(d)
        move3(a, c, b)
        probe("moveOldChildNew", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveOldChildNew.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveNewChildOld() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("moveNewChildOld", "start")
        a.addChild(c, tag: 5)
        a.addChild(d)
        move3(b, c, a)
        probe("moveNewChildOld", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveNewChildOld.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveOldNewChild() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("moveOldNewChild", "start")
        a.addChild(c, tag: 5)
        a.addChild(d)
        move3(a, b, c)
        probe("moveOldNewChild", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveOldNewChild.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveNewOldChild() {
        alarm(20)
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("moveNewOldChild", "start")
        a.addChild(c, tag: 5)
        a.addChild(d)
        move3(b, a, c)
        probe("moveNewOldChild", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveNewOldChild.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }
}
