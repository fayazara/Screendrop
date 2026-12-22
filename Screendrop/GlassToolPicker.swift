//
//  GlassToolPicker.swift
//  Screendrop
//
//  The tools of an editor as bare glyphs in glass capsules, with one bead of
//  clear, accent-tinted glass on the tool in hand. The bead slides from tool
//  to tool, across the capsules too. Studio and the screenshot editor share
//  it.
//

import SwiftUI

protocol GlassTool: Hashable, Identifiable {
    var title: String { get }
    var systemImage: String { get }
    /// What hovering it says.
    var help: String { get }
    /// Stands a little apart from the tool before it.
    var startsGroup: Bool { get }
}

extension GlassTool {
    var help: String { title }
    var startsGroup: Bool { false }
}

struct GlassToolPicker<Tool: GlassTool>: View {
    /// One capsule per list.
    let capsules: [[Tool]]
    /// None while nothing in the picker stands for what is in hand.
    let lit: Tool?
    /// The extra room before a tool that starts a group.
    var groupGap: CGFloat = 12
    /// For another shape to melt into or out of.
    var glassID: String?
    var glass: Namespace.ID?
    let onPick: (Tool) -> Void

    @State private var hovered: Tool?
    @Environment(\.colorScheme) private var colorScheme

    static var height: CGFloat { 44 }
    /// From a capsule's edge to the bead inside it, which keeps the bead's
    /// round ends concentric with the capsule's.
    static var inset: CGFloat { 4 }
    private static var side: CGFloat { height - inset * 2 }
    private static var spacing: CGFloat { 2 }
    private static var capsuleGap: CGFloat { 10 }

    // An accent glyph on a faint tint reads well on light glass but
    // disappears on dark, which takes a stronger bead and a white glyph.
    private var litGlyph: Color { colorScheme == .dark ? .white : .accentColor }
    private var beadTint: Double { colorScheme == .dark ? 0.62 : 0.14 }

    var body: some View {
        let placement = placement
        HStack(spacing: Self.capsuleGap) {
            ForEach(Array(capsules.enumerated()), id: \.offset) { _, tools in
                HStack(spacing: Self.spacing) {
                    ForEach(tools) { tool in
                        button(tool)
                            .padding(.leading, tool.startsGroup ? groupGap : 0)
                    }
                }
                .padding(.horizontal, Self.inset)
            }
        }
        .frame(height: Self.height)
        .fixedSize()
        .background(alignment: .leading) {
            // One bead that slides. Glass that changes owner through
            // `glassEffectID` cross-fades here instead, and leaves its rim
            // behind on the old tool for a moment.
            if let lit, let x = placement.offsets[lit] {
                Color.clear
                    .frame(width: Self.side, height: Self.side)
                    .glassEffect(.clear.tint(Color.accentColor.opacity(beadTint)), in: .circle)
                    .offset(x: x)
            }
        }
        // One piece of glass for all the capsules, so the bead lies in the
        // same layer wherever it goes.
        .glassEffect(.regular, in: CapsuleRun(spans: placement.spans))
        .modifier(OptionalGlassID(id: glassID, namespace: glass))
        .motion(.morphQuick, value: lit)
    }

    /// Where each tool's bead and each capsule sit.
    private var placement: (offsets: [Tool: CGFloat], spans: [ClosedRange<CGFloat>]) {
        var offsets: [Tool: CGFloat] = [:]
        var spans: [ClosedRange<CGFloat>] = []
        var x: CGFloat = 0
        for tools in capsules {
            let start = x
            x += Self.inset
            for (index, tool) in tools.enumerated() {
                if index > 0 { x += Self.spacing }
                if tool.startsGroup { x += groupGap }
                offsets[tool] = x
                x += Self.side
            }
            x += Self.inset
            spans.append(start...x)
            x += Self.capsuleGap
        }
        return (offsets, spans)
    }

    private func button(_ tool: Tool) -> some View {
        let isLit = lit == tool
        return Button {
            onPick(tool)
        } label: {
            Image(systemName: tool.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isLit ? litGlyph : Palette.secondaryLabel)
                .frame(width: Self.side, height: Self.side)
                .background {
                    if !isLit, hovered == tool {
                        Circle().fill(Color.primary.opacity(0.05))
                    }
                }
                .contentShape(Circle())
                .onHover { isOver in
                    if isOver { hovered = tool } else if hovered == tool { hovered = nil }
                }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(tool.help)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }
}

/// Capsules side by side, as one shape.
private struct CapsuleRun: Shape {
    let spans: [ClosedRange<CGFloat>]

    func path(in rect: CGRect) -> Path {
        Path { path in
            for span in spans {
                let capsule = CGRect(
                    x: rect.minX + span.lowerBound, y: rect.minY,
                    width: span.upperBound - span.lowerBound, height: rect.height
                )
                path.addRoundedRect(
                    in: capsule,
                    cornerSize: CGSize(width: rect.height / 2, height: rect.height / 2)
                )
            }
        }
    }
}

private struct OptionalGlassID: ViewModifier {
    let id: String?
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let id, let namespace {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}
