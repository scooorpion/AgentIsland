import SwiftUI

/// A slab hanging from the top edge of the screen: flush top, small concave "ears" where it meets
/// the menu bar (like the hardware notch), straight sides, and rounded bottom corners.
struct IslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let top = max(0, min(topRadius, w / 4, h / 2))
        let bottom = max(0, min(bottomRadius, (w - 2 * top) / 2, h - top))

        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addQuadCurve(to: CGPoint(x: top, y: top), control: CGPoint(x: top, y: 0))
        path.addLine(to: CGPoint(x: top, y: h - bottom))
        path.addQuadCurve(to: CGPoint(x: top + bottom, y: h), control: CGPoint(x: top, y: h))
        path.addLine(to: CGPoint(x: w - top - bottom, y: h))
        path.addQuadCurve(to: CGPoint(x: w - top, y: h - bottom), control: CGPoint(x: w - top, y: h))
        path.addLine(to: CGPoint(x: w - top, y: top))
        path.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - top, y: 0))
        path.closeSubpath()
        return path
    }
}
