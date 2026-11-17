import WARBLECore
import SwiftUI
import UIKit

/// Paints sky, stars and landmarks for every online track during the lobby
/// so `TrackScene.buildBackdrop` on GO can reuse the cached images instead
/// of baking them on the first race frame.
enum TrackScenePrewarm {
    static var displayScale: CGFloat {
        let scale = UITraitCollection.current.displayScale
        return scale > 0 ? scale : 2
    }

    @MainActor
    static func scenery(size: CGSize, scale: CGFloat) async {
        guard size.width > 1, size.height > 1 else { return }
        for track in TrackCatalog.onlineTracks {
            _ = SceneryArt.sky(track.scenery, size: size)
            _ = SceneryArt.starField(track.scenery, size: size, scale: scale)
            for landmark in track.scenery.landmarks {
                let side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind)
                    * SceneryArt.extent(landmark.kind) * 2
                    * max(size.height, size.width) / 540
                    * scale
                if side > 2 {
                    _ = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: side)
                }
            }
            await Task.yield()
        }
    }
}
