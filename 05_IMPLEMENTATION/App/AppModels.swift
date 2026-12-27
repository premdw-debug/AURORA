//
//  AppModels.swift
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

/// Top-level sidebar navigation destinations for the application shell.
enum SidebarDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
    case home
    case allMedia
    case photos
    case videos
    case openedFiles
    case favorites
    case hidden
    case recentlyDeleted

    var id: String { rawValue }

    var isProtectedVault: Bool {
        self == .hidden || self == .recentlyDeleted
    }

    var systemImage: String {
        switch self {
        case .home:
            return "house"
        case .allMedia:
            return "photo.stack"
        case .photos:
            return "photo.on.rectangle"
        case .videos:
            return "film"
        case .openedFiles:
            return "tray.and.arrow.down"
        case .favorites:
            return "heart"
        case .hidden:
            return "eye.slash"
        case .recentlyDeleted:
            return "trash"
        }
    }

    var titleKey: String.LocalizationValue {
        switch self {
        case .home:
            return "sidebar.home"
        case .allMedia:
            return "sidebar.all_media"
        case .photos:
            return "sidebar.photos"
        case .videos:
            return "sidebar.videos"
        case .openedFiles:
            return "sidebar.opened_files"
        case .favorites:
            return "sidebar.favorites"
        case .hidden:
            return "sidebar.hidden"
        case .recentlyDeleted:
            return "sidebar.recently_deleted"
        }
    }

    var emptyTitleKey: String.LocalizationValue {
        switch self {
        case .home:
            return "empty.home.title"
        case .allMedia:
            return "empty.all_media.title"
        case .photos:
            return "empty.photos.title"
        case .videos:
            return "empty.videos.title"
        case .openedFiles:
            return "empty.opened_files.title"
        case .favorites:
            return "empty.favorites.title"
        case .hidden:
            return "empty.hidden.title"
        case .recentlyDeleted:
            return "empty.recently_deleted.title"
        }
    }

    var emptyMessageKey: String.LocalizationValue {
        switch self {
        case .home:
            return "empty.home.message"
        case .allMedia:
            return "empty.all_media.message"
        case .photos:
            return "empty.photos.message"
        case .videos:
            return "empty.videos.message"
        case .openedFiles:
            return "empty.opened_files.message"
        case .favorites:
            return "empty.favorites.message"
        case .hidden:
            return "empty.hidden.message"
        case .recentlyDeleted:
            return "empty.recently_deleted.message"
        }
    }
}

/// Transition style used during photo slideshow playback.
enum SlideshowTransition: String, CaseIterable, Identifiable, Sendable {
    case crossfade
    case slide
    case none

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .crossfade: return "Crossfade"
        case .slide: return "Slide"
        case .none: return "Cut (None)"
        }
    }
}
