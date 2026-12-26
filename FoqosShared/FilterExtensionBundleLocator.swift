import Foundation

struct FilterExtensionBundleLocator {
  static func bundleVersion(
    in applicationBundleURL: URL,
    extensionIdentifier: String
  ) -> String? {
    bundle(in: applicationBundleURL, extensionIdentifier: extensionIdentifier)?
      .object(forInfoDictionaryKey: "CFBundleVersion") as? String
  }

  static func bundle(in applicationBundleURL: URL, extensionIdentifier: String) -> Bundle? {
    let systemExtensionsURL =
      applicationBundleURL
      .appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
    let extensionBundleURL =
      systemExtensionsURL
      .appendingPathComponent("\(extensionIdentifier).systemextension", isDirectory: true)

    return Bundle(url: extensionBundleURL)
  }
}
