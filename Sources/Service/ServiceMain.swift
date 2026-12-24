import Foundation
import Darwin

private final class LocalPower: PowerSystem {
    let lease = PowerLease()
    func sleepDisabled() throws -> Bool { try MacPower.disabled() }
    func battery() -> Battery { MacPower.battery() }
    func lidClosed() -> Bool? { MacPower.lidClosed() }

    func allowExternalSleep() throws { try lease.allowExternalSleep() }

    func sleepNow() throws {
        let result: ProcessResult
        do { result = try Tool.run("/usr/bin/pmset", ["sleepnow"]) }
        catch { throw VoyagerError("Не удалось подтвердить запрос на переход в сон.") }
        guard result.status == 0 else { throw VoyagerError("macOS отклонила запрос на переход в сон.") }
    }
}

@main
enum VoyagerOneService {
    static func main() {
        let args = CommandLine.arguments
        guard getuid() == 0, args.count == 3, let uid = uid_t(args[1]), uid != 0,
              Voyager.validHash(args[2]) else { exit(EX_USAGE) }
        umask(0o077)
        let listener = NSXPCListener(machServiceName: Voyager.service)
        listener.setConnectionCodeSigningRequirement(Voyager.requirement(args[2]))
        let power = LocalPower()
        let engine = SessionEngine(system: power, journal: power.lease, clock: Monotonic.now)
        let host = ServiceHost(user: uid, engine: engine)
        listener.delegate = host
        listener.activate()
        withExtendedLifetime((listener, host)) { RunLoop.main.run() }
    }
}
