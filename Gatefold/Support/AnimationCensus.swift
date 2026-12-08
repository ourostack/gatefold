#if DEBUG
import GatefoldCore
import ObjectiveC
import SwiftUI
import UIKit

/// UI tests only: the UIKit animations XCTest's idle wait is waiting on. XCTest swizzles `UIViewAnimationState`, the
/// delegate of every animation a UIKit animation block adds: each `animationDidStart:` adds one to a single count
/// (`+[XCTAnimationsIdleNotifier animationDidStart]`), each `animationDidStop:finished:` takes one away, never below
/// none, and a tap waits until the count is none (60 s at most, then "App animations complete notification not
/// received"). Core Animation's own and SwiftUI's own animations never count, which is why a spinner that repeats for
/// ever doesn't hold a tap. This keeps the same count, by animation, so the census can say which animations are open
/// and for how long; one that never stops, or starts more times than it stops, holds every tap after it.
enum ViewAnimationLedger {
    private static let lock = NSLock()
    /// Each open animation: when it first started, and its starts and stops so far (open while it has more starts).
    nonisolated(unsafe) private static var open:
        [ObjectIdentifier: (animation: CAAnimation, since: CFTimeInterval, starts: Int, stops: Int)] = [:]
    /// XCTest's own count: one for each start, less one for each stop, never below none.
    nonisolated(unsafe) private static var counted = 0
    nonisolated(unsafe) private static var installed = false
    /// The layer each UIKit block's animation was added to, under which key, and the views it was on then (`views`),
    /// so one held on a layer that has left every window, or is gone, can still say which it is.
    nonisolated(unsafe) private static var addedTo:
        [ObjectIdentifier: (layer: WeakLayer, key: String, views: [AnyClass], block: WeakObject)] = [:]
    /// The UIKit block state (`UIViewAnimationState`) each open animation started through, held weakly. A stop that
    /// comes for another copy of an animation from the same block is paired to it by this (`pairCopy`).
    nonisolated(unsafe) private static var startedBy: [ObjectIdentifier: WeakObject] = [:]
    /// For each open one the ledger saw start but never saw added: what else its block had added as it started, so a
    /// hold on it names the views its block was moving.
    nonisolated(unsafe) private static var blockOf: [ObjectIdentifier: String] = [:]
    /// What the ledger has to say that isn't a hold, for the census loop to log and write (`reportHolds`).
    nonisolated(unsafe) private static var notes: [String] = []

    private final class WeakLayer {
        weak var layer: CALayer?
        init(_ layer: CALayer) { self.layer = layer }
    }

    private final class WeakObject {
        weak var object: AnyObject?
        init(_ object: AnyObject?) { self.object = object }
    }

    /// The class XCTest counts by, if UIKit still has it.
    nonisolated(unsafe) static let stateClass: AnyClass? = NSClassFromString("UIViewAnimationState")

    /// In every UI test, census or not: keeps the ledger, and every 5 s logs any animation open 10 s or more, with the
    /// view it is on ("xctest hold:"), so a shard whose taps start waiting 60 s says what they wait on.
    static func startIfUITest() {
        guard LaunchOptions.isUITest else { return }
        install()
        // An animation's age counts only while main was answering (`heldLong`): its frames are followed for good.
        Task { @MainActor in HeldMain.shared.follow() }
        let holds = HoldsFile.open(at: ProcessInfo.processInfo.environment["GATEFOLD_IDLE_HOLDS"])
        Task { @MainActor in
            var last = ""
            var lastAt = CACurrentMediaTime()
            while true {
                try? await Task.sleep(for: .seconds(5))
                reportHolds(over: 10, to: holds, last: &last, lastAt: &lastAt)
            }
        }
    }

    /// UI tests only (`-GatefoldStrandAnIdleCount`, a second after the test's first touch, `TouchCount`): does what UIKit did in the Search sheet in main runs 46643836298
    /// and 46676547102 (gatefold#856). One block animation (0.38 s, its position 172.5 pt, as in the first) is started a
    /// second time, through its UIKit delegate and so through XCTest's count, then stops once as it ends, and its view
    /// and layer are freed. XCTest's count is left one above none, with nothing left on screen to stop.
    @MainActor
    static func strandOne() {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard let window = windows.first else {
            readerLog.notice("xctest hold: no window to strand a count in")
            return
        }
        // Only the window holds the view, weakly everywhere else, so taking it out frees it and its layer even if the
        // second start leaves UIKit holding the animation's state.
        let held = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        window.addSubview(held)
        weak var view = held
        UIView.animate(withDuration: 0.38, animations: { view?.center.y += 172.5 }, completion: { _ in
            view?.removeFromSuperview()
            let open = XCTestIdleCount.inProgress.map { $0 ? "some open" : "none open" } ?? "unknown"
            readerLog.notice("xctest hold: the stranded count's animation stopped; its view is out; XCTest's count: \(open, privacy: .public) (gatefold#856)")
        })
        guard let animation = held.layer.animation(forKey: "position"), let state = animation.delegate as? NSObject else {
            readerLog.notice("xctest hold: no UIKit animation to strand a count with")
            return
        }
        state.perform(NSSelectorFromString("animationDidStart:"), with: animation)
        readerLog.notice("xctest hold: started a UIKit animation a second time, to strand XCTest's count (gatefold#856)")
    }

