import CoreGraphics

/// Finds black bars encoded into the picture, and decides when they are real enough to zoom past.
public struct BlackBars: Equatable, Sendable {
    /// The black share of the frame on each side: `width` for left and right, `height` for top and bottom.
    public private(set) var inset = CGSize.zero
    private var candidate: CGSize?
    private var seen = 0
    public init() {}

    /// One look at a frame.
    public struct Sample: Equatable, Sendable {
        /// Nothing is drawn within this distance of the edges.
        public var empty: CGSize
        /// The picture starts there with a long straight edge, so it is a bar and not a dark scene or a title card.
        public var isBar: Bool
        public init(empty: CGSize, isBar: Bool) { self.empty = empty; self.isBar = isBar }
    }

    private static let tolerance = 0.006
    /// Bars must outlast short cuts before the picture grows.
    private static let confirmations = 3

    /// A different format has been seen but not yet confirmed. Looking again soon settles it.
    public var undecided: Bool { candidate.map { !Self.close($0, inset) } ?? false }

    public mutating func add(_ sample: Sample) {
        // Something is being cut off. Give way at once, whatever it is.
        if sample.empty.width < inset.width - Self.tolerance || sample.empty.height < inset.height - Self.tolerance {
            inset = sample.isBar ? CGSize(width: min(inset.width, sample.empty.width), height: min(inset.height, sample.empty.height)) : .zero
            candidate = nil
            return
        }
        guard sample.isBar else { candidate = nil; return }
        if let candidate, Self.close(candidate, sample.empty) { seen += 1 } else { candidate = sample.empty; seen = 1 }
        if seen >= Self.confirmations, !Self.close(inset, sample.empty) { inset = sample.empty }
    }

    private static func close(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// A picture this close to the shape of the window fills it, at the cost of a sliver on two sides.
    /// Cinema formats up to 2.40:1 need 10% on a phone. 16:9 needs 18% and stays whole.
    private static let sacrifice = 0.1

    /// How much larger the picture can be shown before its real edges reach the window or the canvas.
    /// `picture` is the size on screen including the bars.
    public func zoom(picture: CGSize, window: CGSize, canvas: CGSize, filling: Bool) -> Double {
        let width = picture.width * (1 - 2 * inset.width), height = picture.height * (1 - 2 * inset.height)
        guard width > 0, height > 0 else { return 1 }
        let across = min(window.width, canvas.width) / width, down = min(window.height, canvas.height) / height
        let whole = max(1, min(across, down)), full = max(across, down)
        let fills = canvas.width >= window.width - 1 && canvas.height >= window.height - 1
        return filling && fills && full > whole && 1 - whole / full <= Self.sacrifice ? full : whole
    }

    /// Reads a BGR0 frame. Returns nil when the frame is all black and says nothing.
    public static func sample(_ pixels: UnsafeRawPointer, width: Int, height: Int, stride: Int) -> Sample? {
        guard width >= 64, height >= 64, stride >= width * 4 else { return nil }
        let probes = 128
        func lit(_ x: Int, _ y: Int) -> Bool {
            let at = y * stride + x * 4
            return max(pixels.load(fromByteOffset: at, as: UInt8.self), pixels.load(fromByteOffset: at + 1, as: UInt8.self),
                       pixels.load(fromByteOffset: at + 2, as: UInt8.self)) > 14
        }
        /// How many probes along a line are not black.
        func count(_ line: Int, rows: Bool) -> Int {
            let length = rows ? width : height
            return (0..<probes).reduce(0) { total, probe in
                let along = (2 * probe + 1) * length / (2 * probes)
                return total + ((rows ? lit(along, line) : lit(line, along)) ? 1 : 0)
            }
        }
        /// Distance to the first drawn line from one side, and whether a long edge starts there.
        func edge(rows: Bool, reversed: Bool) -> (depth: Int, straight: Bool)? {
            let size = rows ? height : width
            guard let depth = (0..<size).first(where: { count(reversed ? size - 1 - $0 : $0, rows: rows) > 1 }) else { return nil }
            // A soft or scaled edge takes a few lines to reach full strength.
            let reach = min(size - 1, depth + max(3, size / 180))
            let most = (depth...reach).map { count(reversed ? size - 1 - $0 : $0, rows: rows) }.max() ?? 0
            return (depth, most >= probes / 2)
        }
        guard let top = edge(rows: true, reversed: false), let bottom = edge(rows: true, reversed: true),
              let left = edge(rows: false, reversed: false), let right = edge(rows: false, reversed: true) else { return nil }
        // Zooming keeps the centre, so only the bar both sides share can go.
        var empty = CGSize(width: Double(min(left.depth, right.depth)) / Double(width),
                           height: Double(min(top.depth, bottom.depth)) / Double(height))
        // Encoders leave a few black lines at the border. Those are not bars.
        if empty.width < 0.01 { empty.width = 0 }
        if empty.height < 0.01 { empty.height = 0 }
        func bar(_ a: (depth: Int, straight: Bool), _ b: (depth: Int, straight: Bool), _ size: Int, _ share: Double) -> Bool {
            share == 0 || (a.straight && b.straight && Double(abs(a.depth - b.depth)) <= 0.02 * Double(size) && share <= 0.2)
        }
        return Sample(empty: empty, isBar: bar(top, bottom, height, empty.height) && bar(left, right, width, empty.width))
    }
}
