import Foundation

/// Builds the two operations that can be submitted to the macOS authorization dialog.
/// Nothing from the UI, a preference file or an incoming XPC command is executable.
struct ServiceSetup {
    let uid: uid_t
    let clientHash: String
    let serviceHash: String
    let embeddedPath: String

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func launchDescription() throws -> Data {
        guard uid != 0, Voyager.validHash(clientHash), Voyager.validHash(serviceHash) else {
            throw VoyagerError("Не удалось проверить подписи Voyager One.")
        }
        let job: [String: Any] = [
            "Label": Voyager.service,
            "AssociatedBundleIdentifiers": [Voyager.identifier],
            "ProgramArguments": [Voyager.executable, String(uid), clientHash],
            "MachServices": [Voyager.service: true],
            "ProcessType": "Background",
            "UserName": "root"
        ]
        return try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
    }

    private static func preflight(_ uid: uid_t) -> String {
        """
        set -eu
        cd /
        umask 022
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        bin='\(Voyager.executable)'
        plist='\(Voyager.plist)'
        job='system/\(Voyager.service)'
        marker='\(Voyager.legacyJournal)'
        session='\(SessionRecord.url.path)'
        for dir in /Library/PrivilegedHelperTools /Library/LaunchDaemons; do
          [ ! -L "$dir" ] || exit 64
          if [ -e "$dir" ]; then
            [ -d "$dir" ] && [ "$(/usr/bin/stat -f %u "$dir")" = 0 ] || exit 64
          fi
        done
        for target in "$bin" "$plist" "$session"; do
          [ ! -L "$target" ] || exit 64
          if [ -e "$target" ]; then
            [ -f "$target" ] && [ "$(/usr/bin/stat -f %u "$target")" = 0 ] || exit 64
          fi
        done
        if [ -e "$bin" ] && [ ! -e "$plist" ]; then exit 65; fi
        if [ -e "$plist" ]; then
          [ "$(/usr/bin/plutil -extract Label raw -o - "$plist")" = '\(Voyager.service)' ] || exit 65
          [ "$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$plist")" = "$bin" ] || exit 65
          [ "$(/usr/bin/plutil -extract ProgramArguments.1 raw -o - "$plist")" = '\(uid)' ] || { echo 'VO_OTHER_USER' >&2; exit 65; }
        fi
        [ ! -e "$marker" ] || { echo 'VO_SESSION' >&2; exit 66; }
        exec 8>>"$session"
        /usr/bin/lockf -s -t 0 8 || { echo 'VO_SESSION' >&2; exit 66; }
        """
    }

    private static let unload = """
    if /bin/launchctl print "$job" >/dev/null 2>&1; then
      /bin/launchctl bootout "$job"
    fi
    if [ -e "$marker" ]; then
      /bin/launchctl bootstrap system "$plist" || :
      echo 'VO_SESSION' >&2
      exit 66
    fi
    """

    func installScript() throws -> String {
        let data = try launchDescription()
        guard embeddedPath.hasPrefix("/"), !embeddedPath.contains("\n"), !embeddedPath.contains("\r"),
              !embeddedPath.utf8.contains(0) else {
            throw VoyagerError("Некорректный путь приложения.")
        }
        return """
        \(Self.preflight(uid))
        stage=$(/usr/bin/mktemp -d /private/var/tmp/VoyagerOne.XXXXXXXX)
        replacing=0
        cleanup() {
          if [ "$replacing" = 1 ]; then
            /bin/launchctl bootout "$job" 2>/dev/null || :
            /bin/rm -f "$bin" "$plist"
            if [ -f "$stage/old.service" ]; then /bin/mv "$stage/old.service" "$bin"; fi
            if [ -f "$stage/old.plist" ]; then
              /bin/mv "$stage/old.plist" "$plist"
              /bin/launchctl bootstrap system "$plist" || :
            fi
          fi
          /bin/rm -f "$stage/payload" "$stage/service" "$stage/job.plist" "$stage/old.service" "$stage/old.plist"
          /bin/rmdir "$stage"
        }
        trap cleanup EXIT
        # install(1) also copies download metadata. The app's approval does not
        # apply to a separate quarantined daemon. Install only the Mach-O bytes
        # from the private staging directory and verify the exact file we move.
        /usr/bin/install -o root -g wheel -m 600 \(Self.quoted(embeddedPath)) "$stage/payload"
        /bin/cat "$stage/payload" > "$stage/service"
        /usr/sbin/chown root:wheel "$stage/service"
        /bin/chmod 755 "$stage/service"
        /usr/bin/codesign --verify --strict --architecture "$(/usr/bin/uname -m)" -R \(Self.quoted("=" + Voyager.requirement(serviceHash))) "$stage/service"
        /usr/bin/printf '%s' '\(data.base64EncodedString())' | /usr/bin/base64 -D > "$stage/job.plist"
        /usr/bin/plutil -lint "$stage/job.plist" >/dev/null
        /usr/sbin/chown root:wheel "$stage/job.plist"
        /bin/chmod 644 "$stage/job.plist"
        if [ ! -d /Library/PrivilegedHelperTools ]; then
          /usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
        fi
        if [ -f "$bin" ]; then /bin/cp -p "$bin" "$stage/old.service"; fi
        if [ -f "$plist" ]; then /bin/cp -p "$plist" "$stage/old.plist"; fi
        \(Self.unload)
        replacing=1
        /bin/mv -f "$stage/service" "$bin"
        /bin/mv -f "$stage/job.plist" "$plist"
        /bin/launchctl bootstrap system "$plist"
        /bin/launchctl print "$job" >/dev/null
        replacing=0
        """
    }

    static func uninstallScript(uid: uid_t) -> String {
        """
        \(preflight(uid))
        \(unload)
        /bin/rm -f "$plist" "$bin"
        """
    }
}
