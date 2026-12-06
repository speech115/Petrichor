//
// ArtworkMosaic (iOS)
//
// 2x2 mosaic of the first four covers for playlist cards and playlist
// headers; fewer covers show the first one, none - a placeholder.
//

import SwiftUI
import UIKit

struct ArtworkMosaic: View {
    let covers: [Data]
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if covers.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        tile(covers[0])
                        tile(covers[1])
                    }
                    HStack(spacing: 0) {
                        tile(covers[2])
                        tile(covers[3])
                    }
                }
            } else if let cover = covers.first {
                tile(cover)
            } else {
                ArtworkTile(data: nil, cornerRadius: cornerRadius, iconSize: 28)
            }
        }
        // Square first, then clip: `clipShape` cuts to the view's own bounds,
        // so a branch that laid out wider than its frame would be clipped to
        // the wrong, wider rectangle and still bleed over the row beside it.
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The square belongs on the tile: a resizable image has no intrinsic size
    /// to bound the grid's row height, so a non-square cover makes the grid
    /// grow past the frame it was given and spill over its neighbours.
    private func tile(_ data: Data) -> some View {
        ArtworkTile(data: data, cacheKey: ArtworkTile.dataCacheKey(data), cornerRadius: 0)
            .aspectRatio(1, contentMode: .fit)
    }
}
