//
//  SearchTests.swift
//  OpenAttributeGraphShimsTests

import OpenAttributeGraphShims
import Testing

// Adds up whatever `inputs` returns at the time of the evaluation.
private struct SumRule: Rule {
    let inputs: () -> [Attribute<Int>]

    var value: Int {
        inputs().reduce(0) { $0 + $1.wrappedValue }
    }
}

private func sum(_ inputs: Attribute<Int>...) -> Attribute<Int> {
    Attribute(SumRule { inputs })
}

private func visited(
    _ start: AnyAttribute,
    _ options: SearchOptions,
    _ body: (AnyAttribute) -> Void = { _ in }
) -> [AnyAttribute] {
    var result: [AnyAttribute] = []
    #expect(!start.breadthFirstSearch(options: options) {
        result.append($0)
        body($0)
        return false
    })
    return result
}

// What the framework on Apple platforms was not measured for.
@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct SearchTests {
    @Test
    func goesNoFurtherFromWhatThePredicateInvalidates() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let source = subgraph.apply { Attribute(value: 1) }
        let reader = subgraph.apply { sum(source) }
        #expect(reader.value == 1)

        var readDuringSearch = 0
        let result = visited(source.identifier, .searchOutputs) { _ in
            subgraph.invalidate()
            // Still usable while the predicate runs.
            readDuringSearch = source.value
        }
        #expect(result == [source.identifier])
        #expect(readDuringSearch == 1)
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func goesNoFurtherFromWhatIsInvalidatedInARunningRule() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let doomed = Subgraph(graph: graph)
        let source = doomed.apply { Attribute(value: 1) }
        let reader = subgraph.apply { sum(source) }
        #expect(reader.value == 1)

        // Not destroyed before the rule ends.
        var seen: [AnyAttribute] = []
        let searching = subgraph.apply {
            Attribute(SumRule {
                seen = visited(source.identifier, .searchOutputs) { _ in doomed.invalidate() }
                return []
            })
        }
        #expect(searching.value == 0)
        #expect(seen == [source.identifier])
        withExtendedLifetime((graph, subgraph, doomed)) {}
    }

    @Test
    func followsTheInputsAsThePredicateLeftThem() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            let first = Attribute(value: 1)
            let second = Attribute(value: 2)
            let useSecond = Attribute(value: 0)
            let reader = Attribute(SumRule { useSecond.wrappedValue == 0 ? [first] : [second] })
            #expect(reader.value == 1)

            let result = visited(reader.identifier, .searchInputs) {
                guard $0 == reader.identifier else { return }
                useSecond.value = 1
                #expect(reader.value == 2)
            }
            #expect(result == [reader, second, useSecond].map(\.identifier))
            #expect(visited(first.identifier, .searchOutputs) == [first.identifier])

            // An added input counts although the rule does not read it.
            reader.identifier.addInput(first.identifier, token: 0)
            #expect(visited(first.identifier, .searchOutputs) == [first.identifier, reader.identifier])
        }
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func visitsASourceReadTwiceAtItsFirstPlace() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            let p = Attribute(value: 1)
            let q = Attribute(value: 2)
            let indirect = IndirectAttribute(source: p)
            let reader = sum(indirect.projectedValue, q, p)
            #expect(reader.value == 4)
            #expect(visited(reader.identifier, .searchInputs) == [reader, p, q].map(\.identifier))
        }
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func followsWhatARunningRuleReadBefore() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            let source = Attribute(value: 1)
            var runs = 0
            var inputs: [AnyAttribute] = []
            let reader = Attribute(SumRule {
                runs += 1
                // In the second run, before anything is read in it.
                if runs == 2 {
                    inputs = visited(AnyAttribute.current!, .searchInputs)
                }
                return [source]
            })
            #expect(reader.value == 1)
            source.value = 2
            #expect(reader.value == 2)
            #expect(inputs == [reader, source].map(\.identifier))
        }
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func mayBeSearchedAgainFromThePredicate() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            let source = Attribute(value: 1)
            let reader = sum(source)
            #expect(reader.value == 1)

            var inner: [[AnyAttribute]] = []
            let outer = visited(source.identifier, .searchOutputs) {
                inner.append(visited($0, .searchInputs))
            }
            #expect(outer == [source.identifier, reader.identifier])
            #expect(inner == [[source.identifier], [reader.identifier, source.identifier]])
        }
        withExtendedLifetime((graph, subgraph)) {}
    }

    @Test
    func reportsNothingForTheNilAttribute() {
        #expect(visited(.nil, [.searchInputs, .searchOutputs]) == [])
    }

    @Test
    func goesThroughManyAttributes() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            let source = Attribute(value: 1)
            var chain = [source]
            for _ in 0 ..< 2000 {
                chain.append(sum(chain[chain.count - 1]))
                #expect(chain[chain.count - 1].value == 1)
            }
            #expect(visited(source.identifier, .searchOutputs) == chain.map(\.identifier))
        }
        withExtendedLifetime((graph, subgraph)) {}
    }
}
