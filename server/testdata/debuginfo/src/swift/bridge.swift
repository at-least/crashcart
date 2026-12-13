import Foundation

@objc final class Bridge: NSObject {
  @objc dynamic var title = ""
  @objc func handle(_ value: Int) -> Int {
    precondition(value != 7, "seven")
    return value
  }
}
