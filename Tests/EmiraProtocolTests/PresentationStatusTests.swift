import CoreGraphics
import Foundation
import Testing
@testable import EmiraProtocol

// `watch presentation`'s line, as a reader in another language sees it.

@Suite struct PresentationStatusTests {

    /// The keys are the contract, and they are the window server's: a reader built against
    /// `CGWindowListCopyWindowInfo` reads a line with no emira in it.
    @Test func aLineIsSpelledInTheWindowServersTerms() throws {
        let status = PresentationStatus(windows: [
            .init(number: 4242, bounds: .init(x: 20, y: 46, width: 990, height: 926), alpha: 0.5,
                  focused: true, cornerRadius: 12),
        ])
        let json = try status.json()
        #expect(json == #"{"version":1,"windows":[{"alpha":0.5,"bounds":{"Height":926,"Width":990,"X":20,"Y":46},"cornerRadius":12,"focused":true,"number":4242}]}"#)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let window = try #require((object["windows"] as? [[String: Any]])?.first)
        let bounds = try #require(window["bounds"] as? NSDictionary)
        #expect(CGRect(dictionaryRepresentation: bounds) == CGRect(x: 20, y: 46, width: 990, height: 926))
    }
}
