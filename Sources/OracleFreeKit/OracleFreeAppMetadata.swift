import Foundation

public enum OracleFreeAppMetadata {
    public static let displayName = "Oracle Free App"
    public static let author = "Gerald Venzl"
    public static let version = resolveVersion(in: .main)

    static func resolveVersion(in bundle: Bundle) -> String {
        if let bundleVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !bundleVersion.isEmpty {
            return bundleVersion
        }

        return "development"
    }
}
