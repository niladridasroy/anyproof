import Carbon

/// Conservative IME rule: no writes while the selected input source is anything
/// other than a plain keyboard layout (input methods such as Kana or Pinyin may hold uncommitted text).
public enum InputMethodPolicy {
    public static func blocksWrites(sourceType: String?) -> Bool {
        guard let sourceType else { return true }
        return sourceType != (kTISTypeKeyboardLayout as String)
    }

    public static func currentSourceType() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    public static func blocksWritesNow() -> Bool { blocksWrites(sourceType: currentSourceType()) }
}