    /// Puts back in XCTest's count each animation UIKit stranded there (`stranded`), open `seconds` or more: XCTest is
    /// told one stop for each start it is still owed, through its own `+[XCTAnimationsIdleNotifier animationDidStop]`,
    /// and the ledger closes it. UIKit started one of its block animations twice, stopped it once and freed its layer in
    /// the Search sheet in main runs 46643836298 and 46676547102, and every tap after waited 60 s (gatefold#856); no
    /// wait in a test could end that, as nothing was left to stop it. The same with its layer alive but off screen and
    /// the animation no longer on it is put back too (gatefold#1060), and so is one that never stopped whose layer is
    /// freed, as a freed layer draws nothing and sends no stop (main run 47661572439). A hold on a layer a window shows,
    /// one still on its layer, or one on a live layer that never stopped, stays a hold. One line for each put back, saying what it was; none if XCTest
    /// couldn't be told.
    @MainActor
    static func balanceStranded(over seconds: CFTimeInterval) -> [String] {
        stranded(over: seconds).compactMap { stranded in
            let before = XCTestIdleCount.inProgress
            var told = 0
            while told < stranded.extra, tellXCTestOneStopped() { told += 1 }
            let runs = stranded.starts == 1 && stranded.stops == 0 ? "started once, never stopped"
                : "started \(stranded.starts) times, stopped \(stranded.stops)"
            let what = "\(AnimationCensus.describe(stranded.animation)) \(runs), open \(String(format: "%.1f", stranded.age)) s, "
                + "its layer (key \(stranded.key)\(stranded.views.map { ", on \($0)" } ?? "")) "
                + (stranded.layerGone ? "gone" : "off screen, the animation no longer on it")
            guard told == stranded.extra else {
                readerLog.notice("xctest hold: couldn't tell XCTest of \(stranded.extra - told, privacy: .public) stop(s) it is owed: \(what, privacy: .public)")
                return nil
            }
            settle(stranded)
            let counts = { (open: Bool?) in open.map { $0 ? "some open" : "none open" } ?? "unknown" }
            return "\(what): told XCTest of the \(told) stop(s) it was owed (its count: \(counts(before)) before, "
                + "\(counts(XCTestIdleCount.inProgress)) after)"
        }
    }

    /// What the census loop does each time it looks: logs any animation open `seconds` or more ("xctest hold:") and
    /// writes it to the holds file, again when what is held changes, else once a minute. `last` and `lastAt` carry
    /// what it last logged, and when.
    @MainActor
    static func reportHolds(over seconds: CFTimeInterval, to holds: HoldsFile?, last: inout String,
                            lastAt: inout CFTimeInterval) {
        for line in takeNotes() {
            readerLog.notice("xctest ledger: \(line, privacy: .public)")
            holds?.write(IdleHolds.notePrefix + line)
        }
        for line in balanceStranded(over: seconds) {
            readerLog.notice("xctest hold balanced: \(line, privacy: .public)")
            holds?.write(IdleHolds.balancedPrefix + line)
        }
        guard let held = AnimationCensus.heldLong(over: seconds) else { last = ""; return }
        let key = held.replacing(/\d+\.\d s/, with: "")
        guard key != last || CACurrentMediaTime() - lastAt >= 60 else { return }
        last = key
        lastAt = CACurrentMediaTime()
        readerLog.notice("xctest hold: \(held, privacy: .public)")
        holds?.write(IdleHolds.prefix + held)
    }

    /// Where the app writes the holds it logs (`IdleHolds`), named by the UI test in `GATEFOLD_IDLE_HOLDS`: the test
    /// reads it as it ends, and fails on any.
    final class HoldsFile: @unchecked Sendable {
        private let handle: FileHandle

        private init(handle: FileHandle) { self.handle = handle }

