import Foundation

/// A tmux session keeps the programs of a tab running on the server while the connection is lost.
enum Tmux {
    enum Found: Equatable {
        case running, ready
        /// Holds the command that installs it, or nothing when the server has no package manager that Tanatl knows.
        case missing(String)
    }

    /// The first tab uses the same name as «tmux new -A -s tanatl», so a computer can open the same session.
    static func name(_ number: Int) -> String { number == 1 ? "tanatl" : "tanatl-\(number)" }

    /// Homebrew and other managers add their folders only to login shells.
    private static let folders = #"PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/opt/local/bin:$HOME/.local/bin""#
    private static let managers = [("apt-get", "apt install tmux"), ("dnf", "dnf install tmux"), ("yum", "yum install tmux"),
                                   ("pacman", "pacman -S tmux"), ("apk", "apk add tmux"), ("zypper", "zypper install tmux"),
                                   ("brew", "brew install tmux"), ("pkg", "pkg install tmux")]

    /// A script for `sh`. Its exit status says what the server has.
    static func probe(_ name: String) -> String {
        """
        \(folders)
        if command -v tmux >/dev/null 2>&1; then
          tmux has-session -t '=\(name)' >/dev/null 2>&1 && exit 10
          exit 11
        fi
        n=20
        if [ "$(id -u)" = 0 ] || ! command -v sudo >/dev/null 2>&1; then n=40; fi
        for m in \(managers.map(\.0).joined(separator: " ")); do
          n=$((n + 1))
          command -v $m >/dev/null 2>&1 && exit $n
        done
        exit 20

        """
    }

    /// A script for `sh` that waits until the shell of a session is free again. It ends with 0 when a program ended, with 12 when none was
    /// running and with 13 without the session. Two checks in a row avoid the moment between two commands of a list.
    static func watch(_ name: String) -> String {
        """
        \(folders)
        pid=$(tmux display-message -p -t '=\(name):' '#{pane_pid}' 2>/dev/null) && [ -n "$pid" ] || exit 13
        free() {
          kill -0 "$pid" 2>/dev/null || return 0
          if [ -r "/proc/$pid/stat" ] && read -r s < "/proc/$pid/stat"; then
            set -- ${s##*) }
            set -- "$1" "$3" "$6"
          else
            set -- $(ps -o state= -o pgid= -o tpgid= -p "$pid" 2>/dev/null)
          fi
          case $1 in R*) return 1 ;; esac
          [ "$2" = "$3" ]
        }
        if free; then sleep 1; free && exit 12; fi
        n=0
        while :; do
          sleep 2
          if free; then sleep 2; free && exit 0; fi
          n=$((n + 1))
          [ $((n % 30)) = 0 ] && { echo . || exit 1; }
        done

        """
    }

    static func found(_ status: Int) -> Found {
        if status == 10 { return .running }
        if status == 11 { return .ready }
        let root = status > 40, place = status - (root ? 41 : 21)
        guard managers.indices.contains(place) else { return .missing("") }
        return .missing((root || managers[place].0 == "brew" ? "" : "sudo ") + managers[place].1)
    }

    /// Opens the session or returns to it. One line without single quotes inside, so any login shell can run it.
    static func command(_ name: String) -> String {
        "exec sh -c 'p=$PATH; \(folders); t=$(command -v tmux); PATH=$p; exec \"$t\" -u new-session -A -s \(name) \";\" set mouse on'"
    }

    /// A command that opens its own tmux or screen would put one inside the other.
    static func opensAnother(_ command: String) -> Bool {
        let words = command.split(whereSeparator: \.isWhitespace)
        let program = words.first == "exec" ? words.dropFirst().first : words.first
        return ["tmux", "screen", "byobu", "zellij"].contains(String(program ?? ""))
    }
}
