// Copyright (C) 2026 Darling contributors
//
//  FindInBothTests.swift
//  UtilitiesTests

import Testing
import Utilities

/// Counts comparisons, not time.
@Suite("Search in two lists")
struct FindInBothTests {
    /// Every owner reads input 0, and owner 0 reads every other input: one lookup each, as in an update of the graph.
    private func comparisons(for count: Int) -> Int {
        let records = util.FindInBothTestHelper.create(count, count)
        defer { util.FindInBothTestHelper.destroy(records) }
        for index in 1 ..< count {
            #expect(records.find(0, index))
            #expect(records.find(index, 0))
        }
        return records.comparisons()
    }

    @Test("A lookup costs the same with many readers and many inputs")
    @available(iOS 16.4, *)
    func costOfLookups() {
        // One list has one record in every lookup: at most two comparisons, however long the other one is.
        #expect(comparisons(for: 100) <= 4 * 99)
        #expect(comparisons(for: 2000) <= 4 * 1999)
    }

    @Test("A record that is not there ends with the shorter list")
    @available(iOS 16.4, *)
    func costOfAMiss() {
        let records = util.FindInBothTestHelper.create(1000, 1000)
        defer { util.FindInBothTestHelper.destroy(records) }
        // Both lists have a record, but not a common one.
        #expect(!records.find(5, 7))
        #expect(records.comparisons() == 2)
        // The two long lists have none in common.
        #expect(!records.find(0, 0))
        #expect(records.comparisons() == 2 + 2 * 999)
    }

    @Test("Empty lists")
    @available(iOS 16.4, *)
    func empty() {
        let records = util.FindInBothTestHelper.create(1, 1)
        defer { util.FindInBothTestHelper.destroy(records) }
        #expect(!records.find(0, 0))
        #expect(records.comparisons() == 0)
    }
}