        static func open(at path: String?) -> HoldsFile? {
            guard let path, !path.isEmpty else { return nil }
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil)
            }
            guard let handle = FileHandle(forWritingAtPath: path) else {
                readerLog.notice("xctest hold: can't write the idle holds file at \(path, privacy: .public)")
                return nil
            }
            let file = HoldsFile(handle: handle)
            file.write(IdleHolds.started)
            return file
        }

        func write(_ line: String) {
            handle.seekToEndOfFile()
            handle.write(Data((line + "\n").utf8))
        }
    }

    static func install() {
        lock.lock()
        defer { lock.unlock() }
        guard !installed, let state = stateClass else { return }
        installed = true
        let startSelector = NSSelectorFromString("animationDidStart:")
        if let method = class_getInstanceMethod(state, startSelector) {
            // UIKit may pass no animation (a stop came with none on CI's iPad, run 47872464887), or an object that isn't
            // one (a UIViewPropertyAnimator's completion in the swing-open, main run 47887912628), so it is taken as
            // any object and only a CAAnimation is read.
            typealias Start = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Start.self)
            let start: @convention(block) (AnyObject, AnyObject?) -> Void = { me, animation in
                started(animation, by: me)
                original(me, startSelector, animation)
            }
            method_setImplementation(method, imp_implementationWithBlock(start))
        }
        let addSelector = NSSelectorFromString("addAnimation:forKey:")
        if let method = class_getInstanceMethod(CALayer.self, addSelector) {
            typealias Add = @convention(c) (CALayer, Selector, CAAnimation, NSString?) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Add.self)
            let add: @convention(block) (CALayer, CAAnimation, NSString?) -> Void = { layer, animation, key in
                original(layer, addSelector, animation, key)
                // The layer keeps a copy; the copy is the one that starts and stops.
                guard let key, animation.delegate?.isKind(of: state) ?? false,
                      let added = layer.animation(forKey: key as String) else { return }
                noteAdded(added, to: layer, key: key as String)
            }
            method_setImplementation(method, imp_implementationWithBlock(add))
        }
        let stopSelector = NSSelectorFromString("animationDidStop:finished:")
        if let method = class_getInstanceMethod(state, stopSelector) {
            typealias Stop = @convention(c) (AnyObject, Selector, AnyObject?, Bool) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Stop.self)
            let stop: @convention(block) (AnyObject, AnyObject?, Bool) -> Void = { me, animation, finished in
                stopped(animation, by: me)
                original(me, stopSelector, animation, finished)
            }
            method_setImplementation(method, imp_implementationWithBlock(stop))
        }
    }

    /// What the swizzles call for each start and stop; a unit test calls them itself.
    /// `by`: the UIKit block state it came through (the swizzled delegate), if any.
    /// `at`: when it started, a media time (`CACurrentMediaTime`), for a unit test's own.
    /// No animation (UIKit passed none, or an object that isn't a CAAnimation) changes only the count, as XCTest's own
    /// count is changed: there is nothing to keep open or pair. UIKit's delegate methods are typed for a CAAnimation but
    /// were handed another object in the swing-open, from `-[UIViewPropertyAnimator finalizeStoppedAnimationWithPosition:]`,
    /// and `describe` sent it a CAAnimation's message and the app ended (main run 47887912628: SIGABRT in
    /// `doesNotRecognizeSelector:` < `describe` < `pairCopy` < `stopped`), so the object is checked, never trusted.
    static func started(_ animation: AnyObject?, by block: AnyObject? = nil, at: CFTimeInterval = CACurrentMediaTime()) {
        note(animation as? CAAnimation, open: true, by: block, at: at)
    }
    static func stopped(_ animation: AnyObject?, by block: AnyObject? = nil) {
        note(animation as? CAAnimation, open: false, by: block, at: CACurrentMediaTime())
    }

    private static func note(_ animation: CAAnimation?, open isOpen: Bool, by block: AnyObject?, at: CFTimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard let animation else {
            counted = isOpen ? counted + 1 : max(0, counted - 1)
            return
        }
        let id = ObjectIdentifier(animation)
        if isOpen {
            counted += 1
            var entry = open[id] ?? (animation, at, 0, 0)
            entry.starts += 1
            open[id] = entry
            if let block, startedBy[id]?.object == nil { startedBy[id] = WeakObject(block) }
            if let block, addedTo[id] == nil, blockOf[id] == nil { blockOf[id] = blockAdds(block) }
            return
        }
        counted = max(0, counted - 1)
        guard var entry = open[id] else {
            pairCopy(animation, by: block, at: at)
            return
        }
        entry.stops += 1
        if entry.stops >= entry.starts {
            close(id)
        } else {
            open[id] = entry
        }
    }

    /// Drops an open one and all the ledger keeps for it. Under the lock.
    private static func close(_ id: ObjectIdentifier) {
        open[id] = nil
        addedTo[id] = nil
        startedBy[id] = nil
        blockOf[id] = nil
    }

    /// A stop for an animation the ledger never saw start, from a block that has an open one it never saw added, with
    /// the same key path and values: UIKit started one copy of the animation and stopped another. XCTest's count, one
    /// number, came back to none, while the ledger kept the started copy open, and every UI test after it failed on a
    /// hold that held nothing: "position 0.20 s from {0, -32} to {0, 0} additive" as a book opened on the iPad (main
    /// runs 47800162626 and 47661572439, PR run 47642802987), with XCTest's waits for idle 6.7 s at most. Closed only when
    /// exactly one open animation of that block could take the stop and it has no add; when two could (two views in
    /// one block moving alike), neither is closed, as one may truly be stranded. Under the lock.
    private static func pairCopy(_ stop: CAAnimation, by block: AnyObject?, at: CFTimeInterval) {
        guard let block else { return }
        let signature = describe(stop)
        let takers = open.filter { id, entry in
            startedBy[id]?.object === block && entry.starts > entry.stops && entry.since <= at
                && describe(entry.animation) == signature
        }
        guard !takers.isEmpty else { return }
        let stopsOn = addedTo[ObjectIdentifier(stop)].map { ", the stopped copy on \(names($0.views)) key \($0.key)" } ?? ""
        let blockAdded = { (id: ObjectIdentifier) in blockOf[id].map { ", its block added \($0)" } ?? "" }
        guard takers.count == 1, let only = takers.first, addedTo[only.key] == nil else {
            let each = takers.sorted { $0.value.since < $1.value.since }.map { id, entry in
                "open \(String(format: "%.1f", at - entry.since)) s "
                    + (addedTo[id].map { "on \(names($0.views)) key \($0.key)" } ?? "with no add\(blockAdded(id))")
            }
            notes.append("a stop for a copy \(takers.count) open one\(takers.count == 1 ? "" : "s") of its block could take: \(signature)\(stopsOn); "
                + each.joined(separator: "; ") + "; closed none, as one may still be stranded")
            return
        }
        let (id, entry) = (only.key, only.value)
        notes.append("started one copy and stopped another: \(signature) open \(String(format: "%.1f", at - entry.since)) s"
            + "\(blockAdded(id))\(stopsOn); paired and closed")
        var paired = entry
        paired.stops += 1
        if paired.stops >= paired.starts { close(id) } else { open[id] = paired }
    }

    /// What `block` has added, by key and view: "opacity on UIView<UINavigationBar". Under the lock.
    private static func blockAdds(_ block: AnyObject) -> String? {
        let others = addedTo.values.filter { $0.block.object === block }.map { "\($0.key) on \(names($0.views))" }.sorted()
        return others.isEmpty ? nil : others.joined(separator: ", ")
    }

    /// The ledger's lines since it was last asked, oldest first.
    static func takeNotes() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        defer { notes = [] }
        return notes
    }

    /// For an open one with no add: what its block added as it started, if anything.
    static func block(of animation: CAAnimation) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return blockOf[ObjectIdentifier(animation)]
    }

    /// An animation's key path, duration and values: "position 0.20 s from NSPoint: {0, -32} to NSPoint: {0, 0} additive".
    static func describe(_ animation: CAAnimation) -> String {
        let key = (animation as? CAPropertyAnimation)?.keyPath ?? String(describing: type(of: animation))
        var values = ""
        if let basic = animation as? CABasicAnimation {
            let from = basic.fromValue.map { "\($0)" } ?? "nil"
            let to = basic.toValue.map { "\($0)" } ?? "nil"
            values = " from \(from) to \(to)\(basic.isAdditive ? " additive" : "")"
        }
        return "\(key) \(String(format: "%.2f", animation.duration)) s\(values)"
    }

    private static func names(_ classes: [AnyClass]) -> String {
        classes.isEmpty ? "no view"
            : classes.map { String(describing: $0).components(separatedBy: "<").first ?? "?" }.joined(separator: "<")
    }

    private static func noteAdded(_ animation: CAAnimation, to layer: CALayer, key: String) {
        lock.lock()
        defer { lock.unlock() }
        // One replaced before it starts never stops; drop those whose layer is gone, now and then, but never one still
        // open: that is the one a hold must name (main run 47661572439 could say only "on no layer").
        if addedTo.count > 4000 { addedTo = addedTo.filter { $0.value.layer.layer != nil || open[$0.key] != nil } }
        addedTo[ObjectIdentifier(animation)] = (WeakLayer(layer), key, views(of: layer), WeakObject(animation.delegate.map { $0 as AnyObject }))
    }

    /// The classes of the view whose layer this is and two above it, kept as classes: names are made only for a hold.
    private static func views(of layer: CALayer) -> [AnyClass] {
        var classes: [AnyClass] = []
        var view = layer.delegate as? UIView
        while let v = view, classes.count < 3 {
            classes.append(type(of: v))
            view = v.superview
        }
        return classes
    }

    /// The views an animation was added on, as `AnimationCensus` names a layer's owner ("UIView<UINavigationBar"),
    /// or nil if the ledger has no add for it or it was on no view.
    static func views(of animation: CAAnimation) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let classes = addedTo[ObjectIdentifier(animation)]?.views, !classes.isEmpty else { return nil }
        return names(classes)
    }

    /// The layer an open animation was added to (nil once it is gone) and its key, if a UIKit block added it.
    static func layer(of animation: CAAnimation) -> (layer: CALayer?, key: String)? {
        lock.lock()
        defer { lock.unlock() }
        return addedTo[ObjectIdentifier(animation)].map { ($0.layer.layer, $0.key) }
    }

    /// XCTest's count of open animations, as the ledger keeps it.
    static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return counted
    }

    /// Drops an animation from the ledger (a unit test's own, after it looks).
    static func forget(_ animation: CAAnimation) {
        lock.lock()
        defer { lock.unlock() }
        if let entry = open[ObjectIdentifier(animation)] { counted = max(0, counted - (entry.starts - entry.stops)) }
        close(ObjectIdentifier(animation))
    }

    /// The open ones, oldest first, each with how long it has been open.
    static func opened() -> [(animation: CAAnimation, age: CFTimeInterval)] {
        lock.lock()
        defer { lock.unlock() }
        let now = CACurrentMediaTime()
        return open.values.sorted { $0.since < $1.since }.map { ($0.animation, now - $0.since) }
    }

    /// Records the layer and key an animation was added to, as the add swizzle does; a unit test calls it itself.
    static func added(_ animation: CAAnimation, to layer: CALayer, key: String) { noteAdded(animation, to: layer, key: key) }

    /// An open animation UIKit stranded in XCTest's count: it started more times than it stopped, nothing can stop it
    /// again, and it has been open `seconds` or more. Nothing can stop it when its layer is gone, whether or not it ever
    /// stopped (a freed layer draws nothing and sends no stop: main run 47661572439), or when it ran its course and its
    /// layer lives but is in no scene's window with the animation no longer on it (UIKit's `_UITouchPassthroughView` in
    /// a rotation, main run 47558707458, gatefold#1060). `extra` is how far it holds the count above none. One still on
    /// its layer, one on a layer a window shows, or one on a live layer that never stopped, is not. UI tests only: the census loop that puts these back runs only there (`startIfUITest`).
    struct Stranded {
        let animation: CAAnimation
        let starts: Int
        let stops: Int
        let key: String
        let age: CFTimeInterval
        /// Its layer is gone; else it lives off screen, without the animation.
        let layerGone: Bool
        /// The views it was added on ("UIView<UINavigationBar"), if any.
        let views: String?
        var extra: Int { starts - stops }
    }

    @MainActor
    static func stranded(over seconds: CFTimeInterval) -> [Stranded] {
        let now = CACurrentMediaTime()
        // Read under the lock, then judge each live layer on main, off it.
        let candidates: [(entry: (animation: CAAnimation, since: CFTimeInterval, starts: Int, stops: Int), layer: CALayer?, key: String)] = {
            lock.lock()
            defer { lock.unlock() }
            return open.compactMap { id, entry in
                guard entry.starts > entry.stops, now - entry.since >= seconds, let added = addedTo[id] else { return nil }
                return (entry, added.layer.layer, added.key)
            }
        }()
        return candidates.compactMap { entry, layer, key in
            // A live layer's only if it ran its course; a freed one's whatever its stops, as nothing can be moving.
            if let layer, entry.stops < 1 || !offScreenWithout(entry.animation, layer: layer, key: key) { return nil }
            return Stranded(animation: entry.animation, starts: entry.starts, stops: entry.stops, key: key,
                            age: now - entry.since, layerGone: layer == nil, views: views(of: entry.animation))
        }.sorted { $0.age > $1.age }
    }

    /// Whether `layer` is in no scene's window and no longer carries `animation` under `key`, so nothing can stop it.
    @MainActor
    private static func offScreenWithout(_ animation: CAAnimation, layer: CALayer, key: String) -> Bool {
        guard layer.animation(forKey: key) !== animation else { return false }
        // A window's layer need not be the root: UIKit can host it under a layer of its own, so the walk looks at every
        // layer up from this one, not only the last (gatefold#1065's first CI run held one on a window as off screen).
        var up: CALayer? = layer
        while let at = up {
            if let window = at.delegate as? UIWindow { return window.windowScene == nil }
            up = at.superlayer
        }
        return true
    }

    /// Closes a stranded animation once XCTest has been told of each stop it missed: the ledger's count drops as
    /// XCTest's did.
    static func settle(_ stranded: Stranded) {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(stranded.animation)
        guard let entry = open[id] else { return }
        counted = max(0, counted - (entry.starts - entry.stops))
        close(id)
        balancedCount += 1
    }

    /// How many stranded animations the ledger has put back in XCTest's count since launch (the census says so).
    static var balanced: Int {
        lock.lock()
        defer { lock.unlock() }
        return balancedCount
    }
    nonisolated(unsafe) private static var balancedCount = 0

    /// Tells XCTest one more of its animations stopped; false when it can't. A unit test puts its own here.
    nonisolated(unsafe) static var tellXCTestOneStopped: () -> Bool = XCTestIdleCount.oneStopped

    /// " started N times, stopped M" for an open animation that has started more than once, else nothing.
    static func restarts(of animation: CAAnimation) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = open[ObjectIdentifier(animation)], entry.starts > 1 else { return "" }
        return " started \(entry.starts) times, stopped \(entry.stops)"
    }
}

