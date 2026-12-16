import XCTest
@testable import Capsay

final class UpdaterTests: XCTestCase {
    func testPicksNewestMacRelease() throws {
        func release(_ tag: String, _ name: String = "Capsay.dmg", draft: Bool = false) -> String {
            #"{"tag_name":"\#(tag)","draft":\#(draft),"prerelease":false,"assets":[{"name":"\#(name)","digest":"sha256:ab","size":1,"browser_download_url":"https://github.com/bblick07/Capsay/releases/download/\#(tag)/\#(name)"}]}"#
        }
        let json = "[\([release("mac-v2.9.0"), release("mac-v2.10.0"), release("windows-v3.0.0"), release("mac-v4.0.0", draft: true)].joined(separator: ","))]"
        XCTAssertEqual(try Updater.newest(in: Data(json.utf8))?.version, "2.10.0")
        XCTAssertFalse(Updater.isNewer("2.4.0", than: "2.4.0"))
    }

    /// Runs only when CAPSAY_DMG and CAPSAY_OLD_APP (a throwaway copy) are set.
    func testInstallsFromDmg() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dmg = env["CAPSAY_DMG"], let app = env["CAPSAY_OLD_APP"] else { throw XCTSkip("no dmg") }
        try Updater.install(dmg: URL(fileURLWithPath: dmg), over: URL(fileURLWithPath: app))
        XCTAssertEqual(NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String, env["CAPSAY_VERSION"])
    }
}
