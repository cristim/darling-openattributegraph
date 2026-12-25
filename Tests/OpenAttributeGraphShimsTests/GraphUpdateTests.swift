//
//  GraphUpdateTests.swift
//  OpenAttributeGraphShimsTests

import Foundation
import OpenAttributeGraphShims
import Testing

private final class Log {
    var runs = 0
}

private struct Pair {
    var first: Int
    var second: Int
}

private struct PairRule: Rule {
    typealias Value = Pair

    let log: Log

    var value: Pair {
        log.runs += 1
        return Pair(first: 1, second: log.runs)
    }
}

// The only strong reference to a graph, which a test drops.
private final class Host {
    var graph: Graph? = Graph()
}

private final class Releaser {
    let host: Host

    init(host: Host) { self.host = host }

    deinit { host.graph = nil }
}

private struct ReleasingRule: Rule {
    typealias Value = Releaser

    let host: Host

    var value: Releaser { Releaser(host: host) }
}

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct GraphUpdateTests {
    private func withGraph(_ body: (Graph) -> Void) {
        let graph = Graph()
        Subgraph(graph: graph).apply { body(graph) }
        withExtendedLifetime(graph) {}
    }

    @Test
    func invalidatingAnOffsetOrIndirectAttributeRunsItsSourceAgain() {
        withGraph { _ in
            let log = Log()
            let rule = Attribute(PairRule(log: log))
            let second = rule[offset: { .of(&$0.second) }]
            let indirect = IndirectAttribute(source: rule)
            #expect(second.value == 1)
            second.invalidateValue()
            #expect(second.value == 2)
            indirect.identifier.invalidateValue()
            #expect(second.value == 3)
        }
    }

    @Test
    func updatingAndPrefetchingRunAStaleRuleWithoutReadingIt() {
        withGraph { _ in
            let log = Log()
            let rule = Attribute(PairRule(log: log))
            rule.updateValue()
            #expect(log.runs == 1)
            #expect(rule.hasValue)
            rule.updateValue()
            #expect(log.runs == 1)
            rule.invalidateValue()
            IndirectAttribute(source: rule).identifier.prefetchValue()
            #expect(log.runs == 2)
        }
    }

    @Test
    func validatingTheRightTypeSucceeds() {
        withGraph { _ in
            let source = Attribute(value: 1)
            source.validate()
            IndirectAttribute(source: source).projectedValue.validate()
        }
    }

    // What would be told of these is gone with the graph. The address sanitizer sees a use of it.
    @Test
    func aReleasedGraphIsToldNothing() {
        let host = Host()
        let subgraph = Subgraph(graph: host.graph!)
        subgraph.apply {
            let source = Attribute(value: 1)
            let offset = Attribute(value: (1, 2))[offset: { .of(&$0.1) }]
            let indirect = IndirectAttribute(source: source)
            let second = Attribute(value: 2)
            host.graph = nil
            offset.invalidateValue()
            indirect.identifier.invalidateValue()
            indirect.source = second
            #expect(indirect.value == 2)
        }
        withExtendedLifetime(subgraph) {}
    }

    @Test
    func aDeinitializerMayReleaseTheGraphOfAnInvalidatedValue() {
        let host = Host()
        let subgraph = Subgraph(graph: host.graph!)
        subgraph.apply {
            let rule = Attribute(ReleasingRule(host: host))
            _ = rule.value
            rule.identifier.invalidateValue()
            #expect(host.graph == nil)
        }
        withExtendedLifetime(subgraph) {}
    }

    #if os(Linux) || os(macOS)
    @Test
    func validatingAnotherTypeAborts() async {
        await #expect(processExitsWith: .signal(SIGABRT)) {
            let graph = Graph()
            withExtendedLifetime(graph) {
                Subgraph(graph: graph).apply {
                    let source = Attribute(value: 1)
                    Attribute<String>(identifier: source.identifier).validate()
                }
            }
        }
    }
    #endif
}