/// UI tests only: XCTest's own count of the app's open UIKit animations, which a UI test loads into the app
/// (`XCTAnimationsIdleNotifier` in XCTAutomationSupport): its `+animationDidStart` adds one, its `+animationDidStop`
/// takes one away, and each tap waits until `+isAnimationInProgress` is false. Private to XCTest, so DEBUG only and
/// behind the UI-test launch flag; App's Release build checks the shipped app names none of it
/// (scripts/release-strings.py).
enum XCTestIdleCount {
    /// The notifier's class method `name`, if a UI test loaded XCTest's count into the app.
    private static func method(_ name: String) -> (AnyClass, Selector, IMP)? {
        guard LaunchOptions.isUITest, let notifier = NSClassFromString("XCTAnimationsIdleNotifier") else { return nil }
        let selector = NSSelectorFromString(name)
        guard let method = class_getClassMethod(notifier, selector) else { return nil }
        return (notifier, selector, method_getImplementation(method))
    }

    /// Tells XCTest one more of its animations stopped; false when there is no XCTest count to tell.
    static func oneStopped() -> Bool {
        guard let (notifier, selector, imp) = method("animationDidStop") else { return false }
        typealias Stop = @convention(c) (AnyClass, Selector) -> Void
        unsafeBitCast(imp, to: Stop.self)(notifier, selector)
        return true
    }

