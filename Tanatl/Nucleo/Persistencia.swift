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
