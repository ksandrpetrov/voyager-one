import Foundation
import IOKit.ps

private final class Endpoint: NSObject, ServiceProtocol {
    let id: UUID
    weak var host: ServiceHost?

    init(host: ServiceHost, id: UUID) { self.host = host; self.id = id }

    func request(_ bytes: Data, reply: @escaping (Data) -> Void) {
        guard bytes.count <= 1024, let command = try? JSONDecoder().decode(Command.self, from: bytes)
        else { reply(Data()); return }
        DispatchQueue.main.async {
            guard let host = self.host, host.clients[self.id] != nil else { reply(Data()); return }
            let state = host.request(command, client: self.id)
            reply((try? JSONEncoder().encode(state)) ?? Data())
        }
    }
}

// Mutable session state is confined to one serial queue. The local app uses
// a private queue. Legacy XPC callbacks and their connection table use main.
final class ServiceHost: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let engine: SessionEngine
    fileprivate private(set) var clients = [UUID: NSXPCConnection]()
    private let user: uid_t
    private let records: [URL]
    private let queue: DispatchQueue
    private let timer: DispatchSourceTimer
    private let displays: DisplayProtocol?
    private let localClient = UUID()
    private var batterySource: CFRunLoopSource?

    init(user: uid_t, engine: SessionEngine, displays: DisplayProtocol? = nil,
         queue: DispatchQueue = .main, records: [URL] = [SessionRecord.url]) {
        self.records = records
        self.displays = displays
        self.queue = queue
        self.timer = DispatchSource.makeTimerSource(queue: queue)
        self.engine = engine
        self.user = user
        super.init()
        timer.setEventHandler { [weak self] in self?.check() }
        timer.activate()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let service = Unmanaged<ServiceHost>.fromOpaque(context).takeUnretainedValue()
            service.queue.async { [weak service] in
                guard let service, service.engine.nextCheck != nil else { return }
                service.check()
            }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            batterySource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        schedule()
    }

    deinit {
        if let batterySource { CFRunLoopSourceInvalidate(batterySource) }
        timer.cancel()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard displays == nil, user != 0, connection.effectiveUserIdentifier == user else { return false }
        let id = UUID()
        connection.exportedInterface = NSXPCInterface(with: ServiceProtocol.self)
        connection.exportedObject = Endpoint(host: self, id: id)
        connection.remoteObjectInterface = NSXPCInterface(with: DisplayProtocol.self)
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.clients.removeValue(forKey: id)
                self?.engine.disconnected(id)
                self?.schedule()
            }
        }
        DispatchQueue.main.async {
            self.clients[id] = connection
            self.engine.connected()
            connection.activate()
        }
        return true
    }

    // The app uses one local client. An administrator dialog must never block
    // the main thread or let a second command overtake the pending request.
    func submit(_ command: Command) async -> Snapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.request(command, client: self.localClient))
            }
        }
    }

    func request(_ command: Command, client: UUID) -> Snapshot {
        // Edits belong to the running session. A late timer callback must
        // not let an expired session accept a new cutoff or duration.
        switch command {
        case .status: check()
        case .threshold, .changeDuration, .changeLidBehavior:
            if engine.deadlinePassed { check() }
        default: break
        }
        let previousLid = engine.activeLidBehavior
        var state = engine.handle(command, client: client)
        let switchingLid: Bool
        if case .changeLidBehavior(let target) = command {
            switchingLid = previousLid != target && state.mode == .active && state.lidBehavior == target
        } else {
            switchingLid = false
        }
        let commandError = state.commandError(for: command)
        let appliedLevel = state.mode == .active ? state.threshold : nil
        if command != .status, state.mode == .active, !switchingLid {
            check()
            state = engine.handle(.status, client: client)
        }
        if let pending = engine.confirmReply(&state, client: client, switchingLid: switchingLid) {
            checkDisplays(pending)
        }
        schedule()
        // The new cutoff may have ended this very session. A pending
        // restore must not erase the acknowledgement in the owner's reply.
        if case .threshold(let level, _) = command, appliedLevel == level,
           commandError == nil, state.mode == .recovering {
            state.threshold = level
        }
        if state.error == nil { state.error = commandError }
        if case .changeLidBehavior = command, state.mode == .normal, state.error == nil {
            // A power read can outlast the remaining time. No live session
            // confirmed this choice, so keep the previous user preference.
            state.error = state.message ?? "Сеанс уже завершён."
        }
        for record in records { SessionRecord.annotate(&state, at: record) }
        return state
    }

    private func schedule() {
        guard let delay = engine.nextCheck else { timer.schedule(deadline: .distantFuture); return }
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(100))
    }

    func check() {
        defer { schedule() }
        if let pending = engine.check() { checkDisplays(pending) }
    }

    private func checkDisplays(_ check: SessionEngine.SleepCheck) {
        let finish: (Int) -> Void = { [weak self] result in
            self?.queue.async { [weak self] in
                self?.engine.complete(check, noExternalDisplay: result == 0 ? true : (result == 1 ? false : nil))
            }
        }
        if let displays {
            displays.displays(reply: finish)
        } else if let proxy = clients[check.client]?.remoteObjectProxyWithErrorHandler({ _ in finish(-1) }) as? DisplayProtocol {
            proxy.displays(reply: finish)
        } else {
            finish(-1)
            return
        }
        queue.asyncAfter(deadline: .now() + 2) { finish(-1) }
    }
}
