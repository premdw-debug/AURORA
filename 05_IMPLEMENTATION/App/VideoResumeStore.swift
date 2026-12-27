//
//  VideoResumeStore.swift
//  AURORA
//

import AppKit
import AuroraCore
import AuroraDatabase
import AuroraIndexing
import CoreGraphics
import FileAccessService
import Foundation
import MediaImageEngine
import MediaVideoEngine
import Observation
import SwiftUI
import UniformTypeIdentifiers

extension LibMPVEngine: StreamRecordingEngine {
    func setMPVProperty(_ name: String, value: String) -> Bool {
        setPropertyString(name, value: value)
    }
}

/// Lightweight JSON store remembering playback position for local videos > 30s.
@MainActor
final class VideoResumeStore {
    static let shared = VideoResumeStore()

    private let fileURL: URL
    private var positions: [String: Double] = [:]
    /// Serial, so writes land in order without blocking a video switch.
    private let writeQueue = DispatchQueue(label: "aurora.video-resume", qos: .utility)

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("AURORA", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("video-resume.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data)
        {
            self.positions = decoded
        }
    }

    func clearHistory() {
        positions.removeAll()
        persist()
    }

    func position(for url: URL) -> Double? {
        guard !UserDefaults.standard.bool(forKey: "aurora.disableResume"), url.isFileURL else { return nil }
        let saved = positions[url.standardizedFileURL.path]
        guard let saved, saved > 10 else { return nil }
        return saved
    }

    func save(url: URL, position: Double, duration: Double) {
        guard !UserDefaults.standard.bool(forKey: "aurora.disableResume"), url.isFileURL, duration > 30 else { return }
        let key = url.standardizedFileURL.path
        if position > 10 && position < (duration - 15) {
            positions[key] = position
        } else {
            positions.removeValue(forKey: key)
        }
        persist()
    }

    private func persist() {
        let snapshot = self.positions
        let destination = self.fileURL
        writeQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    /// Waits for pending writes. Call before the app exits.
    func flush() {
        writeQueue.sync {}
    }
}
