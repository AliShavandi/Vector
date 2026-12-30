//
//  TestSupport.swift
//  VectorTests
//
//  Created by Ali Shavandi on 2026-10-30.
//

import AppKit
@testable import Vector

/// Deterministic RNG so randomized failures reproduce.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A viewport in an offscreen window, so layout and scrolling behave as on screen.
@MainActor
func viewportInWindow() -> (EditorViewport, EditorTextView, NSWindow) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let viewport = EditorViewport(frame: window.contentView!.bounds)
    viewport.autoresizingMask = [.width, .height]
    window.contentView!.addSubview(viewport)
    let textView = (viewport.subviews.first as! NSScrollView).documentView as! EditorTextView
    return (viewport, textView, window)
}
