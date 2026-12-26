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
    func g_searchDiamond() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let top = make(a, 1)
        let left = sum(a, top), right = sum(a, top)
        let bottom = sum(a, left, right)
        let last = sum(a, bottom)
        n.attributes = [(top.identifier.rawValue, "top"), (left.identifier.rawValue, "left"), (right.identifier.rawValue, "right"), (bottom.identifier.rawValue, "bottom"), (last.identifier.rawValue, "last")]
        probe("search.unevaluated", n.search(top.identifier, .searchOutputs))
        _ = last.value
        probe("search.outputs", n.search(top.identifier, .searchOutputs))
        probe("search.inputs", n.search(last.identifier, .searchInputs))
        probe("search.none", n.search(left.identifier, []))
        probe("search.both", n.search(left.identifier, [.searchInputs, .searchOutputs]))
        probe("search.contextsOnly", n.search(left.identifier, .traverseGraphContexts))
        probe("search.stop", n.search(top.identifier, .searchOutputs, stop: "left"))
        probe("search.stopFirst", n.search(top.identifier, .searchOutputs, stop: "top"))
        probe("search.counts", counts(graph))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_searchDepth() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let x = make(a, 1), y = make(a, 2)
        let deep = sum(a, x)
        let deeper = sum(a, deep)
        let near = sum(a, deeper, y)
        n.attributes = [(x.identifier.rawValue, "x"), (y.identifier.rawValue, "y"), (deep.identifier.rawValue, "deep"), (deeper.identifier.rawValue, "deeper"), (near.identifier.rawValue, "near")]
        _ = near.value
        probe("depth.inputs", n.search(near.identifier, .searchInputs))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_searchContexts() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let other = Graph(shared: graph)
        let sub = Subgraph(graph: other)
        let source = make(a, 1)
        let same = sum(a, source)
        let far = sum(sub, source)
        let back = sum(a, far)
        n.attributes = [(source.identifier.rawValue, "source"), (same.identifier.rawValue, "same"), (far.identifier.rawValue, "far"), (back.identifier.rawValue, "back")]
        _ = same.value
        _ = back.value
        probe("contexts.outputs", n.search(source.identifier, .searchOutputs))
        probe("contexts.outputsTraverse", n.search(source.identifier, [.searchOutputs, .traverseGraphContexts]))
        probe("contexts.inputs", n.search(back.identifier, .searchInputs))
        probe("contexts.inputsTraverse", n.search(back.identifier, [.searchInputs, .traverseGraphContexts]))
        withExtendedLifetime(sub) {}
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_searchOffset() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let source = make(a, 1)
        let part = a.apply { source.unsafeOffset(at: 0, as: Int.self) }
        let indirect = a.apply { IndirectAttribute(source: source) }
        let viaPart = sum(a, part), viaIndirect = sum(a, indirect.projectedValue)
        n.attributes = [(source.identifier.rawValue, "source"), (part.identifier.rawValue, "part"), (indirect.identifier.rawValue, "indirect"), (viaPart.identifier.rawValue, "viaPart"), (viaIndirect.identifier.rawValue, "viaIndirect")]
        _ = viaPart.value
        _ = viaIndirect.value
        probe("offset.outputs", n.search(source.identifier, .searchOutputs))
        probe("offset.inputsOfPartReader", n.search(viaPart.identifier, .searchInputs))
        probe("offset.inputsOfIndirectReader", n.search(viaIndirect.identifier, .searchInputs))
        probe("offset.fromPart", n.search(part.identifier, .searchOutputs))
        probe("offset.fromIndirect", n.search(indirect.identifier, .searchOutputs))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_searchInvalidates() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let source = make(a, 1)
        let reader = sum(b, source)
        let outer = sum(a, reader)
        n.attributes = [(source.identifier.rawValue, "source"), (reader.identifier.rawValue, "reader"), (outer.identifier.rawValue, "outer")]
        _ = outer.value
        probe("searchInvalidates", "start")
        probe("searchInvalidates", n.search(source.identifier, .searchOutputs) { b.invalidate() })
        probe("searchInvalidates.after", "\(counts(graph))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_tree() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        a.addChild(b, tag: 3)
        b.addChild(c)
        probe("tree.a", n.tree(a))
        probe("tree.b", n.tree(b))
        probe("tree.ancestor", "a-b \(a.isAncestor(of: b)) a-c \(a.isAncestor(of: c)) c-a \(c.isAncestor(of: a)) a-a \(a.isAncestor(of: a)) a-d \(a.isAncestor(of: d))")
        a.addChild(b)
        probe("tree.twice.a", n.tree(a))
        probe("tree.twice.b", n.tree(b))
        a.removeChild(b)
        probe("tree.removedOnce.a", n.tree(a))
        probe("tree.removedOnce.b", n.tree(b))
        a.removeChild(d)
        probe("tree.removedStranger.a", n.tree(a))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_cycle() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        a.addChild(b)
        probe("cycle", "start")
        b.addChild(a)
        probe("cycle.a", n.tree(a))
        probe("cycle.b", n.tree(b))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_selfChild() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("selfChild", "start")
        a.addChild(a)
        probe("selfChild.a", n.tree(a))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_otherGraphChild() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        let other = Subgraph(graph: Graph())
        n.subgraphs.append((other, "other graph"))
        probe("otherGraphChild", "start")
        a.addChild(other)
        probe("otherGraphChild.a", n.tree(a))
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_index() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        probe("index.symbols", "move \(symbol("AGSubgraphMove") != nil) get \(symbol("AGSubgraphGetIndex") != nil) set \(symbol("AGSubgraphSetIndex") != nil)")
        probe("index.first", "\(String(describing: index(a))) \(String(describing: index(b)))")
        setIndex(a, 7)
        probe("index.set", "\(String(describing: index(a))) \(String(describing: index(b)))")
        b.addChild(a)
        b.addChild(c)
        probe("index.children", "\(n.tree(b)) \(String(describing: index(a))) \(String(describing: index(c)))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_move() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        a.addChild(c, tag: 5)
        b.addChild(c)
        c.addChild(d)
        probe("move.before", "c \(n.tree(c))")
        let e = Subgraph(graph: graph)
        n.subgraphs.append((e, "e"))
        guard move(c, e) else { return probe("move", "no such function") }
        probe("move.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c)) | e \(n.tree(e))")
        var tag: UInt8 = 99
        _ = e.childCount > 0 ? e.child(at: 0, tag: &tag) : nil
        probe("move.tag", tag)
        _ = move(c, nil)
        probe("move.nil", "c \(n.tree(c)) | e \(n.tree(e))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveIntoDescendant() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        a.addChild(b)
        b.addChild(c)
        probe("moveInto", "start")
        _ = move(a, c)
        probe("moveInto.after", "a \(n.tree(a)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_moveToInvalid() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        a.addChild(b)
        c.invalidate()
        probe("moveToInvalid", "start")
        _ = move(b, c)
        probe("moveToInvalid.after", "a \(n.tree(a)) | b \(n.tree(b)) | c \(n.tree(c))")
        withExtendedLifetime((graph, n)) {}
    }

    @Test
    func g_intersects() {
        let graph = Graph()
        var n = Names()
        let a = Subgraph(graph: graph), b = Subgraph(graph: graph), c = Subgraph(graph: graph), d = Subgraph(graph: graph)
        n.subgraphs = [(a, "a"), (b, "b"), (c, "c"), (d, "d")]
        a.addChild(b)
        b.addChild(c)
        let one = AnyAttribute.Flags(rawValue: 1), two = AnyAttribute.Flags(rawValue: 2)
        probe("intersects.empty", "\(a.intersects(flags: one)) none \(a.intersects(flags: []))")
        let value = make(c, 1)
        probe("intersects.unflagged", "\(a.intersects(flags: one)) none \(a.intersects(flags: []))")
        value.flags = one
        probe("intersects.below", "a \(a.intersects(flags: one)) c \(c.intersects(flags: one)) other \(a.intersects(flags: two)) both \(a.intersects(flags: [one, two])) d \(d.intersects(flags: one))")
        value.flags = []
        probe("intersects.cleared", "a \(a.intersects(flags: one)) c \(c.intersects(flags: one))")
        value.flags = one
        b.removeChild(c)
        probe("intersects.removed", "a \(a.intersects(flags: one)) c \(c.intersects(flags: one))")
        withExtendedLifetime((graph, n)) {}
    }
}
