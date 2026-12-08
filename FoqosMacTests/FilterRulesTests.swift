import XCTest

final class FilterRulesTests: XCTestCase {
  func testConfiguredWWWBlocksApexAndSiblingWithoutBlockingLookalikes() {
    let rules = FilterRules(isEnabled: true, domains: ["www.reddit.com"])
    XCTAssertEqual(rules.domains, ["reddit.com"])
    for host in ["reddit.com", "www.reddit.com", "old.reddit.com", "OLD.REDDIT.COM."] {
      XCTAssertTrue(rules.shouldBlock(host), host)
    }
    for host in ["notreddit.com", "reddit.com.example", "wwwreddit.com"] {
      XCTAssertFalse(rules.shouldBlock(host), host)
    }
  }

  func testCanonicalizesAndDeduplicatesConfiguredDomains() {
    let inputs = [
      " HTTPS://WWW.Reddit.com./r/popular ", "*.www.reddit.com", "reddit.com...",
      "https://reddit.com/",
    ]
    let normalized = FilterRules.normalize(inputs)
    XCTAssertEqual(normalized, ["reddit.com"])
    XCTAssertEqual(FilterRules.normalize(normalized), normalized)
    XCTAssertEqual(FilterRules.normalize(["www.www.example.com"]), ["example.com"])
    XCTAssertEqual(FilterRules.normalize(["https://*.www.example.com/path"]), ["example.com"])
    let twoLabelRules = FilterRules(isEnabled: true, domains: ["www.com"])
    XCTAssertEqual(twoLabelRules.domains, ["www.com"])
    XCTAssertTrue(twoLabelRules.shouldBlock("www.com"))
    XCTAssertFalse(twoLabelRules.shouldBlock("other.com"))
  }

  func testInvalidEntriesDisableRules() {
    let invalid = [
      "", "localhost", "-bad.example", "bad-.example", "bad..example", "bad_domain.example",
      "127.0.0.1", "[::1]", "https://user@example.com", "https://example.com:443",
      "https://example.com:",
      "ftp://example.com", "https://example.com?query", "https://example.com#fragment",
      String(repeating: "a", count: 64) + ".com",
    ]
    for input in invalid {
      let rules = FilterRules(isEnabled: true, domains: [input])
      XCTAssertFalse(rules.isEnabled, input)
      XCTAssertTrue(rules.domains.isEmpty, input)
    }
  }
}
