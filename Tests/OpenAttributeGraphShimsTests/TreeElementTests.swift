//
//  TreeElementTests.swift
//  OpenAttributeGraphShimsTests

import Foundation
import OpenAttributeGraphShims
import Testing

// What the tree of a subgraph records, as measured on macOS 26.7.3 except where marked GUESS. Apple's public headers
// have nothing that reads it. Recording cannot be turned off again, so each test runs in a process of its own.
#if os(Linux) || os(macOS)

private func makeRecordedSubgraph() -> (Graph, Subgraph) {
    Subgraph.setShouldRecordTree()
    let graph = Graph()
    return (graph, Subgraph(graph: graph))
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
                }
                #expect(subgraph.treeRoot?.flags == 5)
            }
            #expect(subgraph.treeRoot == nil)
            withExtendedLifetime((graph, subgraph)) {}
        }
    }
}
#endif