    /// Whether XCTest counts any animation open now, if it can say.
    static var inProgress: Bool? {
        guard let (notifier, selector, imp) = method("isAnimationInProgress") else { return nil }
        typealias Ask = @convention(c) (AnyClass, Selector) -> Bool
        return unsafeBitCast(imp, to: Ask.self)(notifier, selector)
    }
}

/// UI tests only: every Core Animation animation on a layer in the app's windows, and the app's own repeating SwiftUI
/// ones, so a test can say what still moves when nothing should.
@MainActor
enum AnimationCensus {
    /// Page counts finished since launch, so a test can wait for the count's end before it looks.
    static var countsFinished = 0

    /// The app's own repeating SwiftUI animations, by name, with how many views run each now (`View.censusNote`).
    /// SwiftUI draws these itself, so the layer walk below can miss them.
    static var repeating: [String: Int] = [:]

    /// What each reader view is (`tag`): a page counter, the standby page, a page warming behind the shelf, or the
    /// open book's. An animation under one says whose it is.
    private static let roles = NSMapTable<UIView, NSString>.weakToStrongObjects()

    /// The open UIKit animations' ages, as `running` found them, for its walk.
    private static var openAges: [ObjectIdentifier: CFTimeInterval] = [:]

    static func tag(_ view: UIView, _ role: String) { roles.setObject(role as NSString, forKey: view) }

