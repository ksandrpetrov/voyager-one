import Foundation
import CoreGraphics
import AppKit

final class DisplayObserver: NSObject, DisplayProtocol {
    private var changedAt = Monotonic.now()
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            self?.changedAt = Monotonic.now()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    static func externalDisplay() -> Int {
        // Online displays include sleeping and mirrored displays, unlike NSScreen.screens.
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGSessionCopyCurrentDictionary() != nil,
              CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success,
              count < ids.count else { return -1 }
        for display in ids.prefix(Int(count)) {
            guard display != kCGNullDirectDisplay, CGDisplayIsOnline(display) != 0 else { return -1 }
            if CGDisplayIsBuiltin(display) == 0 { return 1 }
        }
        return 0
    }

    func displays(reply: @escaping (Int) -> Void) {
        DispatchQueue.main.async {
            guard Monotonic.now() - self.changedAt > 1 else { reply(-1); return }
            let first = Self.externalDisplay()
            guard first == 0 else { reply(first); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard Monotonic.now() - self.changedAt > 1 else { reply(-1); return }
                reply(Self.externalDisplay())
            }
        }
    }
}

@MainActor
private final class PendingReply {
    var continuation: CheckedContinuation<Snapshot, Error>?
    init(_ continuation: CheckedContinuation<Snapshot, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Snapshot, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
final class SessionController {
    private var connection: NSXPCConnection?
    private let displays = DisplayObserver()

    func close() {
        connection?.invalidate()
        connection = nil
    }

    private func connect() throws -> NSXPCConnection {
        if let connection { return connection }
        let configuration = try Installer.setup()
        let channel = NSXPCConnection(machServiceName: Voyager.service, options: .privileged)
        channel.remoteObjectInterface = NSXPCInterface(with: ServiceProtocol.self)
        channel.exportedInterface = NSXPCInterface(with: DisplayProtocol.self)
        channel.exportedObject = displays
        channel.setCodeSigningRequirement(Voyager.requirement(configuration.serviceHash))
        channel.invalidationHandler = { [weak self, weak channel] in
            Task { @MainActor in
                if self?.connection === channel { self?.connection = nil }
            }
        }
        channel.activate()
        connection = channel
        return channel
    }

    func request(_ command: Command) async throws -> Snapshot {
        let channel = try connect()
        let data = try JSONEncoder().encode(command)
        return try await withCheckedThrowingContinuation { continuation in
            let pending = PendingReply(continuation)
            let failed = VoyagerError("Служба недоступна. Проверьте её в настройках Voyager One.")
            guard let proxy = channel.remoteObjectProxyWithErrorHandler({ _ in
                Task { @MainActor in pending.finish(.failure(failed)) }
            }) as? ServiceProtocol else { pending.finish(.failure(failed)); return }
            proxy.request(data) { response in
                Task { @MainActor in
                    pending.finish(Result { try JSONDecoder().decode(Snapshot.self, from: response) })
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self, weak channel] in
                guard pending.continuation != nil else { return }
                // Only the model knows whether a timed-out status read is still current.
                if command != .status, self?.connection === channel { self?.close() }
                pending.finish(.failure(failed))
            }
        }
    }
}
