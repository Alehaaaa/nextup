import Foundation

public extension String {
    /// Text from addons, trackers and X-Ray as people should read it; see `cleanedText`.
    var readable: String { cleanedText }
}