    static func note(_ name: String, running: Bool) {
        repeating[name, default: 0] += running ? 1 : -1
        if repeating[name] ?? 0 <= 0 { repeating[name] = nil }
    }

    /// One line for each animation: the view that owns its layer and two of that view's ancestors, the reader view it
    /// is in (`tag`), the animation's key, its duration and repeat count, whether it can be seen (in its window's
    /// bounds, nothing above it hidden or clear), and whether it moves: "paused" on a layer stopped at speed 0 (or
    /// under one), "ended" when it is over but kept on its layer, otherwise "moving".
    static func running() -> [String] {
        var found = repeating.sorted { $0.key < $1.key }.map { "SwiftUI \($0.key) x\($0.value) repeating" }
        openAges = Dictionary(ViewAnimationLedger.opened().map { (ObjectIdentifier($0.animation), $0.age) }) { a, _ in a }
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows {
                walk(window.layer, in: window, seen: !window.isHidden, speed: 1, into: &found)
            }
        }
        // Those XCTest waits on first, then those that move: the census is cut at 4000 characters, so the cut drops
        // still ones first.
        let holds = found.filter { $0.contains(" holds XCTest") }
        let rest = found.filter { !$0.contains(" holds XCTest") }
        return holds + rest.filter { !$0.hasSuffix(" paused") && !$0.hasSuffix(" ended") }
            + rest.filter { $0.hasSuffix(" paused") || $0.hasSuffix(" ended") }
    }

    /// What XCTest's idle wait waits on now (`ViewAnimationLedger`): how many UIKit animations are open, the oldest
    /// one's age, and each open one on no layer in any window (removed without a stop, so nothing in the walk shows it).
    static func xctestWaits() -> String {
        let open = ViewAnimationLedger.opened()
        let balanced = ViewAnimationLedger.balanced == 0 ? "" : ", balanced \(ViewAnimationLedger.balanced)"
        guard let oldest = open.first else { return "XCTest waits on \(ViewAnimationLedger.count)\(balanced)" }
        var seenInWindows = Set<ObjectIdentifier>()
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                collect(window.layer, into: &seenInWindows)
            }
        }
        let lost = open.filter { !seenInWindows.contains(ObjectIdentifier($0.animation)) }.map { entry in
            "\(describe(entry.animation)) open \(String(format: "%.1f", entry.age)) s"
        }
        return "XCTest waits on \(ViewAnimationLedger.count)\(balanced), oldest \(String(format: "%.1f", oldest.age)) s"
            + (lost.isEmpty ? "" : ", \(lost.count) on no layer: " + lost.joined(separator: ", "))
    }

    /// The UIKit animations open `over` seconds or more, each with the view it is on (or "on no layer"), else nil.
    /// An age counts only the time main was answering (`HeldMain`, gatefold#885): while main is held, as when a runner
    /// stops the app's process, an animation's stop can't be told, and it stops as soon as the app runs again.
    static func heldLong(over seconds: CFTimeInterval) -> String? {
        let now = CACurrentMediaTime()
        let held = ViewAnimationLedger.opened().map { entry in
            (animation: entry.animation, age: entry.age - HeldMain.shared.heldSeconds(from: now - entry.age, to: now))
        }.filter { $0.age >= seconds }
        guard !held.isEmpty else { return nil }
        var places: [ObjectIdentifier: String] = [:]
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] { place(window.layer, in: window, into: &places) }
        }
        return "\(held.count) open \(Int(seconds)) s or more: " + held.map { entry in
            "\(describe(entry.animation))\(ViewAnimationLedger.restarts(of: entry.animation)) open "
                + "\(String(format: "%.1f", entry.age)) s "
                + (places[ObjectIdentifier(entry.animation)] ?? outside(entry.animation))
        }.joined(separator: "; ")
    }

    /// Where an open animation is that no window shows: the layer it was added to, and how that layer left the
    /// windows (taken off its superlayer, or in a tree no scene window holds), else "on no layer".
    private static func outside(_ animation: CAAnimation) -> String {
        // Open ones keep their add, so none means the add swizzle never saw it (not a layer since freed).
        guard let (layer, key) = ViewAnimationLedger.layer(of: animation) else {
            return "on no layer (the ledger saw no add for it)"
                + (ViewAnimationLedger.block(of: animation).map { ", its block added \($0)" } ?? "")
        }
        guard let layer else {
            return "on no layer (its layer, key \(key)\(ViewAnimationLedger.views(of: animation).map { ", on \($0)," } ?? ""), is gone)"
        }
        var root = layer
        var depth = 0
        while let up = root.superlayer { root = up; depth += 1 }
        let still = layer.animation(forKey: key) === animation ? "still on it" : "no longer on it"
        let tree = root === layer ? "off any superlayer"
            : (root.delegate as? UIWindow).map { "in \(type(of: $0))\($0.windowScene == nil ? " of no scene" : "")" }
            ?? "in a tree \(depth) up whose top is \(owner(of: root)) (\(nearestView(root).map { $0.window == nil ? "no window" : "window \(type(of: $0.window!))" } ?? "no view"))"
        let frame = layer.frame
        return "on \(owner(of: layer)) (\(whose(layer))), key \(key), \(still), \(tree), "
            + "\(layer.isHidden ? "hidden, " : "")frame \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
    }

    private static func place(_ layer: CALayer, in window: UIWindow, into places: inout [ObjectIdentifier: String]) {
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key) else { continue }
            let frame = layer.convert(layer.bounds, to: window.layer)
            places[ObjectIdentifier(animation)] = "on \(owner(of: layer))\(role(of: layer)) (\(whose(layer))) at "
                + "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
        }
        for sublayer in layer.sublayers ?? [] { place(sublayer, in: window, into: &places) }
        if let mask = layer.mask { place(mask, in: window, into: &places) }
    }

    private static func collect(_ layer: CALayer, into ids: inout Set<ObjectIdentifier>) {
        for key in layer.animationKeys() ?? [] {
            if let animation = layer.animation(forKey: key) { ids.insert(ObjectIdentifier(animation)) }
        }
        for sublayer in layer.sublayers ?? [] { collect(sublayer, into: &ids) }
        if let mask = layer.mask { collect(mask, into: &ids) }
    }

    static func describe(_ animation: CAAnimation) -> String { ViewAnimationLedger.describe(animation) }

    private static func walk(_ layer: CALayer, in window: UIWindow, seen: Bool, speed: Float, into found: inout [String]) {
        let seen = seen && !layer.isHidden && layer.opacity > 0.01
        let speed = speed * layer.speed
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key) else { continue }
            let frame = layer.convert(layer.bounds, to: window.layer)
            let visible = seen && frame.intersects(window.bounds) && frame.width > 0 && frame.height > 0
            let repeats = animation.repeatCount == .infinity || animation.repeatDuration == .infinity
                ? "repeating" : animation.repeatCount > 0 ? "x\(animation.repeatCount)" : "once"
            let total = animation.repeatDuration > 0 ? animation.repeatDuration
                : animation.duration * Double(max(1, animation.repeatCount)) * (animation.autoreverses ? 2 : 1)
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            let ended = !animation.isRemovedOnCompletion && animation.beginTime > 0
                && now > animation.beginTime + total / Double(max(animation.speed, 0.001))
            let moves = speed == 0 || animation.speed == 0 ? "paused" : ended ? "ended" : "moving"
            // One that never ends by its own clock (infinite duration) says where it is, to tell which view it is on.
            let place = animation.duration.isInfinite
                ? " at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))" : ""
            // One a UIKit animation block added: XCTest waits for it to stop (`ViewAnimationLedger`), with its age.
            let holds = ViewAnimationLedger.stateClass.map { animation.delegate?.isKind(of: $0) ?? false } ?? false
            let age = openAges[ObjectIdentifier(animation)].map { " \(String(format: "%.1f", $0)) s" } ?? ""
            let hold = holds ? " holds XCTest\(age)" : ""
            found.append("\(owner(of: layer))\(role(of: layer)) (\(whose(layer)))\(place) \(key) \(String(format: "%.2f", animation.duration)) s \(repeats)\(hold) \(visible ? "seen" : "unseen") \(moves)")
        }
        for sublayer in layer.sublayers ?? [] { walk(sublayer, in: window, seen: seen, speed: speed, into: &found) }
        if let mask = layer.mask { walk(mask, in: window, seen: seen, speed: speed, into: &found) }
    }

    /// Whose an animation is, from the nearest view above it that says: "UIKit's <control>" under a UIKit control, even
    /// one a SwiftUI view of ours puts up (a segmented Picker's UISegmentedControl, whose lens is the control's own);
    /// "Readium's" under a Readium view (its spinners); "ours" under one of our own UIKit classes or our SwiftUI views
    /// (a hosting view, so the glass a `glassEffect` of ours draws); else "UIKit's" (a window's transition, a
    /// presentation's dimming).
    private static func whose(_ layer: CALayer) -> String {
        var view = nearestView(layer)
        while let v = view {
            if v is UIControl { return "UIKit's \(String(describing: type(of: v)).components(separatedBy: "<").first ?? "?")" }
            let name = NSStringFromClass(type(of: v))
            if name.hasPrefix("Readium") { return "Readium's" }
            if name.contains("HostingView") || name.hasPrefix("Gatefold.") { return "ours" }
            view = v.superview
        }
        return "UIKit's"
    }

    /// The view a layer draws for, or the nearest one above it.
    private static func nearestView(_ layer: CALayer) -> UIView? {
        var layer: CALayer? = layer
        while let l = layer {
            if let v = l.delegate as? UIView { return v }
            layer = l.superlayer
        }
        return nil
    }

    /// " in <role>" for a layer under a tagged reader view, else nothing.
    private static func role(of layer: CALayer) -> String {
        var view = nearestView(layer)
        while let v = view {
            if let role = roles.object(forKey: v) { return " in \(role)" }
            view = v.superview
        }
        return ""
    }

    private static func owner(of layer: CALayer) -> String {
        var names: [String] = []
        var view = layer.delegate as? UIView
        while let v = view, names.count < 3 {
            names.append(String(describing: type(of: v)).components(separatedBy: "<").first ?? "?")
            view = v.superview
        }
        return names.isEmpty ? String(describing: type(of: layer)) : names.joined(separator: "<")
    }
}

