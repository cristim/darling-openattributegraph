//
//  ReadRecorderTests.swift
//  OpenAttributeGraphShimsTests

import OpenAttributeGraphShims
import Testing

private final class Log {
    var owner = 0
    var child = 0
    var size = 0
    var changed: [Bool] = []
}

private struct BodyRule: Rule {
    let body: () -> Int

    var value: Int { body() }
}

private struct ChangedRule: StatefulRule {
    typealias Value = Int

    @Attribute var source: Int
    let log: Log

    mutating func updateValue() {
        let (read, changed) = $source.changedValue()
        log.changed.append(changed)
        value = read
    }
}

/// Its first evaluation reads through another rule, which reads the input as this one; later ones read it directly.
private struct LendingRule: StatefulRule {
    typealias Value = Int

    @Attribute var trigger: Int
    @Attribute var input: Int
    let log: Log

    mutating func updateValue() {
        _ = trigger
        if hasValue {
            log.changed.append($input.changedValue().changed)
        } else {
            let lender = attribute.identifier
            let input = $input
            value = Attribute(BodyRule { AnyRuleContext(attribute: lender)[input] }).value
        }
    }
}

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct ReadRecorderTests {
    @Test
    func aReadForARuleThatIsNotRunningLeavesTheChangeForIt() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let log = Log()
            let source = Attribute(value: 1)
            let rule = Attribute(ChangedRule(source: source, log: log))
            let context = AnyRuleContext(attribute: rule.identifier)
            #expect(rule.value == 1)
            #expect(context.changedValue(of: source).changed == false)

            source.value = 2
            #expect(context.changedValue(of: source).changed == true)
            #expect(rule.value == 2)
            #expect(log.changed == [true, true])
        }
        withExtendedLifetime(graph) {}
    }

    @Test
    func aReadForAMissingRuleRecordsNothing() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let source = Attribute(value: 1)
            let child = Subgraph(graph: graph)
            let gone = child.apply { Attribute(value: 0) }
            child.invalidate()
            let reader = Attribute(BodyRule {
                AnyRuleContext(attribute: gone.identifier)[source] + AnyRuleContext(attribute: .nil)[source]
            })
            #expect(reader.value == 2)

            source.value = 5
            #expect(reader.value == 2)
        }
        withExtendedLifetime(graph) {}
    }

    @Test
    func aReadThroughARunningRuleThatIsNotCurrentCountsAsItsRead() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let log = Log()
            let trigger = Attribute(value: 1)
            let input = Attribute(value: 1)
            let rule = Attribute(LendingRule(trigger: trigger, input: input, log: log))
            #expect(rule.value == 1)

            trigger.value = 2
            _ = rule.value
            #expect(log.changed == [false])
        }
        withExtendedLifetime(graph) {}
    }

    @Test
    func aSubgraphUpdateInsideARuleIsNoInput() {
        let graph = Graph()
        Subgraph(graph: graph).apply {
            let log = Log()
            let source = Attribute(value: 1)
            let updated = Subgraph(graph: graph)
            let inner = updated.apply { Attribute(BodyRule {
                log.child += 1
                return source.value
            }) }
            inner.flags = AnyAttribute.Flags(rawValue: 1)
            let outer = Attribute(BodyRule {
                log.owner += 1
                Graph.withoutUpdate { updated.update(flags: AnyAttribute.Flags(rawValue: 1)) }
                return log.owner
            })
            #expect(outer.value == 1)
            #expect(log.child == 1)

            source.value = 2
            #expect(outer.value == 1)
            withExtendedLifetime(updated) {}
        }
        withExtendedLifetime(graph) {}
    }
}
