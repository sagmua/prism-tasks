import Combine
import SwiftUI

struct CompletionCelebration: ViewModifier {
    let store: TaskStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bursts: [Burst] = []

    private struct Particle {
        let x: CGFloat
        let y: CGFloat
        let drift: CGFloat
        let lift: CGFloat
        let angle: Double
        let spin: Double
        let width: CGFloat
        let height: CGFloat
        let color: Color
    }

    private struct Burst {
        static let duration = 0.68
        let id = UUID()
        let started = Date.now
        let particles: [Particle]

        init(moving: Bool) {
            let colors = [Color(rgb: 0x9E7CF8), Color(rgb: 0x6246BA), Color(rgb: 0xF08EAE),
                          Color(rgb: 0xF4B564), Color(rgb: 0x38BFB0), Color(rgb: 0x629CF0)]
            particles = moving ? (0..<78).map { index in
                Particle(x: CGFloat(index) / 78 + .random(in: 0...0.013), y: .random(in: 0.20...0.67),
                         drift: .random(in: -0.18...0.18), lift: .random(in: 0.13...0.47),
                         angle: .random(in: 0...360), spin: .random(in: -630...630),
                         width: .random(in: 3...8), height: .random(in: 3...11),
                         color: colors[index % colors.count])
            } : []
        }
    }

    func body(content: Content) -> some View {
        content.overlay {
            if !bursts.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
                    Canvas { context, size in
                        for burst in bursts {
                            let progress = timeline.date.timeIntervalSince(burst.started) / Burst.duration
                            guard (0..<1).contains(progress) else { continue }
                            paint(burst, progress: progress, size: size, context: context)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task(id: bursts.last?.id) {
                    do { try await Task.sleep(for: .milliseconds(700)) }
                    catch { return }
                    bursts.removeAll()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .prismTaskCompleted, object: store)) { _ in
            let now = Date.now
            bursts.removeAll { now.timeIntervalSince($0.started) > Burst.duration }
            bursts = Array(bursts.suffix(2)) + [Burst(moving: !reduceMotion)]
        }
    }

    private func paint(_ burst: Burst, progress: Double, size: CGSize, context: GraphicsContext) {
        let opacity = min(1, progress * 18) * min(1, (1 - progress) * 3)
        if burst.particles.isEmpty {
            let border = Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4),
                              cornerRadius: 13)
            context.stroke(border, with: .color(Color(rgb: 0x9E7CF8).opacity(opacity * 0.46)), lineWidth: 3)
            return
        }
        for particle in burst.particles {
            let x = size.width * (particle.x + particle.drift * progress)
            let y = size.height * (particle.y - particle.lift * progress + 0.52 * progress * progress)
            var piece = context
            piece.translateBy(x: x, y: y)
            piece.rotate(by: .degrees(particle.angle + particle.spin * progress))
            let rect = CGRect(x: -particle.width / 2, y: -particle.height / 2,
                              width: particle.width, height: particle.height)
            piece.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(particle.color.opacity(opacity * 0.9)))
        }
    }
}

private extension Notification.Name {
    static let prismTaskCompleted = Notification.Name("PrismTaskCompleted")
}

extension TaskStore {
    func toggleWithCelebration(_ key: TaskKey) async {
        guard !saving, let accountID = selectedID, let task = snapshot.item(key)?.task else { return }
        await toggle(key)
        if !task.isDone, accountID == selectedID, snapshot.item(key)?.task.isDone == true {
            NotificationCenter.default.post(name: .prismTaskCompleted, object: self)
        }
    }
}
