//
//  SearchCompatibilityTests.swift
//  OpenAttributeGraphCompatibilityTests

import Testing

private struct SumRule: Rule {
    let inputs: () -> [Attribute<Int>]

    var value: Int {
        inputs().reduce(0) { $0 + $1.wrappedValue }
    }
}

private func make(_ subgraph: Subgraph, _ value: Int) -> Attribute<Int> {
    subgraph.apply { Attribute(value: value) }
}

private func sum(_ subgraph: Subgraph, _ inputs: Attribute<Int>...) -> Attribute<Int> {
    subgraph.apply { Attribute(SumRule { inputs }) }
}

// The attributes the search reports, in order.
private func visited(_ start: AnyAttribute, _ options: SearchOptions, _ body: () -> Void = {}) -> [AnyAttribute] {
    var result: [AnyAttribute] = []
    #expect(!start.breadthFirstSearch(options: options) {
        result.append($0)
        body()
        return false
    })
    return result
}

private let first = AnyAttribute.Flags(rawValue: 1)
private let second = AnyAttribute.Flags(rawValue: 2)

private func children(_ subgraph: Subgraph) -> [ObjectIdentifier] {
    (0 ..< subgraph.childCount).map { ObjectIdentifier(subgraph.child(at: $0, tag: nil)) }
}

private func identifiers(_ subgraphs: Subgraph...) -> [ObjectIdentifier] {
    subgraphs.map(ObjectIdentifier.init)
}

@MainActor
struct SearchCompatibilityTests {
    @Test
    func visitsADiamondBreadthFirstOnce() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let top = make(subgraph, 1)
        let left = sum(subgraph, top)
        let right = sum(subgraph, top)
        let bottom = sum(subgraph, left, right)
        let last = sum(subgraph, bottom)
        // A rule that never ran has read nothing.
        #expect(visited(top.identifier, .searchOutputs) == [top.identifier])
        #expect(last.value == 2)

        let transactions = graph.counter(for: .transactions)
        let ids = [top, left, right, bottom, last].map(\.identifier)
        #expect(visited(ids[0], .searchOutputs) == ids)
        #expect(visited(ids[4], .searchInputs) == [ids[4], ids[3], ids[1], ids[2], ids[0]])
        #expect(visited(ids[1], []) == [ids[1]])
        #expect(visited(ids[1], .traverseGraphContexts) == [ids[1]])
        // Inputs before outputs.
        #expect(visited(ids[1], [.searchInputs, .searchOutputs]) == [ids[1], ids[0], ids[3], ids[2], ids[4]])

