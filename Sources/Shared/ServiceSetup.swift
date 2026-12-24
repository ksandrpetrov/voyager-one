import Foundation

/// Only for removing a previous installation. User sessions never load a job.
enum ServiceSetup {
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

    static func uninstallScript(uid: uid_t) -> String {
        """
        \(preflight(uid))
        \(unload)
        /bin/rm -f "$plist" "$bin"
        """
    }
}
