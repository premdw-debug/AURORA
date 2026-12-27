import CoreServices
import Foundation

/// Watches one or more folder roots via CoreServices `FSEvents` and coalesces burst
/// filesystem changes into a single debounced callback on a background serial queue.
public final class FSEventsWatcher: @unchecked Sendable {
    public typealias ChangeHandler = @Sendable ([String]) -> Void

    private let paths: [String]
    private let debounceInterval: TimeInterval
    private let queue: DispatchQueue
    private let handler: ChangeHandler

    private var stream: FSEventStreamRef?
    private var pendingPaths: Set<String> = []
    private var debounceWorkItem: DispatchWorkItem?
    private var isStopped = false

    public init(
        paths: [String],
        debounceInterval: TimeInterval = 0.5,
        handler: @escaping ChangeHandler
    ) {
        self.paths = Array(Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })).sorted()
        self.debounceInterval = max(0.05, debounceInterval)
        self.queue = DispatchQueue(label: "local.aurora.fsevents", qos: .utility)
        self.handler = handler
    }

    deinit {
        stop()
    }

    /// Starts observing the configured paths. Safe to call once.
    public func start() {
        queue.sync {
            guard stream == nil, !isStopped, !paths.isEmpty else { return }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
                guard let info = clientCallBackInfo else { return }
                let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
                let pathsPointer = unsafeBitCast(eventPaths, to: CFArray.self)
                var changed: [String] = []
                changed.reserveCapacity(numEvents)
                for index in 0..<numEvents {
                    if let raw = CFArrayGetValueAtIndex(pathsPointer, index) {
                        let cfString = unsafeBitCast(raw, to: CFString.self)
                        changed.append(cfString as String)
                    }
                }
                watcher.enqueue(changed)
            }

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagIgnoreSelf
                    | kFSEventStreamCreateFlagNoDefer
            )

            guard let createdStream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                paths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                debounceInterval,
                flags
            ) else {
                return
            }

            self.stream = createdStream
            FSEventStreamSetDispatchQueue(createdStream, queue)
            FSEventStreamStart(createdStream)
        }
    }

    /// Stops and invalidates the underlying `FSEventStream`. Safe to call multiple times.
    public func stop() {
        queue.sync {
            isStopped = true
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            pendingPaths.removeAll()
            guard let existing = stream else { return }
            stream = nil
            FSEventStreamStop(existing)
            FSEventStreamInvalidate(existing)
            FSEventStreamRelease(existing)
        }
    }

    private func enqueue(_ changedPaths: [String]) {
        guard !isStopped, !changedPaths.isEmpty else { return }
        for path in changedPaths {
            pendingPaths.insert(path)
        }
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            let snapshot = Array(self.pendingPaths).sorted()
            self.pendingPaths.removeAll()
            guard !snapshot.isEmpty else { return }
            self.handler(snapshot)
        }
        debounceWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }
}
