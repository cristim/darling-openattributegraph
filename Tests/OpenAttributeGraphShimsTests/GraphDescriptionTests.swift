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
}
