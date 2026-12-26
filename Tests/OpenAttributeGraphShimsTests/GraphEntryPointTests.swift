//
//  GraphEntryPointTests.swift
//  OpenAttributeGraphShimsTests

import OpenAttributeGraphShims
import Testing

private struct SeedRule: Rule {
    let seed: Int
    var value: Int { seed }
}

/// Never stores a value.
private struct Silent: StatefulRule {
    typealias Value = Int

    let runs: Runs

    mutating func updateValue() { runs.seen.append([]) }
}

private struct SelfMutating: StatefulRule {
    typealias Value = Int

    var mark = 0
    let source: Attribute<Int>
    let runs: Runs

    mutating func updateValue() {
        value = source.value
        AnyAttribute.current!.mutateBody(as: SelfMutating.self, invalidating: true) { $0.mark += 1 }
        runs.seen.append([AnyAttribute.current!.valueState.contains(.selfModified)])
    }
}

/// Follows `source`, and calls `body` with what it read.
private struct Calling: Rule {
    let source: Attribute<Int>
    let body: (Int) -> Void

    var value: Int {
        let read = source.value
        body(read)
        return read
    }
}

/// Records whether it is marked and counts as modified, and follows `source`.
private struct Following: StatefulRule {
    typealias Value = Int

    var mark = 0
    let source: Attribute<Int>
    let runs: Runs

    mutating func updateValue() {
        runs.seen.append([AnyAttribute.current!.valueState.contains(.selfModified), AnyAttribute.currentWasModified])
        value = source.value
    }
}

private final class Runs {
    /// For each run: whether the body was marked as modified, and whether the rule counted as modified.
    var seen: [[Bool]] = []
    var cancels = false
    var had: [Int?] = []
}

private struct Marked: StatefulRule {
    typealias Value = Int

    var mark = 1
    let runs: Runs

    mutating func updateValue() {
        runs.seen.append([AnyAttribute.current!.valueState.contains(.selfModified), AnyAttribute.currentWasModified])
        value = mark
        if runs.cancels { __OAGGraphCancelUpdate() }
    }
}

private struct Doubled: Rule {
    let source: Attribute<Int>
    var value: Int { source.value * 2 }
}

private struct Counting: StatefulRule {
    typealias Value = Int

    let source: Attribute<Int>
    let runs: Runs

    mutating func updateValue() {
        runs.had.append(hasValue ? value : nil)
        value = source.value
    }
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

    @Test
    func anInvalidatingMutationKeepsTheValueUntilTheNextRun() {
        scene { _, _ in
            let runs = Runs()
            let attribute = Attribute(Marked(runs: runs))
            let reader = Attribute(Doubled(source: attribute))
            #expect(reader.value == 2)
            attribute.mutateBody(as: Marked.self, invalidating: true) { $0.mark = 2 }
            #expect(attribute.valueState.contains([.selfModified, .dirty, .valueExists]))
            #expect(reader.value == 4)
            #expect(runs.seen == [[false, false], [true, true]])
            #expect(!attribute.valueState.contains(.selfModified))
        }
    }

    // GUESS for the reader and the subgraph update: only the mark of such an attribute was measured.
    @Test
    func aMutationOfAnAttributeWithoutAValueStillCountsAsAChange() {
        scene { _, subgraph in
            let input = Attribute(Marked(runs: Runs()))
            let reader = Attribute(SeedRule(seed: 6))
            reader.addInput(input, token: 0)
            #expect(reader.value == 6)
            input.mutateBody(as: Marked.self, invalidating: true) { $0.mark = 2 }
            #expect(reader.valueState.contains(.dirty))

            let runs = Runs()
            let flagged = AnyAttribute.Flags(rawValue: 1)
            let silent = Attribute(Silent(runs: runs))
            silent.flags = flagged
            subgraph.update(flags: flagged)
            silent.mutateBody(as: Silent.self, invalidating: true) { _ in }
            subgraph.update(flags: flagged)
            #expect(runs.seen.count == 2)
        }
    }

