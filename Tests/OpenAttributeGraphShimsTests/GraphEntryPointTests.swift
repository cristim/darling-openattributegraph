//
//  GraphEntryPointTests.swift
//  OpenAttributeGraphShimsTests

import OpenAttributeGraphShims
import Testing

private struct SeedRule: Rule {
    let seed: Int
    var value: Int { seed }
}

private struct Visitor: AttributeBodyVisitor {
    var seen: [String] = []
    var seed: Int?

    mutating func visit<Body: _AttributeBody>(body: UnsafePointer<Body>) {
        seen.append("\(Body.self)")
        if Body.self == SeedRule.self { seed = UnsafeRawPointer(body).load(as: SeedRule.self).seed }
    }
}

@_silgen_name("OAGGraphCreateAttribute")
private func createAttribute(index: Int, body: UnsafeRawPointer, value: UnsafeRawPointer?) -> AnyAttribute

private struct ClosureStorage {
    var thunk: UnsafeRawPointer
    var context: UnsafeRawPointer?
}

@_silgen_name("OAGRetainClosure")
private func retainClosure(_ body: @escaping () -> Void) -> ClosureStorage

@_silgen_name("OAGReleaseClosure")
private func releaseClosure(_ closure: ClosureStorage)

private final class Token {}

/// A graph and an applied subgraph.
private func scene(_ body: (Graph, Subgraph) -> Void) {
    let graph = Graph()
    let subgraph = Subgraph(graph: graph)
    subgraph.apply { body(graph, subgraph) }
    withExtendedLifetime((graph, subgraph)) {}
}

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag), .serialized)
struct GraphEntryPointTests {
    @Test
    func aRetainedClosureLivesUntilItIsReleased() {
        weak var token: Token?
        let storage: ClosureStorage
        do {
            let held = Token()
            token = held
            storage = retainClosure { _ = held }
        }
        #expect(token != nil)
        releaseClosure(storage)
        #expect(token == nil)
    }

    @Test
    func visitBodyGivesTheVisitorTheBodyOfARuleAndOfAnExternal() {
        scene { _, _ in
            var visitor = Visitor()
            Attribute(SeedRule(seed: 6)).visitBody(&visitor)
            Attribute(value: 6).identifier.visitBody(&visitor)
            #expect(visitor.seen == ["SeedRule", "External<Int>"])
            #expect(visitor.seed == 6)
        }
    }

    @Test
    func visitBodyAbortsForADestroyedAttribute() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            scene { graph, _ in
                let child = Subgraph(graph: graph)
                let attribute = child.apply { Attribute(SeedRule(seed: 6)) }
                child.invalidate()
                var visitor = Visitor()
                attribute.visitBody(&visitor)
            }
        }
        let message = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(message.contains("no body to visit"))
    }

    // macOS aborts for both: neither has a body of its own.
    @Test
    func visitBodyAbortsForAnOffsetAttribute() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            scene { _, _ in
                var visitor = Visitor()
                Attribute(value: (1, 2)).unsafeOffset(at: 8, as: Int.self).visitBody(&visitor)
            }
        }
        let message = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(message.contains("no body to visit"))
    }

    @Test
    func visitBodyAbortsForAnIndirectAttribute() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            scene { _, _ in
                var visitor = Visitor()
                IndirectAttribute(source: Attribute(value: 6)).identifier.visitBody(&visitor)
            }
        }
        let message = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(message.contains("no body to visit"))
    }

    @Test
    func anInitializerWithoutACurrentSubgraphNamesTheBodyType() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            let graph = Graph()
            Subgraph.current = nil
            _ = Attribute(value: 1)
            withExtendedLifetime(graph) {}
        }
        let message = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        #expect(message.contains("with no subgraph: External<Int>"))
    }

    @Test
    func creatingAnAttributeWithoutACurrentSubgraphAborts() async {
        await #expect(processExitsWith: .failure) {
            Subgraph.current = nil
            // An even index is the metadata of the value type.
            let index = unsafeBitCast(Int.self as Any.Type, to: Int.self)
            withUnsafePointer(to: 1) { _ = createAttribute(index: index, body: $0, value: $0) }
        }
    }

    @Test
    func creatingAnIndirectAttributeWithoutACurrentSubgraphAborts() async {
        await #expect(processExitsWith: .failure) {
            scene { _, _ in
                let source = Attribute(value: 1)
                Subgraph.current = nil
                _ = IndirectAttribute(source: source)
            }
        }
    }
}
