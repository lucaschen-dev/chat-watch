import SwiftUI

enum Theme {
    static let paper = Color("Paper")
    static let ink = Color("Ink")
    static let muted = Color("MutedInk")
    static let rule = Color("Rule")
    static let wash = Color("Wash")
}

/// The same outlined speech mark on the phone and watch.
struct LineMark: View {
    #if os(watchOS)
    private var palette = WatchPalette()
    #endif

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            MarkShape()
                .stroke(ink, style: StrokeStyle(
                    lineWidth: max(1, size / 38), lineCap: .round, lineJoin: .round
                ))
                .frame(width: size, height: size)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private var ink: Color {
        #if os(watchOS)
        palette.ink
        #else
        Theme.ink
        #endif
    }
}

private struct MarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = CGAffineTransform(scaleX: rect.width, y: rect.height)
        var path = Path()
        path.move(to: CGPoint(x: 0.28, y: 0.13))
        path.addLine(to: CGPoint(x: 0.72, y: 0.13))
        path.addQuadCurve(to: CGPoint(x: 0.88, y: 0.29), control: CGPoint(x: 0.88, y: 0.13))
        path.addLine(to: CGPoint(x: 0.88, y: 0.62))
        path.addQuadCurve(to: CGPoint(x: 0.72, y: 0.78), control: CGPoint(x: 0.88, y: 0.78))
        path.addLine(to: CGPoint(x: 0.48, y: 0.78))
        path.addLine(to: CGPoint(x: 0.29, y: 0.91))
        path.addLine(to: CGPoint(x: 0.29, y: 0.78))
        path.addQuadCurve(to: CGPoint(x: 0.12, y: 0.62), control: CGPoint(x: 0.12, y: 0.78))
        path.addLine(to: CGPoint(x: 0.12, y: 0.29))
        path.addQuadCurve(to: CGPoint(x: 0.28, y: 0.13), control: CGPoint(x: 0.12, y: 0.13))
        path.closeSubpath()
        path.move(to: CGPoint(x: 0.34, y: 0.38))
        path.addLine(to: CGPoint(x: 0.66, y: 0.38))
        path.move(to: CGPoint(x: 0.34, y: 0.54))
        path.addLine(to: CGPoint(x: 0.55, y: 0.54))
        return path.applying(scale)
    }
}

#if os(watchOS)
/// watchOS compiles only one rendition of a color asset. Resolve app appearance
/// from the SwiftUI environment so user-selected dark mode works independently.
struct WatchPalette: DynamicProperty {
    @Environment(\.colorScheme) private var colorScheme

    var paper: Color { gray(light: 255, dark: 16) }
    var ink: Color { gray(light: 17, dark: 241) }
    var muted: Color { gray(light: 92, dark: 177) }
    var rule: Color { gray(light: 200, dark: 69) }
    var wash: Color { gray(light: 245, dark: 30) }

    private func gray(light: Double, dark: Double) -> Color {
        Color(white: (colorScheme == .dark ? dark : light) / 255)
    }
}

private struct WatchPaperModifier: ViewModifier {
    private var palette = WatchPalette()

    func body(content: Content) -> some View {
        content
            .foregroundStyle(palette.ink)
            .tint(palette.ink)
            .background { palette.paper.ignoresSafeArea() }
            .containerBackground(palette.paper, for: .navigation)
            .toolbarBackground(palette.paper, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
    }
}

extension View {
    func watchPaper() -> some View {
        modifier(WatchPaperModifier())
    }
}
#endif