    @Test
    func aRunningRuleThatMutatesItsBodyDoesNotRunAgain() {
        scene { _, _ in
            let source = Attribute(value: 1)
            let runs = Runs()
            let attribute = Attribute(SelfMutating(source: source, runs: runs))
            let reader = Attribute(Doubled(source: attribute))
            #expect(reader.value == 2)
            source.value = 2
            #expect(reader.value == 4)
            #expect(!attribute.valueState.contains(.dirty))
            #expect(!attribute.valueState.contains(.selfModified))
            #expect(runs.seen == [[true], [true]])
        }
    }

    @Test
    func anInputThatMutatesItsWaitingReaderModifiesThatRun() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let runs = Runs()
            var reader: Attribute<Int>!
            let source = Attribute(Calling(source: input) { value in
                if value == 2 { reader.mutateBody(as: Following.self, invalidating: true) { $0.mark = 1 } }
            })
            reader = Attribute(Following(source: source, runs: runs))
            #expect(reader.value == 1)
            input.value = 2
            #expect(reader.value == 2)
            #expect(!reader.valueState.contains(.selfModified))
            #expect(!reader.valueState.contains(.dirty))
            #expect(runs.seen == [[false, false], [true, true]])
        }
    }

    // GUESS: macOS was not measured.
    @Test
    func anExternalValueSetAfterAMutationIsNotMarked() {
        scene { _, _ in
            let attribute = Attribute(value: 1)
            attribute.mutateBody(as: External<Int>.self, invalidating: true) { _ in }
            #expect(attribute.valueState.contains(.selfModified))
            _ = attribute.setValue(2)
            #expect(!attribute.valueState.contains(.selfModified))
        }
    }

    @Test
    func aMutationBeforeTheFirstRunMarksItToo() {
        scene { _, _ in
            let runs = Runs()
            let attribute = Attribute(Marked(runs: runs))
            attribute.mutateBody(as: Marked.self, invalidating: true) { $0.mark = 2 }
            #expect(attribute.valueState.contains(.selfModified))
            #expect(attribute.value == 2)
            #expect(runs.seen == [[true, true]])
            #expect(!attribute.valueState.contains(.selfModified))
            attribute.mutateBody(as: Marked.self, invalidating: false) { $0.mark = 3 }
            #expect(!attribute.valueState.contains(.selfModified))
            #expect(!attribute.valueState.contains(.dirty))
        }
    }

    @Test
    func aCancelledRunLeavesTheBodyMarkedUntilTheRuleIsCleaned() {
        scene { _, _ in
            let runs = Runs()
            let attribute = Attribute(Marked(runs: runs))
            #expect(attribute.value == 1)
            attribute.mutateBody(as: Marked.self, invalidating: true) { $0.mark = 2 }
            runs.cancels = true
            #expect(attribute.value == 2)
            #expect(attribute.valueState.contains([.selfModified, .dirty]))
            runs.cancels = false
            // No input changed: the rule is cleaned without running.
            #expect(attribute.value == 2)
            #expect(runs.seen.count == 2)
            #expect(!attribute.valueState.contains(.selfModified))
            #expect(!attribute.valueState.contains(.dirty))
        }
    }

    @Test
    func aStatefulRuleWithAnInitialValueDoesNotRunUntilItIsStale() {
        scene { _, subgraph in
            let runs = Runs()
            let flagged = AnyAttribute.Flags(rawValue: 1)
            let attribute = Attribute(Counting(source: Attribute(value: 1), runs: runs), initialValue: 3)
            attribute.flags = flagged
            subgraph.update(flags: flagged)
            #expect(!attribute.valueState.contains(.dirty))
            #expect(attribute.changedValue() == (3, false))
            #expect(runs.had == [])
            attribute.mutateBody(as: Counting.self, invalidating: true) { _ in }
            #expect(attribute.value == 1)
            #expect(runs.had == [3])
        }
    }

    @Test
    func aRuleWithAnInitialValueIsNewsToItsReader() {
        scene { _, _ in
            let source = Attribute(value: 10)
            let attribute = Attribute(Doubled(source: source), initialValue: 3)
            let reader = Attribute(Doubled(source: attribute))
            #expect(reader.value == 6)
            // It never ran, so it has no input that could make it stale.
            source.value = 20
            #expect(attribute.value == 3)
        }
    }
}
