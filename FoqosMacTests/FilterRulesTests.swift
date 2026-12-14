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
    for input in inputs {
      XCTAssertEqual(FilterRules.normalize([input]), ["reddit.com"], input)
    }
    let normalized = FilterRules.normalize(inputs)
    XCTAssertEqual(normalized, ["reddit.com"])
    XCTAssertEqual(FilterRules.normalize(normalized), normalized)
    for (input, expected) in [
      ("www.www.example.com", "example.com"),
      ("https://*.www.example.com/path", "example.com"),
      ("https://www.bücher.de/path", "xn--bcher-kva.de"),
      ("https://www.reddit.com/r/popular", "reddit.com"),
      ("0x7f.example", "0x7f.example"),
      ("3com.com", "3com.com"),
    ] {
      XCTAssertEqual(FilterRules.normalize([input]), [expected], input)
    }
  }

  func testWWWIsPreservedAtPublicSuffixBoundaries() {
    for (domain, unrelated) in [
      ("www.blogspot.com", "other.blogspot.com"),
      ("www.github.io", "other.github.io"),
      ("www.co.uk", "other.co.uk"),
      ("www.foo.ck", "other.foo.ck"),
      ("www.xn--55qx5d.cn", "other.xn--55qx5d.cn"),
      ("www.com", "other.com"),
    ] {
      let rules = FilterRules(isEnabled: true, domains: [domain])
      XCTAssertEqual(rules.domains, [domain], domain)
      XCTAssertTrue(rules.shouldBlock(domain), domain)
      XCTAssertFalse(rules.shouldBlock(unrelated), domain)
      XCTAssertEqual(FilterRules.normalize(rules.domains), rules.domains, domain)
    }

    XCTAssertEqual(FilterRules.normalize(["www.corp"]), ["www.corp"])
    XCTAssertEqual(FilterRules.normalize(["www.www.blogspot.com"]), ["www.blogspot.com"])
    for (input, expected, sibling, unrelated) in [
      ("www.intranet.corp", "intranet.corp", "old.intranet.corp", "other.corp"),
      ("www.www.ck", "www.ck", "old.www.ck", "other.ck"),
    ] {
      let rules = FilterRules(isEnabled: true, domains: [input])
      XCTAssertEqual(rules.domains, [expected], input)
      XCTAssertTrue(rules.shouldBlock(expected), input)
      XCTAssertTrue(rules.shouldBlock(sibling), input)
      XCTAssertFalse(rules.shouldBlock(unrelated), input)
      XCTAssertEqual(FilterRules.normalize(rules.domains), rules.domains, input)
    }
  }

  func testInvalidEntriesDisableRules() {
    let invalid = [
      "", "localhost", "-bad.example", "bad-.example", "bad..example", "bad_domain.example",
      "127.0.0.1", "[::1]", "https://user@example.com", "https://example.com:443",
      "https://example.com:", "ftp://example.com", "https://example.com?query",
      "https://example.com#fragment", String(repeating: "a", count: 64) + ".com",
      "0x7f.0.0.1", "0x7f.1", "0xC0.0xA8.0x00.0x01", "0177.0.0.1", "127.1",
      "https://0x7f.1/path", "2130706433", "999.999.999.999", "https://user@example.com/path",
      "https://example.com:/path", "https://bad%zz.example/path",
    ]
    for input in invalid {
      let rules = FilterRules(isEnabled: true, domains: [input])
      XCTAssertFalse(rules.isEnabled, input)
      XCTAssertTrue(rules.domains.isEmpty, input)
      let withValidSibling = FilterRules(isEnabled: true, domains: [input, "reddit.com"])
      XCTAssertTrue(withValidSibling.isEnabled, input)
      XCTAssertEqual(withValidSibling.domains, ["reddit.com"], input)
    }
  }
}
