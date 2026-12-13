import CoreGraphics

/// Consumes complete contact snapshots in display points, never individual mouse moves.
struct TabletGestures {
    enum Action: Equatable {
        case click(CGPoint)
        case scrollBegin(CGPoint), scrollChange(CGPoint, CGSize), scrollEnd(CGPoint)
        case zoom(CGPoint, inward: Bool)
    }

    private enum State {
        case idle, tap(CGPoint), scroll(anchor: CGPoint, last: CGPoint), pinch(CGFloat), ignoreUntilLift
    }

    private var state = State.idle

    mutating func update(_ points: [CGPoint], cancelled: Bool = false) -> [Action] {
        if cancelled || points.isEmpty {
            defer { state = points.isEmpty ? .idle : .ignoreUntilLift }
            switch state {
            case .tap(let p) where !cancelled: return [.click(p)]
            case .scroll(let anchor, _): return [.scrollEnd(anchor)]
            default: return []
            }
        }
        if case .ignoreUntilLift = state { return [] }
        if points.count != 1 {
            var actions: [Action] = []
            if case .scroll(let anchor, _) = state { actions.append(.scrollEnd(anchor)) }
            guard points.count == 2 else { state = .ignoreUntilLift; return actions }
            let a = points[0], b = points[1]
            // A minimum span keeps nearly coincident contacts from amplifying sensor jitter.
            let span = max(16, hypot(a.x - b.x, a.y - b.y))
            if case .pinch(let baseline) = state {
                let ratio = span / baseline
                guard ratio >= 1.20 || ratio <= 1 / 1.20 else { return actions }
                actions.append(.zoom(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), inward: ratio < 1))
            }
            state = .pinch(span)
            return actions
        }
        let p = points[0]
        switch state {
        case .idle: state = .tap(p)
        case .tap(let start):
            guard hypot(p.x - start.x, p.y - start.y) > 6 else { return [] }
            state = .scroll(anchor: start, last: p)
            return [.scrollBegin(start), .scrollChange(start, CGSize(width: p.x - start.x, height: p.y - start.y))]
        case .scroll(let anchor, let last):
            state = .scroll(anchor: anchor, last: p)
            return [.scrollChange(anchor, CGSize(width: p.x - last.x, height: p.y - last.y))]
        case .pinch: state = .ignoreUntilLift
        case .ignoreUntilLift: break
        }
        return []
    }
}
