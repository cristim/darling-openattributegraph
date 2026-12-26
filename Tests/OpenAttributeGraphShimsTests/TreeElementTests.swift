//
//  TreeElementTests.swift
//  OpenAttributeGraphShimsTests

import Foundation
import OpenAttributeGraphShims
import Testing

// What the tree of a subgraph records, as measured on macOS 26.7.3 except where marked GUESS. Apple's public headers
// have nothing that reads it. Recording cannot be turned off again, so each test runs in a process of its own.
#if os(Linux) || os(macOS)

private struct Making: Rule {
    typealias Value = Int

    let made: (Attribute<Int>) -> Void

    var value: Int {
        made(Attribute(value: 0))
        return 0
    }
}

private func makeRecordedSubgraph() -> (Graph, Subgraph) {
    Subgraph.setShouldRecordTree()
    let graph = Graph()
    return (graph, Subgraph(graph: graph))
}

private func flags(_ elements: some Sequence<TreeElement>) -> [UInt32] {
    elements.map(\.flags)
}

@Suite(.enabled(if: attributeGraphVendor == .oag))
struct TreeElementTests {
    @Test
    func aSubgraphStartsWithAnElement() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            let root = try #require(subgraph.treeRoot)
            #expect(root._value == .nil)
            #expect(root.type == nil)
            #expect(root.flags == 0)
            #expect(root.parent == nil)
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    @Test
    func onlyTheSwiftCallsAskWhetherToRecord() async {
        await #expect(processExitsWith: .success) {
            unsetenv("OAG_TREE")
            let graph = Graph()
            let subgraph = Subgraph(graph: graph)
            #expect(subgraph.treeRoot == nil)
            subgraph.apply {
                let value = Attribute(value: 1)
                Subgraph.beginTreeElement(value: value, flags: 0)
                #expect(subgraph.treeRoot == nil)
                __OAGSubgraphBeginTreeElement(value.identifier, Metadata(Int.self), 3)
                #expect(subgraph.treeRoot?.flags == 3)
                #expect(subgraph.treeRoot?.parent == nil)
            }
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    @Test
    func theCurrentElementIsTheRoot() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            subgraph.apply {
                let value = Attribute(value: 1)
                let other = Attribute(value: "")
                Subgraph.beginTreeElement(value: value, flags: 0xffff_fff1)
                let outer = subgraph.treeRoot
                #expect(outer?._value == value.identifier)
                #expect(outer?.type == Metadata(Int.self))
                #expect(outer?.flags == 0xffff_fff1)
                #expect(outer?.parent?.flags == 0)
                Subgraph.beginTreeElement(value: other, flags: 2)
                #expect(subgraph.treeRoot?.parent?.flags == 0xffff_fff1)
                // The attribute passed to the end is not looked at.
                Subgraph.endTreeElement(value: value)
                #expect(subgraph.treeRoot?.flags == 0xffff_fff1)
                Subgraph.endTreeElement(value: other)
                #expect(subgraph.treeRoot?._value == .nil)
                Subgraph.endTreeElement(value: value)
                #expect(subgraph.treeRoot?._value == .nil)
            }
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    // The exit status is the check.
    @Test
    func nothingHappensWithoutACurrentSubgraph() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            let value = subgraph.apply { Attribute(value: 1) }
            Subgraph.current = nil
            Subgraph.beginTreeElement(value: value, flags: 1)
            Subgraph.endTreeElement(value: value)
            #expect(subgraph.treeRoot?.flags == 0)
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    @Test
    func anInvalidatedSubgraphForgetsItsElements() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            let element = subgraph.apply {
                Subgraph.beginTreeElement(value: Attribute(value: 1), flags: 5)
                return subgraph.treeRoot!
            }
            subgraph.invalidate()
            #expect(subgraph.treeRoot == nil)
            #expect(element._value == .nil)
            #expect(element.type == nil)
            #expect(element.flags == 0)
            #expect(element.parent == nil)
            subgraph.apply {
                Subgraph.beginTreeElement(value: Attribute(value: 2), flags: 6)
                #expect(subgraph.treeRoot == nil)
            }
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    @Test
    func aDeferralKeepsTheElementsAndGoesOnRecording() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            let value = subgraph.apply {
                let value = Attribute(value: 1)
                Subgraph.beginTreeElement(value: value, flags: 5)
                return value
            }
            graph.withoutSubgraphInvalidation {
                subgraph.invalidate()
                #expect(subgraph.treeRoot?.flags == 5)
                subgraph.apply {
                    Subgraph.beginTreeElement(value: value, flags: 6)
                    #expect(subgraph.treeRoot?.flags == 6)
                    #expect(subgraph.treeRoot?.parent?.flags == 5)
                    Subgraph.endTreeElement(value: value)
                    #expect(flags(subgraph.treeRoot!.children) == [6])
                }
                #expect(subgraph.treeRoot?.flags == 5)
            }
            #expect(subgraph.treeRoot == nil)
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    // The record of a released subgraph stays while the deferral lasts, and its address is free for another one.
    @Test
    func aSubgraphAtAReusedAddressStartsItsOwnTree() async {
        await #expect(processExitsWith: .success) {
            Subgraph.setShouldRecordTree()
            let graph = Graph()
            var released: Subgraph? = Subgraph(graph: graph)
            let element = released!.apply {
                Subgraph.beginTreeElement(value: Attribute(value: 1), flags: 5)
                return released!.treeRoot!
            }
            var made: [Subgraph] = []
            graph.withoutSubgraphInvalidation {
                released = nil
                #expect(element.flags == 5)
                // Enough for the allocator to hand out the released address again; only then can this fail.
                made = (0 ..< 1000).map { _ in Subgraph(graph: graph) }
                #expect(made.allSatisfy { $0.treeRoot?.parent == nil && $0.treeRoot?.flags == 0 })
            }
            #expect(element.flags == 0)
            #expect(made.allSatisfy { $0.treeRoot != nil })
            withExtendedLifetime(graph) {}
        }
    }

