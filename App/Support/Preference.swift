import SwiftUI
import Observation

/// `@AppStorage` that re-renders a view only when its own key changes.
///
/// `@AppStorage` wakes every view using it on *any* `UserDefaults` write, and AppKit
/// writes the window's frame there on every step of a window drag. The detail column
/// (which sets the window's title) and every tab then re-rendered per step, and the
/// toolbar's glass flickered. Use this everywhere instead of `@AppStorage`.
@MainActor
@propertyWrapper
struct Preference<Value: Equatable & Sendable>: DynamicProperty {
    private let box: PreferenceBox<Value>

    init(wrappedValue: Value, _ key: String) {
        box = PreferenceCenter.shared.box(key, default: wrappedValue)
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.set(newValue) }
    }

    var projectedValue: Binding<Value> {
        let box = box
        return Binding { box.value } set: { box.set($0) }
    }
}

@MainActor
@Observable
final class PreferenceBox<Value: Equatable & Sendable>: PreferenceRefreshing {
    private(set) var value: Value
    @ObservationIgnored private let key: String
    @ObservationIgnored private let fallback: Value

    init(key: String, fallback: Value) {
        self.key = key
        self.fallback = fallback
        value = UserDefaults.standard.object(forKey: key) as? Value ?? fallback
    }

    func set(_ newValue: Value) {
        if newValue != value { value = newValue }
        UserDefaults.standard.set(newValue, forKey: key)
    }

    /// Picks up a write made elsewhere (`UserDefaults` directly, `defaults write`).
    func refresh() {
        let stored = UserDefaults.standard.object(forKey: key) as? Value ?? fallback
        if stored != value { value = stored }
    }
}

@MainActor
protocol PreferenceRefreshing: AnyObject { func refresh() }

/// One box per key, shared by every view that reads it.
@MainActor
final class PreferenceCenter {
    static let shared = PreferenceCenter()
    private var boxes: [String: any PreferenceRefreshing] = [:]

    private init() {
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                for box in PreferenceCenter.shared.boxes.values { box.refresh() }
            }
        }
    }

    func box<Value: Equatable & Sendable>(_ key: String, default fallback: Value) -> PreferenceBox<Value> {
        if let box = boxes[key] as? PreferenceBox<Value> { return box }
        let box = PreferenceBox(key: key, fallback: fallback)
        boxes[key] = box
        return box
    }
}
