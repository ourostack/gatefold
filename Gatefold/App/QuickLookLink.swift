import QuickLook

/// QuickLook, linked at build time (project.yml) and referenced here so the link is never stripped: dyld loads it
/// during launch, before the first frame. WebKit on iOS checks each main document that isn't `text/html` or
/// `text/plain` against QuickLook's previewable types, and a book's chapters go out as `application/xhtml+xml`. Loading
/// QuickLook for that check held the app's main thread 1.7 to 4.1 s inside the first chapter's response policy, on CI
/// with accessibility off (gatefold#1070). Loaded at launch instead, it made CI's launch about 3.2 s longer and the
/// first open held nothing after the first frame. On a device it comes from the shared cache with the launch closure.
enum QuickLookLink {
    /// The class that keeps the link.
    static func keep() -> AnyClass { QLPreviewController.self }
}
