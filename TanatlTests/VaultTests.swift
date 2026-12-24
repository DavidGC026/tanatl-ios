import XCTest
@testable import Tanatl

/// Written by the Kotlin code of Tanatl for Android with invented data.
private let androidBackup = """
VEFOQVRMVjFDiAGR+i2kCb4EXTED8AhNi7q9zpV8Z8PWeoOTUfCJW+Z2IvRuiRteZGQ0bFc5nPvwNUi9Ye/BODmmiH4nZALzhCYhg94RJO5cZ4
5cEWkRZcqfVlp8yWHNIaMVaC8QXX3KudjF+euJPUf3YUoAzf1pOl7DNhee1P8h7abVfx7Cz/X74lWrTkPhZCz7puM2SKhfkquyI/Hq9evs0F2C
hHXodYexlYqmKvUDBJpv0dgg6crvx4QcrVbOlHjy6E7kny4nGq074/gFLZqEz96bBVifH0XcFHaz+pL74ZbxCUD8P1k7aX6zigMCFCTbnYi5NM
MM7JzhUSY/Bs3ofNiwcLOvYJOMAv1rk3Uc5TCVWTqU3z/d0hx1QDiIoAPN8xW5lN2LpFtv9fAGWWeHJRVDLk8eZROwPmcH51qK2/09Rqpf9gYB
fqfckT+VWWLL8FTus1YlFkY5vgAT4sXke9nmluto77PR9mJYI+XroGOiI/yF/toZ5lJS5a/hWp+BU9qUQc5SIUemyjPR6WEl9gl4q/wEGDQuUi
GjqumD/eH4Cgf4moCKnTpIS6xi1Kn2gp+q0+PXt+T6cF4w8jCoqdP6sIxxepY4JFyWV0hLWQJRc0nc4rf1lOap6CEAhTvaHnh7dsITnMfZ1OEJ
faC6H+yV7qO0spmnLYww/YI+cbkKUnoE5ubYA+HadflilXiWYuoUywGMarVBpG6VTRrhS9gP2X8d7qMQmMjxXjuGyQDSmUCrZJ63b9VXKCS8Ox
D5tUN07s7Yn/ErHcmr8Dpo0UZwfg1cEps/LaV2IOFaFQZ8MXlc9EPibEeGKKJfW6evpHjaKwg5xyIoHJmD4GcCLAQvL2YMbxFrDzCWmQYV+nFD
udPUOmPAOCYFuwdsXgQVk+ssikAKHUMD4J2eTsAQMx39oHmZi2ixMezZEQEMTs/GJG4ER7pSdbb2qmGYEH3dKw3Y6/MJFTXKqkK/cyDTMrbRz0
aKmeyTp6w/im5xdnpkv8WUEu+dGNLPzqdUlszohNrMYjlqg9Keq5RNJmVztgoSkFz1hUxvKJnbZ2M2MY3YoWIekPaD5EABOQJXUG5ZhwWEposT
lBTngAiAw9VMm/F+sDmRaBCnD4PALZkBS4k+9kysaaTJPfDvUW05nuXRxpxYCKwInCpFOsgOmWhG4RBXJOa6VIBWQFGP8obVZUBRiJl3Xxm5D+
7XpwXlnL785NtokAdMw79ARWvzaIkKPMq4H48wbzW8b8UiZ0ymvuq9vCLBn203g9z9Y5/roynErEhl4Wd64NcyEdH5ViD9Yfr0thPss3nGv8CM
rOmKzNb0tgU+D26ZPzUDZ6fAaOizgvw39Tn3lbzE6Je3rTceRKGNsLPuZyZ+gMQ0VWxhAWWnGZu30T1EjGCHR/i+pEqb0G6fijxmOjDK/f8Fwz
C7wd6dn67ohcj1g5nhBn5qucwR7WJjwqazDy0nokkJZvt+8fr7Qi8k9vKTCnMdSVrl+O+4i+ZjaTznfuB8S/r6Qpsplu0YrsrSzxZxLZq8J3gg
FszEin+DMwN0PL9LUmyue3weHRZbZbbSpr7O/K0tCvoqcbullqpG+9mb/OWaoyoYS5AXYvvK+IrKPDbC4TLhXXyWgNFl22d38/mPxR7JbGcRVC
GogtQAy4xtsxvxGzUyscQMqvLrJ/wWN+yrj8eOJcf/eqneartm0XKJ4n5lMZ8PTy/M9i5Rn6bKrVbSGhCoSe/IZm384MrxlE3ovg5Jbigrxx0I
QRilJcT3SNXwv04tY37r
"""

