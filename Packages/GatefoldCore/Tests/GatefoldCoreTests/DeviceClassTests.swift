import GatefoldCore
import Testing

/// Device numbers can't be split without a class: build 77's opens all said iOS 27.2.1 and nothing else.
struct DeviceClassTests {
    @Test func aPhoneAnIPadAndAFoldableAreToldApart() {
        #expect(DeviceClass.of(pad: false, hasFold: false) == .phone)
        #expect(DeviceClass.of(pad: true, hasFold: false) == .pad)
        #expect(DeviceClass.of(pad: false, hasFold: true) == .foldable)
    }

    /// A foldable whose idiom is the iPad's is still a foldable.
    @Test func aFoldWinsOverTheIdiom() {
        #expect(DeviceClass.of(pad: true, hasFold: true) == .foldable)
    }

    /// The names sent are the three the privacy page tells, and nothing finer.
    @Test func theNamesSentAreTheThreeThePageTells() {
        #expect(DeviceClass.allCases.map(\.rawValue) == ["phone", "pad", "foldable"])
    }
}
