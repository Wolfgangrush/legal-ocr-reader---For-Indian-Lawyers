import XCTest
@testable import OCRReader

/// Tests for the version-drift guard introduced in v0.4.2.
///
/// The guard lives inside `build.sh`. It parses the newest `## vX.Y.Z`
/// heading from `CHANGELOG.md` and refuses to build if it does not match
/// the `VERSION=` line in `build.sh` itself. To exercise the guard without
/// invoking a full build, these tests cover the regex + line-extraction
/// logic by mirroring it in a small pure-Swift helper that does the same
/// parse, and asserting its behaviour against synthetic changelog
/// contents.
///
/// Why mirror the regex in Swift at all? Because `build.sh`'s grep is a
/// few lines of shell — running it as a Swift unit test gives stable,
/// CI-runnable coverage of the parsing rules. The shell version is
/// intentionally identical (semantically) to the Swift one; if you change
/// one, change the other.
final class BuildScriptVersionGuardTests: XCTestCase {

    /// Mirror of `build.sh`'s grep+sed. Returns the newest `## vX.Y.Z`
    /// version found at the start of a line, or nil if none.
    /// Matches: `## v1.2.3`, `## v1.2.3 — date`, `## v10.20.30`, etc.
    private func newestChangelogVersion(in contents: String) -> String? {
        let pattern = #"^##\s+v(\d+\.\d+\.\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return nil
        }
        let range = NSRange(contents.startIndex..., in: contents)
        // grep -m1 returns the first match in file order.
        guard let match = regex.firstMatch(in: contents, options: [], range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: contents) else {
            return nil
        }
        return String(contents[captureRange])
    }

    func testMatchingVersionsAreAccepted() {
        let changelog = """
        # Changelog

        ## v0.4.2 — 2026-08-27
        - stuff

        ## v0.4.1 — 2026-08-26
        - older stuff
        """
        XCTAssertEqual(newestChangelogVersion(in: changelog), "0.4.2")
    }

    func testMissingChangelogHeadingIsDetected() {
        let changelog = """
        # Changelog

        Some prose without a version heading.
        """
        XCTAssertNil(newestChangelogVersion(in: changelog))
    }

    func testDriftIsDetected() {
        // Simulate the bug: build.sh says 0.4.2 but the changelog still has
        // 0.4.1 at the top (because someone bumped only one file).
        let changelog = """
        # Changelog

        ## v0.4.1 — 2026-08-26
        - newest entry, but build.sh was bumped to 0.4.2 in advance
        """
        XCTAssertEqual(newestChangelogVersion(in: changelog), "0.4.1")
    }

    func testFirstMatchInFileOrderWins() {
        // If for some reason the file is out of order, grep -m1 returns
        // whatever appears first. Document that behaviour.
        let changelog = """
        # Changelog

        ## v9.9.9 — future
        ## v1.0.0 — older
        """
        XCTAssertEqual(newestChangelogVersion(in: changelog), "9.9.9")
    }

    func testRealChangelogFileParsesCleanly() throws {
        // The actual CHANGELOG.md in this repo must parse — otherwise the
        // guard would refuse the build.
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests/OCRReaderTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("CHANGELOG.md")
        let contents = try String(contentsOf: url, encoding: .utf8)
        let v = newestChangelogVersion(in: contents)
        XCTAssertNotNil(v, "CHANGELOG.md must contain a '## vX.Y.Z' heading")
        // Sanity: must look like a version string, not a date or sentence.
        XCTAssertNotNil(v?.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression))
    }

    func testRealBuildShVersionMatchesChangelog() throws {
        // The companion assertion: build.sh's VERSION= line must parse, and
        // for the suite to be useful as a guard test, the value must equal
        // the newest changelog heading. If a future commit breaks this, the
        // suite fires before the build script does.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let buildSh = try String(contentsOf: repoRoot.appendingPathComponent("build.sh"), encoding: .utf8)
        let changelog = try String(contentsOf: repoRoot.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)

        let pattern = #"^VERSION=\"([^\"]+)\""#
        let regex = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let range = NSRange(buildSh.startIndex..., in: buildSh)
        guard let m = regex.firstMatch(in: buildSh, options: [], range: range),
              let r = Range(m.range(at: 1), in: buildSh) else {
            XCTFail("build.sh must contain VERSION=\"...\" at the start of a line")
            return
        }
        let buildVersion = String(buildSh[r])
        let changelogVersion = newestChangelogVersion(in: changelog) ?? "?"
        XCTAssertEqual(buildVersion, changelogVersion,
                       "build.sh VERSION and newest CHANGELOG.md heading must match or the build will fail")
    }
}
