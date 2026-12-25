//
//  IndirectAttributeTests.swift
//  OpenAttributeGraphShimsTests
//

import OpenAttributeGraphShims
import Testing

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct IndirectAttributeTests {
    @Test
    func detachRestoresInitialSource() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            let fallback = Attribute(value: 7)
            let firstChild = Attribute(value: 41)
            let secondChild = Attribute(value: 67)
            let indirect = IndirectAttribute(source: fallback)
            #expect(indirect.value == 7)

            indirect.source = firstChild
            #expect(indirect.value == 41)

            indirect.identifier.source = .nil
            #expect(indirect.value == 7)

            fallback.value = 11
            #expect(indirect.value == 11)

            indirect.source = secondChild
            #expect(indirect.value == 67)
        }
    }

    @Test
    func resetRestoresTheInitialSource() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        withExtendedLifetime((graph, subgraph)) {
            subgraph.apply {
                let indirect = IndirectAttribute(source: Attribute(value: 7))
                #expect(indirect.attribute.identifier == indirect.identifier)
                indirect.source = Attribute(value: 41)
                #expect(indirect.attribute.value == 41)
                indirect.resetSource()
                #expect(indirect.attribute.value == 7)

                let identifier = __OAGGraphCreateIndirectAttribute3(Attribute(value: 1).identifier, 8)
                let other = Attribute<Int>(identifier: identifier)
                #expect(other.value == 1)
                __OAGGraphSetIndirectAttribute2(identifier, Attribute(value: 2).identifier)
                #expect(other.value == 2)
                __OAGGraphResetIndirectAttribute(identifier)
                #expect(other.value == 1)
            }
        }
    }
}
