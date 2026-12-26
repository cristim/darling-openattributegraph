//
//  GraphDescriptionTests.swift
//  OpenAttributeGraphShimsTests

import Foundation
import OpenAttributeGraphShims
import Testing

/// Reads `source`, then calls `body`.
private struct StackStep: Rule {
    let source: Attribute<Int>
    let body: () -> Void

    var value: Int {
        let read = source.value
        body()
        return read
    }
}

private struct StackOuter: Rule {
    static var flags: Flags { [] }

    let inner: Attribute<Int>

    var value: Int { inner.value }
}

private struct StackSelecting: StatefulRule {
    typealias Value = Int

    let first: Attribute<Int>
    let second: Attribute<Int>
    let readsSecond: Attribute<Bool>
    let body: () -> Void

    mutating func updateValue() {
        var sum = first.value
        if readsSecond.value { sum += second.value }
        body()
        value = sum
    }
}

private func line(_ attribute: AnyAttribute, _ types: String) -> String {
    "\(attribute.rawValue) \(types)"
}

/// What `body` writes to the standard output, along with whatever other threads write meanwhile.
private func standardOutput(_ body: () -> Void) -> String {
    let file = tmpfile()!
    defer { fclose(file) }
    fflush(nil)
    let saved = dup(1)
    dup2(fileno(file), 1)
    body()
    fflush(nil)
    dup2(saved, 1)
    close(saved)
    rewind(file)
    var bytes = [UInt8]()
    var byte = fgetc(file)
    while byte != EOF {
        bytes.append(UInt8(byte))
        byte = fgetc(file)
    }
    return String(decoding: bytes, as: UTF8.self)
}

#if canImport(Darwin)
private protocol FrameMarker {}

/// Reads `first`, then `second`, and calls `body` before and after.
private struct FrameRule: StatefulRule, FrameMarker {
    typealias Value = Int

    let first: Attribute<Int>
    let second: Attribute<Int>
    let body: () -> Void

    mutating func updateValue() {
        body()
        let sum = first.value + second.value
        body()
        value = sum
    }
}

private struct FramePair {
    var first: Int
    var second: Int
}

private struct FrameThroughOthers: Rule {
    let offset: Attribute<Int>
    let indirect: IndirectAttribute<Int>
    let body: () -> Void

    var value: Int {
        let sum = offset.value + indirect.wrappedValue
        body()
        return sum
    }
}

private func frame(_ index: Int?, graph: Graph? = nil) -> NSDictionary? {
    var options: [String: Any] = ["format": "stack/frame"]
    if let index { options["frame_index"] = index }
    return Graph.description(graph, options: options as NSDictionary) as? NSDictionary
}

private func keys(_ dictionary: NSDictionary?) -> Set<String> {
    Set(dictionary?.allKeys as? [String] ?? [])
}

private func number(_ dictionary: NSDictionary?, _ key: String) -> Int? {
    (dictionary?[key] as? NSNumber)?.intValue
}

