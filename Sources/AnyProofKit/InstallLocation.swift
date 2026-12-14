/// Where the running copy of AnyProof lives.
public enum InstallLocation {
    /// True on the disk image and in the read-only copy macOS makes of a downloaded app it has not seen moved:
    /// paths that go away once the disk image is ejected.
    public static func isTemporary(bundlePath: String) -> Bool {
        bundlePath.hasPrefix("/Volumes/") || bundlePath.contains("/AppTranslocation/")
    }
}
