import AppKit

/// Client→server, after the type byte: buttons held (1 byte, see
/// MouseTracker.Button), then four little-endian floats: the position from 0 to
/// 1, and the wheel's notches to the right and up since the last message.
struct MouseMessage: Equatable {
    static let length = 17

    var x: Float
    var y: Float
    var buttons: UInt8 = 0
    var wheelX: Float = 0
    var wheelY: Float = 0

    /// `body` is `length` bytes; nil if they hold something that is no number.
    static func parse(_ body: Data) -> MouseMessage? {
        let bytes = [UInt8](body)
        guard bytes.count == length else { return nil }
        let values = (0..<4).map { index -> Float in
            let at = 1 + index * 4
            return Float(bitPattern: bytes[at..<at + 4].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        }
        guard values.allSatisfy(\.isFinite) else { return nil }
        return MouseMessage(x: min(max(values[0], 0), 1), y: min(max(values[1], 0), 1), buttons: bytes[0],
                            wheelX: min(max(values[2], -50), 50), wheelY: min(max(values[3], -50), 50))
    }
}

enum MouseAction: Equatable {
    case move
    case drag(MouseTracker.Button)
    case down(MouseTracker.Button, clicks: Int)
    case up(MouseTracker.Button, clicks: Int)
    /// In pixels, positive for left and up, as the Mac has it.
    case scroll(x: Int32, y: Int32)
}

/// Works out from the state the tablet sends what happened since the last one.
struct MouseTracker {
    enum Button: UInt8, CaseIterable {
        case left = 1, right = 2, middle = 4
    }

    static let pixelsPerNotch: CGFloat = 60
    private static let doubleClickDistance: CGFloat = 5

    private(set) var position: CGPoint = .zero
    private var held: [Button] = []
    private var clicks = 0
    private var lastDown: (button: Button, position: CGPoint, time: TimeInterval)?
    // A fine wheel sends parts of a notch: what is left of a pixel waits here.
    private var restX: CGFloat = 0
    private var restY: CGFloat = 0

    /// `pointer`: where the Mac's pointer is now. A finger, or the Mac's own
    /// mouse, may have moved it since the last message.
    mutating func actions(for message: MouseMessage, at point: CGPoint, pointer: CGPoint? = nil, time: TimeInterval,
                          doubleClickInterval: TimeInterval) -> [MouseAction] {
        var actions: [MouseAction] = []
        let strayed = held.isEmpty && pointer.map { hypot($0.x - point.x, $0.y - point.y) > 2 } ?? false
        if point != position || strayed {
            position = point
            actions.append(held.first.map { .drag($0) } ?? .move)
        }
        for button in Button.allCases {
            let isDown = message.buttons & button.rawValue != 0
            if isDown, !held.contains(button) {
                held.append(button)
                let again = lastDown.map {
                    $0.button == button && time - $0.time <= doubleClickInterval
                        && hypot(point.x - $0.position.x, point.y - $0.position.y) <= Self.doubleClickDistance
                } ?? false
                clicks = again ? clicks + 1 : 1
                lastDown = (button, point, time)
                actions.append(.down(button, clicks: clicks))
            } else if !isDown, held.contains(button) {
                held.removeAll { $0 == button }
                actions.append(.up(button, clicks: clicks))
            }
        }
        restX -= CGFloat(message.wheelX) * Self.pixelsPerNotch
        restY += CGFloat(message.wheelY) * Self.pixelsPerNotch
        let x = restX.rounded(.towardZero), y = restY.rounded(.towardZero)
        if x != 0 || y != 0 {
            restX -= x
            restY -= y
            actions.append(.scroll(x: Int32(x), y: Int32(y)))
        }
        return actions
    }

    /// For when the tablet is gone, or may no longer control the Mac.
    mutating func releaseAll() -> [MouseAction] {
        defer { held = [] }
        return held.map { .up($0, clicks: clicks) }
    }
}
