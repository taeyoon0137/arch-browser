// Arch's dividing line (`docs/plan.md`, Controls module): one point of `ArchColor.divider`, lighter than the system's separator, which SwiftUI's `Divider` draws. A menu's separators stay `Divider`, which the menu draws itself.
import SwiftUI

/// A one-point line between two parts of a view, such as a sheet's form and its buttons or the sidebar's pinned and open tabs. It fills the length it is offered along its axis and takes no part in accessibility.
public struct ArchDivider: View {
    private let axis: Axis

    /// A line that runs along `axis`: across the view by default, or down it for `.vertical`.
    public init(_ axis: Axis = .horizontal) {
        self.axis = axis
    }

    public var body: some View {
        Rectangle()
            .fill(ArchColor.divider)
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .accessibilityHidden(true)
    }
}
