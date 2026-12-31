import SwiftUI

/// The app's spacing steps in points (LIN-144, design tokens `space`). A view that changes its spacing takes one of
/// these; the older numbers move here screen by screen.
public nonisolated enum LintelSpacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
}

/// The app's corner radii (LIN-144, design tokens `radius`). Buttons and the search field are capsules and take
/// none of these.
public nonisolated enum LintelRadius {
    public static let small: CGFloat = 4
    public static let field: CGFloat = 8
    public static let row: CGFloat = 12
    public static let card: CGFloat = 14
}
