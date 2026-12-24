import AppKit
import Foundation
import StoreKit

/// What the person has paid for, read from the App Store with StoreKit 2.
///
/// Temro is a free download that unlocks with one purchase before first use
/// (no free trial, no subscription): Lifetime, a one-time purchase with every
/// feature and every update. The price is set in App Store Connect: $4.99 for
/// the first 30 days after launch, then $24.99 (a scheduled price change, so
/// the app needs no update when it switches).
///
/// Only the App Store build (the Xcode project, which defines APPSTORE)
/// checks any of this. The Swift Package build that `scripts/install.sh`
/// installs is always unlocked.
///
/// Purchases go through Apple's own sheet and daemon, so the app still needs
/// no network entitlement and never sees payment details.
@MainActor
final class Purchases: ObservableObject {
    static let shared = Purchases()

    /// Product IDs. These must match App Store Connect and Drift.storekit.
    enum ID {
        static let lifetime = "drift.lifetime"
        static let all = [lifetime]
        static let plans = [lifetime]
    }

    enum Access: Equatable {
        /// Not the App Store build, or not checked yet: nothing is blocked.
        case unlocked
        case checking
        case lifetime
        /// Nothing bought yet.
        case none
    }

    @Published private(set) var access: Access
    @Published private(set) var products: [String: Product] = [:]
    @Published private(set) var loadFailed = false
    /// The product being bought right now, for a spinner on its button.
    @Published private(set) var busy: String?
    @Published var message: String?

    private var updates: Task<Void, Never>?

    var isAppStoreBuild: Bool {
        #if APPSTORE
        return true
        #else
        return false
        #endif
    }

    var isUnlocked: Bool {
        switch access {
        case .unlocked, .checking, .lifetime: return true
        case .none: return false
        }
    }

    private init() {
        #if APPSTORE
        access = .checking
        #else
        access = .unlocked
        #endif
    }

    /// Call once at launch.
    func start() {
        guard isAppStoreBuild else { return }
        updates = Task.detached { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task {
            await loadProducts()
            await refresh()
        }
    }

    func loadProducts() async {
        guard isAppStoreBuild else { return }
        do {
            let list = try await Product.products(for: ID.all)
            products = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
            loadFailed = list.isEmpty
        } catch {
            loadFailed = true
        }
    }

    /// Re-reads what the App Store says this Apple ID owns.
    func refresh() async {
        guard isAppStoreBuild else { return }
        var lifetime = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil else { continue }
            if t.productID == ID.lifetime { lifetime = true }
        }
        access = lifetime ? .lifetime : .none
    }

    func buy(_ productID: String) async {
        guard let product = products[productID] else {
            message = "The App Store didn’t respond. Check your connection and try again."
            await loadProducts()
            return
        }
        busy = productID
        defer { busy = nil }
        message = nil
        do {
            switch try await product.purchase() {
            case .success(let verification):
                if case .verified(let t) = verification { await t.finish() }
                await refresh()
            case .pending:
                message = "Waiting for approval. \(AppInfo.name) unlocks as soon as it’s approved."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    /// Restore Purchases: asks the App Store to sync this Apple ID's purchases.
    func restore() async {
        busy = "restore"
        defer { busy = nil }
        do {
            try await AppStore.sync()
            await refresh()
            if !isUnlocked { message = "No purchases found for this Apple ID." }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: Words for the paywall and Settings

    /// A plan as the paywall shows it. Prices come from the App Store; the
    /// fallbacks only show while products load (and in snapshots).
    struct Plan: Identifiable, Equatable {
        let id: String
        let title: String
        let price: String
        let detail: String
        let badge: String?
    }

    var plans: [Plan] {
        ID.plans.map { Self.plan($0, price: products[$0]?.displayPrice) }
    }

    static func plan(_ id: String, price: String?) -> Plan {
        Plan(id: id, title: "Lifetime", price: price ?? "$4.99",
             detail: "Pay once. Yours forever, with every update.", badge: nil)
    }

    var statusLine: String {
        switch access {
        case .unlocked: return "Everything unlocked (developer build)."
        case .checking: return "Checking your purchases…"
        case .lifetime: return "Lifetime: thank you for supporting \(AppInfo.name)."
        case .none: return "Buy Lifetime to start using \(AppInfo.name)."
        }
    }
}