        var seen: [AnyAttribute] = []
        #expect(ids[0].breadthFirstSearch(options: .searchOutputs) {
            seen.append($0)
            return $0 == ids[1]
        })
        #expect(seen == [ids[0], ids[1]])
        #expect(graph.counter(for: .transactions) == transactions)
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func ordersInputsByCreationAndOutputsByFirstRead() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let p = make(subgraph, 1)
        let q = make(subgraph, 2)
        let r = make(subgraph, 3)
        let rpq = sum(subgraph, r, p, q)
        let qrp = sum(subgraph, q, r, p)
        #expect(qrp.value == 6)
        #expect(rpq.value == 6)

        let inputs = [rpq, p, q, r].map(\.identifier)
        let outputs = [p, qrp, rpq].map(\.identifier)
        #expect(visited(rpq.identifier, .searchInputs) == inputs)
        #expect(visited(p.identifier, .searchOutputs) == outputs)

        r.value = 9
        #expect(rpq.value == 12)
        #expect(qrp.value == 12)
        #expect(visited(rpq.identifier, .searchInputs) == inputs)
        #expect(visited(p.identifier, .searchOutputs) == outputs)
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func leavesTheGraphContextOnlyWhenAskedTo() {
        let graph = Graph()
        let shared = Graph(shared: graph)
        let subgraph = Subgraph(graph: graph)
        let other = Subgraph(graph: shared)
        let source = make(subgraph, 1)
        let same = sum(subgraph, source)
        let far = sum(other, source)
        let back = sum(subgraph, far)
        #expect(same.value == 1)
        #expect(back.value == 1)

        #expect(visited(source.identifier, .searchOutputs) == [source, same].map(\.identifier))
        #expect(
            visited(source.identifier, [.searchOutputs, .traverseGraphContexts]) ==
                [source, same, far, back].map(\.identifier)
        )
        #expect(visited(back.identifier, .searchInputs) == [back.identifier])
        #expect(
            visited(back.identifier, [.searchInputs, .traverseGraphContexts]) ==
                [back, far, source].map(\.identifier)
        )
        withExtendedLifetime((graph, shared, subgraph, other)) {}
    }

    @Test
    func offsetsStandForTheirSourceAndAnIndirectStartIsNotReported() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let source = make(subgraph, 1)
        let part = subgraph.apply { source.unsafeOffset(at: 0, as: Int.self) }
        let indirect = subgraph.apply { IndirectAttribute(source: source) }
        #expect(visited(indirect.identifier, .searchInputs) == [source.identifier])
        #expect(visited(indirect.identifier, .searchOutputs) == [])

        let viaPart = sum(subgraph, part)
        let viaIndirect = sum(subgraph, indirect.projectedValue)
        #expect(viaPart.value == 1)
        #expect(viaIndirect.value == 1)
        let all = [source, viaPart, viaIndirect].map(\.identifier)
        #expect(visited(source.identifier, .searchOutputs) == all)
        #expect(visited(part.identifier, .searchOutputs) == all)
        #expect(visited(viaPart.identifier, .searchInputs) == [viaPart, source].map(\.identifier))
        #expect(visited(viaIndirect.identifier, .searchInputs) == [viaIndirect, source].map(\.identifier))
        #expect(visited(indirect.identifier, []) == [])
        #expect(visited(indirect.identifier, .searchInputs) == [source.identifier])
        #expect(visited(indirect.identifier, .searchOutputs) == [viaIndirect.identifier])
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func skipsWhatThePredicateInvalidates() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let doomed = Subgraph(graph: graph)
        let source = make(subgraph, 1)
        let reader = sum(doomed, source)
        let outer = sum(subgraph, reader)
        #expect(outer.value == 1)

        // Neither the reader nor what is only reached through it.
        #expect(visited(source.identifier, .searchOutputs) { doomed.invalidate() } == [source.identifier])
        withExtendedLifetime((graph, subgraph, doomed)) {}
    }

    @Test
    func reportsADestroyedStartOnce() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let source = make(subgraph, 1).identifier
        subgraph.invalidate()
        // Which identifier Apple's framework reports here was not measured.
        #expect(visited(source, .searchOutputs).count == 1)
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func acceptsCycles() {
        let graph = Graph()
        let a = Subgraph(graph: graph)
        let b = Subgraph(graph: graph)
        let stranger = Subgraph(graph: graph)
        #expect(a.isAncestor(of: a))
        a.addChild(b)
        b.addChild(a)
        #expect(children(a) == identifiers(b))
        #expect(children(b) == identifiers(a))
        #expect(a.parentCount == 1)
        #expect(a.isAncestor(of: b))
        #expect(!a.isAncestor(of: stranger))

        let source = make(a, 1)
        var runs = 0
        let reader = b.apply {
            Attribute(SumRule {
                runs += 1
                return [source]
            })
        }
        #expect(!a.intersects(flags: first))
        reader.flags = first
        #expect(a.intersects(flags: first))
        a.update(flags: first)
        #expect(runs == 1)

        a.invalidate()
        #expect(!a.isValid)
        #expect(!b.isValid)
        withExtendedLifetime((graph, a, b, stranger)) {}
    }

    @Test
    func acceptsASubgraphAsItsOwnChild() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.addChild(subgraph)
        #expect(children(subgraph) == identifiers(subgraph))
        #expect(subgraph.parentCount == 1)
        subgraph.invalidate()
        #expect(!subgraph.isValid)
        withExtendedLifetime(graph) {}
    }

    @Test
    func removeChildMovesTheLastChildIntoTheGap() {
        let graph = Graph()
        let parent = Subgraph(graph: graph)
        let b = Subgraph(graph: graph)
        let c = Subgraph(graph: graph)
        let d = Subgraph(graph: graph)
        parent.addChild(b)
        parent.addChild(c)
        parent.addChild(d)
        parent.removeChild(b)
        #expect(children(parent) == identifiers(d, c))
        #expect(b.parentCount == 0)
        parent.addChild(b)
        #expect(children(parent) == identifiers(d, c, b))

        let stranger = Subgraph(graph: graph)
        parent.removeChild(stranger)
        #expect(children(parent) == identifiers(d, c, b))
        withExtendedLifetime((graph, parent, b, c, d, stranger)) {}
    }

    @Test
    func invalidationTakesChildrenWithOtherParentsToo() {
        let graph = Graph()
        let a = Subgraph(graph: graph)
        let b = Subgraph(graph: graph)
        let child = Subgraph(graph: graph)
        let other = Subgraph(graph: graph)
        a.addChild(child)
        b.addChild(child)
        b.addChild(other)
        a.invalidate()
        #expect(b.isValid)
        #expect(!child.isValid)
        #expect(children(b) == identifiers(other))
        #expect(a.parentCount == 0)

        // An invalidated subgraph is not adopted.
        b.addChild(child)
        #expect(children(b) == identifiers(other))
        other.invalidate()
        #expect(b.childCount == 0)
        withExtendedLifetime((graph, a, b, child, other)) {}
    }

    @Test
    func intersectsTheFlagsOfTheSubgraphAndBelow() {
        let graph = Graph()
        let parent = Subgraph(graph: graph)
        let child = Subgraph(graph: graph)
        let apart = Subgraph(graph: graph)
        parent.addChild(child)
        #expect(!parent.intersects(flags: first))
        let value = make(child, 1)
        #expect(!parent.intersects(flags: first))

        value.flags = first
        #expect(parent.intersects(flags: first))
        #expect(child.intersects(flags: first))
        #expect(parent.intersects(flags: [first, second]))
        #expect(!parent.intersects(flags: second))
        #expect(!parent.intersects(flags: []))
        #expect(!apart.intersects(flags: first))

        child.invalidate()
        #expect(!child.intersects(flags: first))
        withExtendedLifetime((graph, parent, child, apart)) {}
    }
}