private func inputs(_ dictionary: NSDictionary?) -> [NSDictionary] {
    dictionary?["inputs"] as? [NSDictionary] ?? []
}
#endif

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct GraphDescriptionTests {
    @Test
    func stackDescriptionOutsideAnUpdateIsEmpty() {
        #expect(Graph.stackDescription(maxFrames: 4) == "")
    }

    @Test
    func stackDescriptionListsTheRunningRulesInnermostFirst() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            var texts: [Int: String] = [:]
            var printed = ""
            let input = Attribute(value: 1)
            let inner = Attribute(StackStep(source: input) {
                for limit in [8, 2, 1, 0, -1] {
                    texts[limit] = Graph.stackDescription(maxFrames: limit)
                }
                printed = standardOutput { Graph.printStack(maxFrames: 1) }
            })
            let middle = Attribute(StackOuter(inner: inner))
            let outer = Attribute(StackOuter(inner: middle))
            #expect(outer.value == 1)
            let first = "  #0: \(line(inner.identifier, "StackStep -> Int"))\n" +
                "  -- inputs:\n" +
                "    \(line(input.identifier, "External<Int> -> Int")), changed\n" +
                "  --\n"
            let second = "  #1: \(line(middle.identifier, "StackOuter -> Int"))\n"
            let third = "  #2: \(line(outer.identifier, "StackOuter -> Int"))\n"
            #expect(texts[8] == first + second + third)
            #expect(texts[-1] == first + second + third)
            #expect(texts[2] == first + second)
            #expect(texts[1] == first)
            #expect(texts[0] == first)
            #expect(printed.contains(first + "\n"))
            // Now the outer rules have their inputs brought up to date before they run.
            input.value = 2
            #expect(outer.value == 2)
            #expect(texts[8] == first + second + third)
        }
    }

    @Test
    func stackDescriptionMarksChangedInputsAndKeepsThoseOfTheRunBefore() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            var text = ""
            let first = Attribute(value: 1)
            let second = Attribute(value: 2)
            let flag = Attribute(value: true)
            let rule = Attribute(StackSelecting(first: first, second: second, readsSecond: flag) {
                text = Graph.stackDescription(maxFrames: 1)
            })
            func expected(_ inputs: [(AnyAttribute, String, Bool)]) -> String {
                "  #0: \(line(rule.identifier, "StackSelecting -> Int"))\n  -- inputs:\n" +
                    inputs.map { "    \(line($0.0, "External<\($0.1)> -> \($0.1)"))\($0.2 ? ", changed" : "")\n" }
                    .joined() + "  --\n"
            }
            #expect(rule.value == 3)
            #expect(text == expected([
                (first.identifier, "Int", true), (second.identifier, "Int", true), (flag.identifier, "Bool", true),
            ]))
            first.value = 5
            #expect(rule.value == 7)
            #expect(text == expected([
                (first.identifier, "Int", true), (second.identifier, "Int", false), (flag.identifier, "Bool", false),
            ]))
            flag.value = false
            #expect(rule.value == 5)
            #expect(text == expected([
                (first.identifier, "Int", false), (second.identifier, "Int", false), (flag.identifier, "Bool", true),
            ]))
            first.value = 6
            #expect(rule.value == 6)
            #expect(text == expected([(first.identifier, "Int", true), (flag.identifier, "Bool", false)]))
        }
    }

    @Test
    func stackDescriptionUnderAMainThreadHandlerListsTheCallers() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            var text = ""
            let input = Attribute(value: 1)
            let inner = Attribute(StackStep(source: input) {
                text = Graph.stackDescription(maxFrames: -1)
            })
            let outer = Attribute(StackOuter(inner: inner))
            graph.withMainThreadHandler({ run in runOnAnotherThread(run) }) {
                #expect(outer.value == 1)
            }
            #expect(text.hasSuffix("  --\n  #1: \(line(outer.identifier, "StackOuter -> Int"))\n"))
        }
    }

    #if canImport(Darwin)
    @Test
    func stackFrameDescribesTheRuleAndItsInputs() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            var frames: [NSDictionary?] = []
            let first = Attribute(value: 1)
            let second = Attribute(value: 2)
            let rule = Attribute(FrameRule(first: first, second: second) { frames.append(frame(0, graph: graph)) })
            #expect(rule.value == 3)
            first.value = 5
            #expect(rule.value == 7)
            guard frames.count == 4 else {
                Issue.record("\(frames.count) frames")
                return
            }

            #expect(keys(frames[0]) == ["index", "node-id", "self-type", "value-type"])
            #expect(number(frames[0], "index") == 0)
            #expect(number(frames[0], "node-id") == Int(rule.identifier.rawValue))
            let selfType = frames[0]?["self-type"]
            #expect(selfType as? Any.Type == FrameRule.self)
            #expect(selfType is FrameMarker.Type)
            #expect(frames[0]?["value-type"] as? Any.Type == Int.self)

            let read = inputs(frames[3])
            #expect(read.map { number($0, "id") } ==
                [Int(first.identifier.rawValue), Int(second.identifier.rawValue)])
            #expect(read.map { number($0, "node") } == read.map { number($0, "id") })
            #expect(read.map { $0["changed"] as? Bool } == [true, nil])
            #expect(keys(read.last) == ["id", "node", "self-type", "value-type"])
            #expect(read.first?["self-type"] as? Any.Type == External<Int>.self)
            #expect(read.first?["value-type"] as? Any.Type == Int.self)
        }
    }

    @Test
    func stackFrameNamesTheSourceOfOffsetAndIndirectInputs() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            var description: NSDictionary?
            let pair = Attribute(value: FramePair(first: 1, second: 2))
            let offset = pair[keyPath: \FramePair.second]
            let source = Attribute(value: 3)
            let indirect = IndirectAttribute(source: source)
            let rule = Attribute(FrameThroughOthers(offset: offset, indirect: indirect) { description = frame(0) })
            #expect(rule.value == 5)
            let read = inputs(description)
            #expect(read.map { number($0, "id") } ==
                [Int(offset.identifier.rawValue), Int(indirect.identifier.rawValue)])
            #expect(read.map { number($0, "node") } ==
                [Int(pair.identifier.rawValue), Int(source.identifier.rawValue)])
            #expect(read.map { number($0, "offset") } == [MemoryLayout<Int>.stride, 0])
            withExtendedLifetime(indirect) {}
        }
    }

    @Test
    func stackFrameIsNilOutsideAnUpdateAndEmptyWithoutAFrame() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        subgraph.apply {
            #expect(frame(0) == nil)
            var empty: [NSDictionary?] = []
            var hidden: NSDictionary?
            var outer: NSDictionary?
            let input = Attribute(value: 1)
            let inner = Attribute(StackStep(source: input) {
                empty = [frame(nil), frame(-1), frame(2)]
                outer = frame(1)
                hidden = Graph.withoutUpdate { frame(0) }
            })
            let rule = Attribute(StackOuter(inner: inner))
            #expect(rule.value == 1)
            #expect(empty.map { $0?.count } == [0, 0, 0])
            #expect(number(hidden, "node-id") == Int(inner.identifier.rawValue))
            #expect(number(outer, "index") == 1)
            #expect(number(outer, "node-id") == Int(rule.identifier.rawValue))
            input.value = 2
            #expect(rule.value == 2)
            #expect(number(outer, "node-id") == Int(rule.identifier.rawValue))
            #expect(inputs(outer).map { number($0, "id") } == [Int(inner.identifier.rawValue)])
            #expect(keys(inputs(outer).first) == ["id", "node", "self-type", "value-type"])
        }
    }

    @Test
    func stackFrameOfAnotherGraphAborts() async {
        await #expect(processExitsWith: .signal(SIGABRT)) {
            let graph = Graph()
            Subgraph(graph: graph).apply {
                let rule = Attribute(StackStep(source: Attribute(value: 1)) { _ = frame(0, graph: Graph()) })
                _ = rule.value
            }
        }
    }
    #endif
}
