import Foundation

extension TrackBlueprint {
    /// How far past the rail a ride stroke may be drawn, as a share of the
    /// half width. Where the stroke goes past a rail the rail opens out to
    /// take it (Ian, 2026-12-05: "if my stroke touches any part outside of
    /// the track, the track should open up to cater to that").
    public static let rideOvershoot = 2.5
}
