//
//  OtherThread.swift
//  OpenAttributeGraphShimsTests

import Foundation

/// Runs `run` on a new thread and waits for it. The thread drops its reference before it signals: otherwise
/// `withoutActuallyEscaping` can return while the thread still holds the closure, and traps.
func runOnAnotherThread(_ run: () -> Void) {
    withoutActuallyEscaping(run) { run in
        nonisolated(unsafe) var body: (() -> Void)? = run
        let finished = DispatchSemaphore(value: 0)
        Thread {
            body?()
            body = nil
            finished.signal()
        }.start()
        finished.wait()
    }
}