final class VaultTests: XCTestCase {
    private func content() -> VaultContent {
        VaultContent(keys: [VaultKey(name: "Llave", publicLine: "ssh-ed25519 AAAA", text: "TEXTO", phrase: "")],
                     snippets: [Snippet(name: "Disco", command: "df -h\ndu", run: true)],
                     hosts: [newId(): HostSettings(group: "Casa", startup: "ls", persistent: true, desktop: "clave vnc")],
                     servers: [Server(label: "Casa", address: "sftp://192.168.1.20", user: "ana", password: "ñandú 🦆")])
    }

    func testReadsAndroidBackup() throws {
        let file = try XCTUnwrap(Data(base64Encoded: androidBackup, options: .ignoreUnknownCharacters))
        let vault = try VaultBackup.open(file, password: "respaldo de ejemplo ñ")
        XCTAssertEqual(vault.servers.map(\.label), ["Servidor de ejemplo", "Con llave"])
        let first = vault.servers[0]
        XCTAssertEqual(first.address, "sftp://servidor.ejemplo:2222/srv/datos")
        XCTAssertEqual(first.place?.port, 2222)
        XCTAssertEqual(first.password, "contraseña de ejemplo")
        XCTAssertEqual(first.mount, ["fotos"])
        XCTAssertEqual(first.fingerprint, "SHA256:" + String(repeating: "a", count: 43))
        XCTAssertEqual(vault.servers[1].privateKey, vault.keys[0].text)
        XCTAssertEqual(vault.uses(vault.keys[0]), 1)
        XCTAssertEqual(vault.snippets.first?.command, "df -h\ndu -sh ~")
        XCTAssertEqual(vault.host(first.id), HostSettings(group: "Casa", startup: "tmux new -A -s tanatl"))
        XCTAssertEqual(vault.tunnels.map(\.kind), [.local, .dynamic])
        // Everything survives a trip through the iPhone, also what this version does not show.
        XCTAssertEqual(try VaultBackup.open(VaultBackup.seal(vault, password: "otra contraseña"), password: "otra contraseña"), vault)
    }

    func testRejectsWrongFiles() throws {
        var file = try VaultBackup.seal(content(), password: "contraseña larga")
        func text(_ data: Data, _ password: String) -> String? {
            do { _ = try VaultBackup.open(data, password: password); return nil } catch { return (error as? Problem)?.text }
        }
        XCTAssertNil(text(file, "contraseña larga"))
        XCTAssertEqual(text(file, "contraseña larg"), "La contraseña no es correcta o el respaldo está dañado.")
        XCTAssertEqual(text(Data("hola".utf8), ""), "El archivo no es un respaldo de la bóveda de Tanatl.")
        file[file.count - 20] ^= 1
        XCTAssertEqual(text(file, "contraseña larga"), "La contraseña no es correcta o el respaldo está dañado.")
        XCTAssertThrowsError(try VaultBackup.seal(content(), password: "corta"))
    }

    func testDecodingChecksEverything() throws {
        let good = content()
        XCTAssertEqual(try VaultCodec.decode(VaultCodec.encode(good)), good)
        func rejects(_ change: (inout VaultContent) -> Void, line: UInt = #line) {
            var bad = good
            change(&bad)
            XCTAssertThrowsError(try VaultCodec.decode(VaultCodec.encode(bad)), line: line)
        }
        rejects { $0.servers[0].address = "https://192.168.1.20" }
        rejects { $0.servers[0].provider = "SMB" }
        rejects { $0.servers[0].id = "otro" }
        rejects { $0.servers[0].label = String(repeating: "a", count: 81) }
        rejects { $0.snippets[0].command = "\u{1b}[31m" }
        rejects { $0.keys[0].name = "a\u{202E}b" }
        rejects { $0.snippets = Array(repeating: $0.snippets[0], count: 1001) }
    }

