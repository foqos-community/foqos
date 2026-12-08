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

  func testWWWIsPreservedAtPublicSuffixBoundaries() {
    for (domain, unrelated) in [
      ("www.blogspot.com", "other.blogspot.com"),
      ("www.github.io", "other.github.io"),
      ("www.co.uk", "other.co.uk"),
      ("www.foo.ck", "other.foo.ck"),
      ("www.xn--55qx5d.cn", "other.xn--55qx5d.cn"),
      ("www.unknown.invalidtld", "other.unknown.invalidtld"),
    ] {
      let rules = FilterRules(isEnabled: true, domains: [domain])
      XCTAssertEqual(rules.domains, [domain], domain)
      XCTAssertTrue(rules.shouldBlock(domain), domain)
      XCTAssertFalse(rules.shouldBlock(unrelated), domain)
      XCTAssertEqual(FilterRules.normalize(rules.domains), rules.domains, domain)
    }
  }

  func testWWWCanBeRemovedAboveWildcardException() {
    XCTAssertEqual(FilterRules.normalize(["www.www.blogspot.com"]), ["www.blogspot.com"])
    let rules = FilterRules(isEnabled: true, domains: ["www.www.ck"])
    XCTAssertEqual(rules.domains, ["www.ck"])
    XCTAssertTrue(rules.shouldBlock("www.ck"))
    XCTAssertTrue(rules.shouldBlock("old.www.ck"))
    XCTAssertFalse(rules.shouldBlock("other.ck"))
    XCTAssertEqual(FilterRules.normalize(rules.domains), rules.domains)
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