/// Notes a view's repeating SwiftUI animation in the census while `running` (`View.censusNote`).
struct CensusNote: ViewModifier {
    let name: String
    let running: Bool
    @State private var noted = false

    func body(content: Content) -> some View {
        content
            .onChange(of: running, initial: true) { _, now in set(now) }
            .onAppear { set(running) }
            .onDisappear { set(false) }
    }

    private func set(_ now: Bool) {
        guard LaunchOptions.animationCensus, now != noted else { return }
        noted = now
        AnimationCensus.note(name, running: now)
    }
}

/// UI tests only: an element whose value is the census, taken as the test reads it (`app.animations`).
struct AnimationCensusProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Marker(frame: CGRect(x: 0, y: 0, width: 1, height: 1)) }
    func updateUIView(_ uiView: UIView, context: Context) {}

    private final class Marker: UIView {
        @MainActor private static var logged = ""

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            accessibilityIdentifier = "app.animations"
            isUserInteractionEnabled = false
            // Logged every 5 s too, when it changed: a shard whose taps hang never reads the element.
            Task { @MainActor [weak self] in
                while true {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self else { return }
                    _ = self.accessibilityValue
                }
            }
        }

        required init?(coder: NSCoder) { nil }

        override var accessibilityValue: String? {
            get {
                let running = AnimationCensus.running()
                let line = "counted \(AnimationCensus.countsFinished); \(AnimationCensus.xctestWaits()); \(running.count) running" + (running.isEmpty ? "" : ": " + running.joined(separator: "; "))
                // Every query of the screen reads every element's value: logged only when it changes, ages aside
                // (an open animation's age, "12.3 s", changes on every read).
                let key = line.replacing(/\d+\.\d s/, with: "")
                if key != Self.logged { Self.logged = key; readerLog.notice("animations: \(line, privacy: .public)") }
                return String(line.prefix(4000))
            }
            set {}
        }
    }
}
#endif

import SwiftUI

extension View {
    /// UI tests: the census lists this view's repeating animation, `name`, while `running`. Nothing in release.
    func censusNote(_ name: String, running: Bool) -> some View {
        #if DEBUG
        modifier(CensusNote(name: name, running: running))
        #else
        self
        #endif
    }
}
