// Self tests of the shared sources that need no app and no network. Run by tools/check.sh.
import Foundation

@main
enum SharedSelfTest {
    nonisolated(unsafe) static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        if !ok { failures += 1; print("FAIL: \(what)") }
    }

    static func main() {
        // Versions
        check(UpdateCore.isNewer("26.10.10", than: "26.10.9"), "26.10.10 > 26.10.9")
        check(!UpdateCore.isNewer("1.7", than: "1.7.0"), "1.7 == 1.7.0")
        check(!UpdateCore.isNewer("26.11.1", than: "26.11.2"), "26.11.1 < 26.11.2")

        // Release JSON: tag with and without "v", invalid tags rejected
        check((try? GitHubRelease(json: ["tag_name": "v26.10.4"]))?.version == "26.10.4", "v tag stripped")
        check((try? GitHubRelease(json: ["tag_name": "26.11.3"]))?.version == "26.11.3", "bare tag")
        check((try? GitHubRelease(json: ["tag_name": "26.11.3b1"])) == nil, "beta tag rejected")
        let rel = try? GitHubRelease(json: ["tag_name": "1.0", "assets": [
            ["name": "A.zip", "browser_download_url": "https://github.com/o/r/releases/download/1.0/A.zip",
             "url": "https://api.github.com/repos/o/r/releases/assets/1"],
            ["name": "B.zip", "browser_download_url": "http://github.com/o/r/B.zip", "url": "https://evil.example/1"],
        ]])
        check(rel?.downloadURL("A.zip") != nil && rel?.apiURL("A.zip") != nil, "asset links")
        check(rel?.downloadURL("B.zip") == nil && rel?.apiURL("B.zip") == nil, "foreign asset links rejected")

        // Checksum
        let data = Data("hello".utf8)
        let sum = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        check((try? UpdateCore.verifyChecksum(data, sha256Text: "\(sum)  A.zip\n")) != nil, "checksum ok")
        check((try? UpdateCore.verifyChecksum(data, sha256Text: String(repeating: "0", count: 64))) == nil, "checksum mismatch")

        // Release notes, with LF and with CRLF (GitHub's web editor saves release text with CRLF)
        for (name, nl) in [("LF", "\n"), ("CRLF", "\r\n")] {
            let md = ["## What's new", "- one", "* **two**", "", "", "", "end"].joined(separator: nl)
            check(ReleaseNotes.cleanNotes(md) == "What's new\n• one\n• two\n\nend", "cleanNotes \(name)")
            let attr = ReleaseNotes.markdown(md)
            check(String(attr.characters) == "What's new\n•  one\n•  two\n\n\n\nend", "markdown text \(name)")
            let bold = attr.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
                .map { String(attr[$0.range].characters) }
            check(bold == ["What's new", "two"], "markdown bold \(name): \(bold)")
        }

        print(failures == 0 ? "Self tests OK" : "\(failures) self test(s) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
