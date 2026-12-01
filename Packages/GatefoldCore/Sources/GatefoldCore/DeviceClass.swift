/// What kind of device a telemetry report came from: a phone, an iPad or a foldable. Only these three, from the
/// interface idiom and whether the screen has a fold; never a model identifier, so no report says which phone sent it.
public enum DeviceClass: String, CaseIterable, Sendable {
    case phone, pad, foldable

    /// `pad` is the interface idiom; `hasFold` whether the screen has ever shown a hinge or a fold on this device.
    /// A foldable says so whatever its idiom.
    public static func of(pad: Bool, hasFold: Bool) -> DeviceClass {
        hasFold ? .foldable : pad ? .pad : .phone
    }
}
