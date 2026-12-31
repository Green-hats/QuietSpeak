import SwiftUI

struct GlassDockContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: spacing) {
                    content()
                }
            } else {
                content()
            }
        #else
            content()
        #endif
    }
}

struct VoiceDockSurface: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: .capsule)
            } else {
                legacySurface(content)
            }
        #else
            legacySurface(content)
        #endif
    }

    private func legacySurface(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator.opacity(0.45), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
    }
}

struct InteractiveGlassCapsule: ViewModifier {
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let glass = interactive ? Glass.regular.interactive() : Glass.regular
                content.glassEffect(tint.map { glass.tint($0) } ?? glass, in: .capsule)
            } else {
                legacyCapsule(content)
            }
        #else
            legacyCapsule(content)
        #endif
    }

    private func legacyCapsule(_ content: Content) -> some View {
        content
            .background {
                if let tint {
                    Capsule().fill(tint.opacity(0.18))
                } else {
                    Capsule().fill(.regularMaterial)
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    (tint ?? Color.secondary).opacity(0.28), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }
}

struct WarningGlassSurface: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular.tint(.orange.opacity(0.25)), in: .capsule)
            } else {
                legacyWarning(content)
            }
        #else
            legacyWarning(content)
        #endif
    }

    private func legacyWarning(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().fill(Color.orange.opacity(0.10)))
            .overlay(Capsule().strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75))
    }
}

struct GlassActionButtonModifier: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                if prominent {
                    content.buttonStyle(.glassProminent)
                } else {
                    content.buttonStyle(.glass)
                }
            } else {
                legacyStyle(content)
            }
        #else
            legacyStyle(content)
        #endif
    }

    @ViewBuilder private func legacyStyle(_ content: Content) -> some View {
        if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func voiceDockSurface() -> some View {
        modifier(VoiceDockSurface())
    }

    func interactiveGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        modifier(InteractiveGlassCapsule(tint: tint, interactive: interactive))
    }

    func warningGlassSurface() -> some View {
        modifier(WarningGlassSurface())
    }

    func glassActionButton(prominent: Bool = false) -> some View {
        modifier(GlassActionButtonModifier(prominent: prominent))
    }

    @ViewBuilder func softBottomScrollEdge() -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                self.scrollEdgeEffectStyle(.soft, for: .bottom)
            } else {
                self
            }
        #else
            self
        #endif
    }

    @ViewBuilder func hideTopScrollEdge() -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                self.scrollEdgeEffectHidden(true, for: .top)
            } else {
                self
            }
        #else
            self
        #endif
    }

    @ViewBuilder func morphingGlassID<ID: Hashable & Sendable>(
        _ id: ID, in namespace: Namespace.ID
    ) -> some View {
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                self.glassEffectID(id, in: namespace)
            } else {
                self
            }
        #else
            self
        #endif
    }
}
