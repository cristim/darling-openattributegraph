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

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    @Test
    func g_moveOneParent() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveOneParent", "start")
        a.addChild(c, tag: 5)
        _ = move(c, b)
        probe("moveOneParent.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        var tag: UInt8 = 99
        if b.childCount > 0 { _ = b.child(at: 0, tag: &tag) }
        probe("moveOneParent.tag", tag)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveReversed() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveReversed", "start")
        a.addChild(c, tag: 5)
        _ = move(b, c)
        probe("moveReversed.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveNoParent() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveNoParent", "start")
        _ = move(c, b)
        probe("moveNoParent.after", "b \(n.tree(b)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveNoParentReversed() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveNoParentReversed", "start")
        b.addChild(d)
        _ = move(d, c)
        _ = move(a, d)
        probe("moveNoParentReversed.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c)) | d \(n.tree(d))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveSameParent() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveSameParent", "start")
        a.addChild(b)
        a.addChild(c)
        _ = move(b, a)
        probe("moveSameParent.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveNilOneParent() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveNilOneParent", "start")
        a.addChild(b)
        _ = move(b, nil)
        probe("moveNil.after", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveNilNoParent() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveNilNoParent", "start")
        _ = move(b, nil)
        probe("moveNilNoParent.after", "b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveOwnChild() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveOwnChild", "start")
        a.addChild(b)
        b.addChild(c)
        _ = move(b, c)
        probe("moveOwnChild.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveFlags() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("moveFlags", "start")
        a.addChild(c)
        make(c, 1).flags = one
        _ = move(c, b)
        probe("moveFlags.after", "a \(a.intersects(flags: one)) b \(b.intersects(flags: one)) c \(c.intersects(flags: one))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_addTwice() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("addTwice", "start")
        a.addChild(b)
        a.addChild(b)
        probe("addTwice.after", "a \(n.tree(a)) | b \(n.tree(b))")
        a.removeChild(b)
        probe("addTwice.removed", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_addTwiceOtherTag() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("addTwiceOtherTag", "start")
        a.addChild(b, tag: 1)
        a.addChild(b, tag: 2)
        probe("addTwiceOtherTag.after", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_removeOnce() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("removeOnce", "start")
        a.addChild(b)
        a.addChild(c)
        a.addChild(d)
        a.removeChild(b)
        probe("removeOnce.after", "a \(n.tree(a)) | b \(n.tree(b))")
        a.addChild(b)
        probe("removeOnce.addedAgain", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_removeStranger() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("removeStranger", "start")
        a.removeChild(d)
        probe("removeStranger.after", "a \(n.tree(a)) | d \(n.tree(d))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_addToInvalid() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("addToInvalid", "start")
        a.invalidate()
        a.addChild(b)
        probe("addToInvalid.after", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_addInvalid() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("addInvalid", "start")
        b.invalidate()
        a.addChild(b)
        probe("addInvalid.after", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_cycleAncestor() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("cycleAncestor", "start")
        a.addChild(b)
        b.addChild(a)
        probe("cycleAncestor.found", a.isAncestor(of: b))
        probe("cycleAncestor.stranger", a.isAncestor(of: d))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_cycleFlags() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("cycleFlags", "start")
        a.addChild(b)
        b.addChild(a)
        probe("cycleFlags.none", a.intersects(flags: one))
        make(b, 1).flags = one
        probe("cycleFlags.set", a.intersects(flags: one))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_cycleUpdate() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("cycleUpdate", "start")
        a.addChild(b)
        b.addChild(a)
        let source = make(a, 1)
        let reader = sum(b, source)
        reader.flags = one
        a.update(flags: one)
        probe("cycleUpdate", reader.identifier.valueState.rawValue)
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_cycleInvalidate() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("cycleInvalidate", "start")
        a.addChild(b)
        b.addChild(a)
        a.invalidate()
        probe("cycleInvalidate.after", "a \(n.tree(a)) | b \(n.tree(b))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_twoParentsInvalidate() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("twoParentsInvalidate", "start")
        a.addChild(c)
        b.addChild(c)
        a.invalidate()
        probe("twoParents.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_inputOrder() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("inputOrder", "start")
        let p = make(a, 1), q = make(a, 2), r = make(a, 3)
        n.attributes = [(p.identifier.rawValue, "p"), (q.identifier.rawValue, "q"), (r.identifier.rawValue, "r")]
        let one = sum(a, r, p, q), two = sum(a, q, r, p)
        n.attributes += [(one.identifier.rawValue, "rpq"), (two.identifier.rawValue, "qrp")]
        _ = two.value
        _ = one.value
        probe("inputOrder.rpq", n.search(one.identifier, .searchInputs))
        probe("inputOrder.qrp", n.search(two.identifier, .searchInputs))
        probe("inputOrder.outputs", n.search(p.identifier, .searchOutputs))
        r.value = 9
        _ = one.value
        _ = two.value
        probe("inputOrder.again.rpq", n.search(one.identifier, .searchInputs))
        probe("inputOrder.again.outputs", n.search(p.identifier, .searchOutputs))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_inputOrderRules() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("inputOrderRules", "start")
        let p = make(a, 1)
        let late = sum(a, p), early = sum(a, p)
        let top = sum(a, early, late, p)
        n.attributes = [(p.identifier.rawValue, "p"), (late.identifier.rawValue, "firstMade"), (early.identifier.rawValue, "secondMade"), (top.identifier.rawValue, "top")]
        _ = top.value
        probe("inputOrderRules", n.search(top.identifier, .searchInputs))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_indirect() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("indirect", "start")
        let source = make(a, 1)
        let indirect = a.apply { IndirectAttribute(source: source) }
        n.attributes = [(source.identifier.rawValue, "source"), (indirect.identifier.rawValue, "indirect")]
        let reader = sum(a, indirect.projectedValue)
        n.attributes.append((reader.identifier.rawValue, "reader"))
        probe("indirect.same", "projected==identifier \(indirect.projectedValue.identifier == indirect.identifier)")
        probe("indirect.unread", "none \(n.search(indirect.identifier, [])) in \(n.search(indirect.identifier, .searchInputs)) out \(n.search(indirect.identifier, .searchOutputs))")
        _ = reader.value
        probe("indirect.read", "none \(n.search(indirect.identifier, [])) in \(n.search(indirect.identifier, .searchInputs)) out \(n.search(indirect.identifier, .searchOutputs))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_searchDestroyedStart() {
        alarm(20) // a loop without end becomes a crash
        defer { alarm(0) }
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let one = AnyAttribute.Flags(rawValue: 1)
        _ = one
        probe("searchDestroyedStart", "start")
        let source = make(b, 1)
        b.invalidate()
        probe("searchDestroyed", n.search(source.identifier, .searchOutputs))
        withExtendedLifetime((graph, n)) {}
    }
}
