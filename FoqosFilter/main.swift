import Foundation
import NetworkExtension

autoreleasepool {
  NEProvider.startSystemExtensionMode()
  FilterStatusListener.shared.start()
}

dispatchMain()