    func testMergeOnlyAdds() {
        var mine = content(), other = content()
        other.servers[0].id = mine.servers[0].id
        other.servers[0].label = "Otro nombre"
        other.servers.append(Server(label: "Nuevo", address: "sftp://10.0.0.2", user: "ana", password: "x"))
        mine.hosts[mine.servers[0].id] = HostSettings(group: "Mío")
        other.hosts[mine.servers[0].id] = HostSettings(group: "Ajeno")
        let all = mine.merged(other)
        XCTAssertEqual(all.servers.map(\.label), ["Casa", "Nuevo"])
        XCTAssertEqual(all.host(mine.servers[0].id).group, "Mío")
        XCTAssertEqual(all.keys.count, 1, "La misma llave pública no se repite")
        XCTAssertEqual(all.snippets.count, 2)
    }

    func testAKeyOfAnotherComputerWaitsInTheVault() throws {
        let laptop = try SshKey.create(name: "Laptop")
        let other = VaultKey(name: "Mi laptop", publicLine: try PublicSshKey("\(laptop.publicLine) ana@laptop").publicLine, text: "", phrase: "")
        XCTAssertTrue(other.isForeign)
        XCTAssertFalse(laptop.isForeign)
        XCTAssertEqual(other.line, "\(laptop.publicLine) Mi-laptop")
        XCTAssertEqual(other.fingerprint, try PublicSshKey(laptop.line).fingerprint)
        // It needs no server, and a server with a password does not count as one that uses it.
        var vault = VaultContent(servers: [Server(label: "Casa", address: "sftp://10.0.0.1", user: "ana", password: "x")])
        try vault.add(other)
        XCTAssertEqual(vault.uses(other), 0)
        XCTAssertEqual(try VaultCodec.decode(VaultCodec.encode(vault)), vault)

        func repeated(_ content: VaultContent, _ key: VaultKey) -> String {
            var content = content
            do { try content.add(key) } catch { return (error as? Problem)?.text ?? "\(error)" }
            return "aceptada"
        }
        XCTAssertEqual(repeated(vault, VaultKey(name: "Otra vez", publicLine: laptop.publicLine, text: "", phrase: "")), "Esta llave ya está en la bóveda.")
        // Its private key completes the same entry. A .pub file never takes the place of a private key.
        let before = vault
        try vault.add(laptop)
        XCTAssertEqual(vault.keys.map(\.id), [other.id])
        XCTAssertEqual(vault.keys.map(\.text), [laptop.text])
        XCTAssertEqual(repeated(vault, other), "Esta llave ya está en la bóveda.")
        for merged in [before.merged(VaultContent(keys: [laptop])), VaultContent(keys: [laptop]).merged(before)] {
            XCTAssertEqual(merged.keys.map(\.text), [laptop.text])
        }
    }

    func testAddresses() throws {
        func read(_ text: String) -> String? { (try? SshAddress(text)).map { "\($0.host) \($0.port) \($0.path)" } }
        XCTAssertEqual(read("192.168.1.20"), "192.168.1.20 22 ")
        XCTAssertEqual(read(" SSH://equipo.local:2222/srv/a b@c "), "equipo.local 2222 /srv/a b@c")
        XCTAssertEqual(read("[fe80::1]:2200"), "fe80::1 2200 ")
        XCTAssertEqual(read("fd00::5"), "fd00::5 22 ")
        for wrong in ["", "ana@equipo", "equipo:0", "equipo:70000", "equipo:", "equipo:22x", "equi po", "300.1.1.1", "https://equipo", "-a", "equipo?x", "a_b"] {
            XCTAssertNil(read(wrong), wrong)
        }
        XCTAssertEqual(try SshAddress("[fd00::5]:22/a").text, "sftp://[fd00::5]/a")
        XCTAssertEqual(try SshAddress("equipo:2222").short, "equipo:2222")
        for local in ["192.168.1.2", "10.0.0.1", "172.16.0.1", "nas", "nas.local", "fe80::1"] { XCTAssertTrue(try SshAddress(local).isLocal, local) }
        for far in ["172.32.0.1", "ejemplo.com", "2001:db8::1"] { XCTAssertFalse(try SshAddress(far).isLocal, far) }
    }
}
