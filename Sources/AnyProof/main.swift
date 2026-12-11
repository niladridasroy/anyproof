import Foundation

// Thin launcher: the app logic lives in libAnyProofCore.dylib, inside the bundle (Contents/Frameworks) and sealed with it.
let bundleFolder = Bundle.main.bundleURL
let candidates = [
    Bundle.main.privateFrameworksURL?.appendingPathComponent("libAnyProofCore.dylib").path,
    bundleFolder.deletingLastPathComponent().appendingPathComponent("libAnyProofCore.dylib").path,
].compactMap { $0 }
guard let library = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }),
      let handle = dlopen(library, RTLD_NOW), let symbol = dlsym(handle, "anyproof_main") else {
    FileHandle.standardError.write(Data("AnyProof: cannot load core library\n".utf8))
    exit(1)
}
typealias Entry = @convention(c) () -> Void
unsafeBitCast(symbol, to: Entry.self)()
