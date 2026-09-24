import Foundation
import StoreKit
import WARBLECore

/// Buys and restores the premium hulls.
///
/// StoreKit is the source of truth for what the pilot owns; `HullEntitlements`
/// is the offline cache this writes into, so a locked hull never depends on a
/// round trip to know it is locked. Ownership arrives from three places and
/// they all land in the same place, `apply(_:)`:
///
///   * `Transaction.currentEntitlements` at launch and after a restore,
///   * `Transaction.updates` for purchases finished elsewhere (Ask to Buy
///     approvals, a buy on another device, a refund),
///   * the transaction a `purchase()` call hands back.
///
/// Every branch that can fail sets `message`, because the hangar renders it.
/// A purchase button that changes nothing is the shape App Review rejects.
/// Same shape as ASTROSPIKE's store on purpose.
@MainActor
@Observable
final class HullStore {
    static let shared = HullStore(entitlements: .shared, profile: .shared)

    /// What the hangar should render for the store as a whole.
    enum Phase: Equatable, Sendable {
        case idle
        case loading
        /// Products came back; premium hulls can be bought.
        case ready
        /// Nothing can be sold right now -- offline, purchases restricted, or
        /// the products are not live yet. The string is shown to the pilot.
        case unavailable(String)

        var reason: String? {
            if case let .unavailable(reason) = self { return reason }
            return nil
        }
    }

    private(set) var phase: Phase = .idle
    /// Loaded products keyed by identifier.
    private(set) var products: [String: Product] = [:]
    /// The product currently mid-purchase, so its button can spin.
    private(set) var purchasing: String?
    private(set) var isRestoring = false
    /// The last thing worth telling the pilot: every failure, plus every
    /// success with no other visible effect. The hangar clears it on tap.
    var message: String?

    @ObservationIgnored private let entitlements: HullEntitlements
    @ObservationIgnored private let profile: PilotProfileStore
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var started = false

    init(entitlements: HullEntitlements, profile: PilotProfileStore) {
        self.entitlements = entitlements
        self.profile = profile
    }

    // MARK: - Lifecycle

    /// Start the transaction listener and load prices. Call from `.task`,
    /// never from a `View` initialiser -- a listener hooked up in `init` binds
    /// to the copy SwiftUI throws away. Idempotent.
    func start() async {
        guard !started else { return }
        started = true
        updates = Task.detached { [weak self] in
            for await update in Transaction.updates {
                await self?.handle(update)
            }
        }
        await refreshOwned()
        await loadProducts()
    }

    func stop() {
        updates?.cancel()
        updates = nil
        started = false
    }

    // MARK: - Catalog

    /// Every premium product identifier, in catalog order.
    static var premiumProductIDs: [String] {
        HullCatalog.premium.compactMap(\.availability.productID)
    }

    /// The localised price for a hull, or `nil` if it has not loaded.
    /// Never format a price yourself: the storefront owns it.
    func price(for hull: Hull) -> String? {
        hull.spec.availability.productID.flatMap { products[$0]?.displayPrice }
    }

    func loadProducts() async {
        phase = .loading
        do {
            let loaded = try await Product.products(for: Self.premiumProductIDs)
            products = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            phase = products.isEmpty
                ? .unavailable("Premium hulls aren't on sale yet. Check back after the next update.")
                : .ready
        } catch {
            products = [:]
            phase = .unavailable("Couldn't reach the App Store. Tap to try again.")
        }
    }

    // MARK: - Buying

    func purchase(_ hull: Hull) async {
        guard let productID = hull.spec.availability.productID else { return }
        guard AppStore.canMakePayments else {
            message = "Purchases are turned off on this device. Check Screen Time › Content & Privacy Restrictions."
            return
        }
        guard let product = products[productID] else {
            message = "The \(hull.spec.name) isn't available to buy right now."
            await loadProducts()
            return
        }

        purchasing = productID
        defer { purchasing = nil }

        do {
            switch try await product.purchase() {
            case let .success(verification):
                await handle(verification)
                if entitlements.isUnlocked(hull) {
                    // Bought it: fly it. The hangar's own select button would
                    // be a second tap for the obvious thing.
                    profile.selectedHull = hull
                } else {
                    message = "The purchase went through but the \(hull.spec.name) didn't unlock. Try Restore Purchases."
                }
            case .pending:
                message = "The \(hull.spec.name) is waiting on approval. It unlocks here as soon as it clears."
            case .userCancelled:
                break
            @unknown default:
                message = "That purchase didn't finish. Nothing was charged."
            }
        } catch {
            message = "Purchase failed: \(error.localizedDescription)"
        }
    }

    /// Required by App Review for non-consumables: an explicit way back to a
    /// purchase made on another device or before a reinstall.
    func restore() async {
        isRestoring = true
        defer { isRestoring = false }

        let before = entitlements.unlockedProductIDs
        do {
            try await AppStore.sync()
        } catch {
            message = "Restore failed: \(error.localizedDescription)"
            return
        }
        await refreshOwned()

        let gained = entitlements.unlockedProductIDs.subtracting(before)
        if gained.isEmpty {
            message = entitlements.unlockedProductIDs.isEmpty
                ? "No hull purchases found on this Apple Account."
                : "Everything you've bought is already unlocked."
        } else {
            message = "Restored \(gained.count) hull\(gained.count == 1 ? "" : "s")."
        }
    }

    // MARK: - Transactions

    /// Re-read what this Apple Account owns. Additive by design: a launch
    /// with a cold receipt must never revoke a hull the pilot paid for.
    /// Revocations come through `Transaction.updates` instead.
    func refreshOwned() async {
        for await result in Transaction.currentEntitlements {
            guard case let .verified(transaction) = result else { continue }
            apply(transaction)
        }
    }

    private func handle(_ result: VerificationResult<Transaction>) async {
        guard case let .verified(transaction) = result else {
            message = "A purchase couldn't be verified, so nothing was unlocked. Try Restore Purchases."
            return
        }
        apply(transaction)
        await transaction.finish()
    }

    private func apply(_ transaction: Transaction) {
        guard transaction.revocationDate == nil else {
            entitlements.lock(productID: transaction.productID)
            // A refunded pick would sit "selected" over a lock; the grid
            // already falls back, the hangar should agree with it.
            if profile.selectedHull.spec.availability.productID == transaction.productID {
                profile.selectedHull = .default
            }
            return
        }
        entitlements.unlock(productID: transaction.productID)
    }
}