    @Test
    func childrenAreListedNewestFirst() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            subgraph.apply {
                let value = Attribute(value: 1)
                for number: UInt32 in [1, 2] {
                    Subgraph.beginTreeElement(value: value, flags: number)
                    Subgraph.endTreeElement(value: value)
                }
                let root = subgraph.treeRoot!
                #expect(root.value == nil)
                #expect(flags(root.children) == [2, 1])
                #expect(flags(root.localChildren) == [2, 1])

                // GUESS: also before the first step.
                var later = root.children
                Subgraph.beginTreeElement(value: value, flags: 3)
                #expect(subgraph.treeRoot?.value == value.identifier)
                #expect(later.next()?.flags == 2)
                #expect(later.next()?.flags == 1)
                #expect(later.next() == nil)
                #expect(later.next() == nil)
                #expect(flags(root.children) == [3, 2, 1])
                Subgraph.endTreeElement(value: value)

                // An iterator of a destroyed record lists nothing.
                let kept = root.children
                subgraph.invalidate()
                #expect(flags(kept) == [])
                #expect(flags(root.children) == [])
            }
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    @Test
    func valuesAreListedNewestFirstWithACopyOfTheKey() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            subgraph.apply {
                let value = Attribute(value: 1)
                let text = Attribute(value: "")
                // Outside any element begun here: on the one the subgraph started with.
                Subgraph.addTreeValue(value, forKey: "outside", flags: 0)
                let top = subgraph.treeRoot!
                Subgraph.beginTreeElement(value: value, flags: 0)
                let element = subgraph.treeRoot!
                let key = strdup("key")!
                Subgraph.addTreeValue(value, forKey: key, flags: 0xffff_fff2)
                key.pointee = CChar(UInt8(ascii: "X"))
                free(key)
                Subgraph.addTreeValue(text, forKey: "", flags: 1)
                // GUESS: a later value is not listed.
                var later = element.values
                Subgraph.addTreeValue(text, forKey: "", flags: 1)
                __OAGSubgraphAddTreeValue(.nil, Metadata(Int.self), nil, 2)

                let values = Array(element.values)
                #expect(values.map(\.flags) == [2, 1, 1, 0xffff_fff2])
                #expect(values.map { $0.key.map { String(cString: $0) } } == [nil, "", "", "key"])
                #expect(values.map(\.value) == [.nil, text.identifier, text.identifier, value.identifier])
                #expect(values.last?.type == Metadata(Int.self))
                #expect(values.dropFirst().first?.type == Metadata(String.self))
                #expect(Array(top.values).map(\.flags) == [0])
                #expect(later.next()?.flags == 1)
                #expect(later.next()?.flags == 0xffff_fff2)
                #expect(later.next() == nil)
                #expect(later.next() == nil)

                subgraph.invalidate()
                #expect(Array(element.values).isEmpty)
                #expect(values[3].key == nil)
                #expect(values[3].value == .nil)
                #expect(values[3].type == nil)
                #expect(values[3].flags == 0)
            }
            withExtendedLifetime((graph, subgraph)) {}
        }
    }

    @Test
    func nodesAreTheAttributesMadeInTheElementOldestFirst() async {
        await #expect(processExitsWith: .success) {
            let (graph, subgraph) = makeRecordedSubgraph()
            subgraph.apply {
                let before = Attribute(value: 0)
                Subgraph.beginTreeElement(value: before, flags: 0)
                let element = subgraph.treeRoot!
                let first = Attribute(value: 1)
                var inner: Attribute<Int>?
                let rule = Attribute(Making { inner = $0 })
                _ = rule.value
                let offset = first.unsafeOffset(at: 0, as: Int.self)
                let indirect = IndirectAttribute(source: first)
                var later = element.nodes
                let soFar = Array(IteratorSequence(AnyIterator { later.next() }))
                let last = Attribute(value: 2)
                #expect(later.next() == last.identifier)
                #expect(later.next() == nil)
                Subgraph.endTreeElement(value: before)
                let after = Attribute(value: 3)

                let nodes = [first.identifier, rule.identifier, inner!.identifier, last.identifier]
                #expect(Array(element.nodes) == nodes)
                #expect(Array(subgraph.treeRoot!.nodes) == [before.identifier, after.identifier])
                #expect(soFar == Array(nodes.dropLast()))

                // A destroyed attribute stays listed, in the record of another subgraph too.
                let other = Subgraph(graph: graph)
                let gone = other.apply { Attribute(value: 4) }
                let kept = other.treeRoot!
                graph.withoutSubgraphInvalidation {
                    other.invalidate()
                    let more = other.apply { Attribute(value: 5) }
                    #expect(Array(kept.nodes) == [gone.identifier, more.identifier])
                }
                #expect(Array(kept.nodes).isEmpty)
                withExtendedLifetime((offset, indirect, other)) {}
            }
            withExtendedLifetime((graph, subgraph)) {}
        }
    }
}
#endif
