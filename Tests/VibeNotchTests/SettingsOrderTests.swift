import Foundation
import Testing
@testable import VibeNotch

/// Changing VibeNotch's hooks in settings.json leaves the rest of the file as it was: key order, the
/// text of every value and the user's own hooks (a file kept in git shows only VibeNotch's lines).
struct SettingsOrderTests {
    let original = """
    {
      "model": "opus",
      "permissions": {
        "allow": [
          "Bash(npm test:*)"
        ]
      },
      "hooks": {
        "Stop": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "~/bin/notify.sh"
              }
            ]
          }
        ]
      },
      "env": {
        "A_URL": "https://example.com/a",
        "RATIO": 1.50
      }
    }
    """

    @Test func onlyTheChangedPartIsRewritten() throws {
        let old = try #require(OrderedJSON.parse(Data(original.utf8)))
        // Unchanged: byte for byte.
        let same = try JSONSerialization.jsonObject(with: Data(original.utf8))
        #expect(OrderedJSON.make(same, like: old).text() == original)
        // A hook added: everything else stays put, the new event comes after the user's.
        var root = try #require(same as? [String: Any])
        var hooks = try #require(root["hooks"] as? [String: Any])
        hooks["SessionStart"] = [["hooks": [["type": "command", "command": "vibenotch-hook claude", "async": true]]]]
        root["hooks"] = hooks
        let text = OrderedJSON.make(root, like: old).text()
        #expect(text.contains("\"RATIO\": 1.50"))
        #expect(text.contains("\"A_URL\": \"https://example.com/a\""))
        let order = ["\"model\"", "\"permissions\"", "\"hooks\"", "\"Stop\"", "\"SessionStart\"", "\"env\""].map { text.range(of: $0)!.lowerBound }
        #expect(order == order.sorted())
        #expect(text.contains("\"async\": true"))
    }
}
