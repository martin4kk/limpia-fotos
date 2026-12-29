import Photos
import SwiftUI

struct AssetThumbnail: View {
    let asset: PHAsset
    var pixels: CGFloat = 400
    var fill: Bool = true

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let image {
                if fill {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: "\(asset.localIdentifier)-\(Int(pixels))-\(fill)") {
            image = await ImageLoader.shared.load(asset, pixels: pixels, fill: fill)
        }
    }
}
