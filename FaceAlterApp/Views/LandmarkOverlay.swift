import SwiftUI

struct LandmarkOverlay: View {
    let points: [CGPoint]

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                guard let first = points.first else { return }
                var path = Path()
                path.move(to: first)
                for point in points.dropFirst() {
                    path.addLine(to: point)
                }
                context.stroke(path, with: .color(.red), lineWidth: 1)
            }
        }
    }
}
