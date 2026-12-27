//
//  AppContainer+Organization.swift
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

extension AppContainer {
    // MARK: - Phase 5 Organization (Collections, Smart Collections, Tags, Safe File Ops & Non-Destructive Editing)

    func setReviewFlag(_ flag: ReviewFlag?, for item: MediaLibraryItem) {
        guard item.kind == .photo, let id = item.mediaID, let database,
              !selectedDestination.isProtectedVault, !isProtectedLibraryURL(item.url) else { return }
        // Changing the flag may remove the current photo from the active smart collection.
        let leavesFilter = (selectedSmartCollection == .picks && flag != .pick)
            || (selectedSmartCollection == .rejected && flag != .reject)
        do {
            try database.setReviewFlag(flag, mediaID: id)
            if leavesFilter && activePhotoURL == item.url && activeMediaKind == .photo { returnToGrid() }
            reviewFlags[id] = flag
            if leavesFilter { pruneSelectionToVisible() }
        } catch { lastErrorMessage = "Unable to update the review flag." }
    }

    func reloadOrganizationMetadata() {
        guard let db = database else {
            collections = []
            tags = []
            reviewFlags = [:]
            return
        }
        // Cleared before publishing `collections`, so the re-render reads fresh membership.
        collectionIDsCache.removeAll(keepingCapacity: true)
        collections = (try? db.fetchCollections()) ?? []
        reviewFlags = (try? db.reviewFlags()) ?? [:]
        tags = (try? db.fetchTags()) ?? []
        refreshActiveOrgFilters()
    }

    func refreshActiveOrgFilters() {
        guard let db = database else {
            collectionMemberURLs = nil
            tagMemberURLs = nil
            return
        }
        if let cid = selectedCollectionID,
           let ids = try? db.fetchMediaIDs(inCollection: cid),
           let records = try? db.fetchMediaItems(ids: ids, includeMissing: false)
        {
            collectionMemberURLs = Set(records.map { URL(fileURLWithPath: $0.canonicalPath).standardizedFileURL })
        } else {
            collectionMemberURLs = nil
        }

        if let tagName = selectedTagName,
           let ids = try? db.fetchMediaIDs(withTag: tagName),
           let records = try? db.fetchMediaItems(ids: ids, includeMissing: false)
        {
            tagMemberURLs = Set(records.map { URL(fileURLWithPath: $0.canonicalPath).standardizedFileURL })
        } else {
            tagMemberURLs = nil
        }
    }

    func clearOrganizationFilters() {
        if selectedCollectionID != nil { selectedCollectionID = nil }
        if selectedSmartCollection != nil { selectedSmartCollection = nil }
        if selectedTagName != nil { selectedTagName = nil }
        if selectedFolderFilterID != nil { selectedFolderFilterID = nil }
        if collectionMemberURLs != nil { collectionMemberURLs = nil }
        if tagMemberURLs != nil { tagMemberURLs = nil }
    }

    func selectCollectionFilter(_ id: Int64) {
        selectedFolderFilterID = nil
        selectedSmartCollection = nil
        selectedTagName = nil
        selectedCollectionID = id
        selectedDestination = .allMedia
        activeMediaKind = nil
        refreshActiveOrgFilters()
    }

    func selectSmartCollectionFilter(_ kind: SmartCollectionKind) {
        selectedFolderFilterID = nil
        selectedCollectionID = nil
        selectedTagName = nil
        selectedSmartCollection = kind
        selectedDestination = .allMedia
        activeMediaKind = nil
        refreshActiveOrgFilters()
    }

    func selectTagFilter(_ name: String) {
        selectedFolderFilterID = nil
        selectedCollectionID = nil
        selectedSmartCollection = nil
        selectedTagName = name
        selectedDestination = .allMedia
        activeMediaKind = nil
        refreshActiveOrgFilters()
    }

    func createCollection(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let db = database else { return }
        do {
            _ = try db.createCollection(name: trimmed)
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func renameCollection(id: Int64, name: String) {
        guard let db = database else { return }
        do {
            try db.renameCollection(id: id, name: name)
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteCollection(id: Int64) {
        guard let db = database else { return }
        do {
            try db.deleteCollection(id: id)
            if selectedCollectionID == id {
                selectedCollectionID = nil
                collectionMemberURLs = nil
            }
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func addMedia(url: URL, toCollection collectionID: Int64) {
        guard let db = database, let mediaID = mediaRecordsByURL[url.standardizedFileURL]?.id else { return }
        do {
            try db.addMedia(mediaID, toCollection: collectionID)
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func removeMedia(url: URL, fromCollection collectionID: Int64) {
        guard let db = database, let mediaID = mediaRecordsByURL[url.standardizedFileURL]?.id else { return }
        do {
            try db.removeMedia(mediaID, fromCollection: collectionID)
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Context menus are built while tiles render, so this must not hit SQLite every time.
    func collectionIDs(for url: URL) -> Set<Int64> {
        _ = collections // Membership changes always republish `collections`.
        guard let db = database, let mediaID = mediaRecordsByURL[url.standardizedFileURL]?.id else { return [] }
        if let cached = collectionIDsCache[mediaID] { return cached }
        guard let ids = try? db.fetchCollectionIDs(forMedia: mediaID) else { return [] }
        let result = Set(ids)
        collectionIDsCache[mediaID] = result
        return result
    }

    func tags(for url: URL) -> [String] {
        guard let db = database, let mediaID = mediaRecordsByURL[url.standardizedFileURL]?.id else { return [] }
        return (try? db.fetchTags(forMedia: mediaID)) ?? []
    }

    func addTag(_ rawName: String, toMedia url: URL) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let db = database,
              let mediaID = mediaRecordsByURL[url.standardizedFileURL]?.id
        else { return }
        do {
            try db.addTag(trimmed, toMedia: mediaID)
            tagInputText = ""
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func removeTag(_ name: String, fromMedia url: URL) {
        guard let db = database, let mediaID = mediaRecordsByURL[url.standardizedFileURL]?.id else { return }
        do {
            try db.removeTag(name, fromMedia: mediaID)
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteTag(id: Int64) {
        guard let db = database else { return }
        let removedName = tags.first(where: { $0.id == id })?.name
        do {
            try db.deleteTag(id: id)
            if let removedName, selectedTagName == removedName {
                selectedTagName = nil
                tagMemberURLs = nil
            }
            reloadOrganizationMetadata()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}
