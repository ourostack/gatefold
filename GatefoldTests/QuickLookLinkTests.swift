import Foundation
import MachO
import Testing
@testable import Gatefold

/// QuickLook is linked into the app at build time, so dyld loads it during launch, before the first frame. WebKit on iOS
/// checks each main document that isn't `text/html` or `text/plain` against QuickLook's previewable types, and loading
/// QuickLook for that held the app's main thread 1.7 to 4.1 s inside the first chapter's response policy, on CI with
/// accessibility off (gatefold#1070). Loaded at launch, it made the launch about 3.2 s longer on CI and the open held
/// nothing after the first frame.
struct QuickLookLinkTests {
    /// The libraries the image holding the app's code names for dyld to load with it.
    private func appLoadsLibraries() throws -> [String] {
        var info = Dl_info()
        let appClass: AnyClass = LaunchHoldWatch.self
        try #require(dladdr(unsafeBitCast(appClass, to: UnsafeRawPointer.self), &info) != 0)
        let header = try #require(info.dli_fbase).assumingMemoryBound(to: mach_header_64.self)
        var names: [String] = []
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let load = command.load(as: load_command.self)
            if load.cmd == UInt32(LC_LOAD_DYLIB) || load.cmd == UInt32(LC_LOAD_WEAK_DYLIB) {
                let dylib = command.load(as: dylib_command.self)
                names.append(String(cString: command.advanced(by: Int(dylib.dylib.name.offset)).assumingMemoryBound(to: CChar.self)))
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return names
    }

    @Test func theAppLoadsQuickLookAtLaunch() throws {
        let names = try appLoadsLibraries()
        #expect(names.contains { $0.hasSuffix("/QuickLook.framework/QuickLook") }, "the app's image loads \(names)")
    }
}
