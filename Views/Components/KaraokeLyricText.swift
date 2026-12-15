import AppKit
import Foundation
import QuartzCore
import SwiftUI

enum KaraokeFontWeight: Equatable {
    case regular
    case semibold
    case bold

    var nsWeight: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .semibold: .semibold
        case .bold: .bold
        }
    }
}

extension LyricLine {
    var frameAlignment: Alignment {
        switch duetSide {
        case .left: .leading
        case .right: .trailing
        case nil: .center
        }
    }

    var swiftUITextAlignment: TextAlignment {
        switch duetSide {
        case .left: .leading
        case .right: .trailing
        case nil: .center
        }
    }

    var appKitTextAlignment: NSTextAlignment {
        switch duetSide {
        case .left: .left
        case .right: .right
        case nil: .center
        }
    }
}

struct KaraokeLyricText: View {
    let line: LyricLine
    let sampleTime: TimeInterval
    let isPlaying: Bool
    let fontName: String?
    let fontSize: CGFloat
    let fontWeight: KaraokeFontWeight
    let activeColor: Color
    let inactiveColor: Color
    let lineLimit: Int
    let lineSpacing: CGFloat
    let textAlignment: NSTextAlignment?
    let usesWordLift: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var anchor: KaraokePlaybackTimeAnchor
    private let clock: ContinuousClock

    init(
        line: LyricLine,
        sampleTime: TimeInterval,
        isPlaying: Bool,
        fontName: String? = nil,
        fontSize: CGFloat,
        fontWeight: KaraokeFontWeight,
        activeColor: Color,
        inactiveColor: Color,
        lineLimit: Int = 0,
        lineSpacing: CGFloat = 0,
        textAlignment: NSTextAlignment? = nil,
        usesWordLift: Bool = false
    ) {
        self.line = line
        self.sampleTime = sampleTime
        self.isPlaying = isPlaying
        self.fontName = fontName
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.activeColor = activeColor
        self.inactiveColor = inactiveColor
        self.lineLimit = lineLimit
        self.lineSpacing = lineSpacing
        self.textAlignment = textAlignment
        self.usesWordLift = usesWordLift

        let clock = ContinuousClock()
        self.clock = clock
        _anchor = State(initialValue: KaraokePlaybackTimeAnchor(
            sampleTime: sampleTime,
            sampleInstant: clock.now,
            isPlaying: isPlaying
        ))
    }

    var body: some View {
        let finished = line.endTime.map { sampleTime >= $0 } ?? false
        Group {
            if usesWordLift && !reduceMotion {
                // Update the AppKit renderer directly on each display refresh.
                renderer(displayAnchor: isPlaying && !finished ? anchor : nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying || finished)) { _ in
                    renderer(displayAnchor: nil)
                }
            }
        }
        .onChange(of: sampleTime) { _, newTime in resetAnchor(time: newTime, playing: isPlaying) }
        .onChange(of: isPlaying) { _, playing in
            anchor = anchor.reanchored(at: clock.now, isPlaying: playing, upperBound: line.endTime)
        }
        .onChange(of: line.id) { _, _ in resetAnchor(time: sampleTime, playing: isPlaying) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(line.text))
    }

    private func renderer(displayAnchor: KaraokePlaybackTimeAnchor?) -> some View {
        let renderTime = anchor.time(at: clock.now, upperBound: line.endTime)
        return KaraokeTextRepresentable(
            line: line,
            fillFractions: KaraokeTiming.fillFractions(for: line, at: renderTime) ?? [],
            displayAnchor: displayAnchor,
            fontName: fontName,
            fontSize: fontSize,
            fontWeight: fontWeight,
            activeColor: activeColor,
            inactiveColor: inactiveColor,
            lineLimit: lineLimit,
            lineSpacing: lineSpacing,
            textAlignment: textAlignment,
            usesWordLift: usesWordLift,
            reduceMotion: reduceMotion
        )
    }

    private func resetAnchor(time: TimeInterval, playing: Bool) {
        anchor = KaraokePlaybackTimeAnchor(sampleTime: time, sampleInstant: clock.now, isPlaying: playing)
    }
}

private struct KaraokeTextRepresentable: NSViewRepresentable {
    let line: LyricLine
    let fillFractions: [Double]
    let displayAnchor: KaraokePlaybackTimeAnchor?
    let fontName: String?
    let fontSize: CGFloat
    let fontWeight: KaraokeFontWeight
    let activeColor: Color
    let inactiveColor: Color
    let lineLimit: Int
    let lineSpacing: CGFloat
    let textAlignment: NSTextAlignment?
    let usesWordLift: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> KaraokeTextRendererView {
        let view = KaraokeTextRendererView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: KaraokeTextRendererView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: KaraokeTextRendererView, coordinator: ()) {
        nsView.setDisplayAnchor(nil)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: KaraokeTextRendererView,
        context: Context
    ) -> CGSize? {
        // A horizontally fixed single line needs its full width for the desktop viewport.
        let width = proposal.width ?? (lineLimit == 1 ? nsView.singleLineWidth : 1)
        return nsView.fittingSize(forWidth: max(1, width))
    }

    private func update(_ view: KaraokeTextRendererView) {
        view.configure(
            line: line,
            fillFractions: fillFractions,
            fontName: fontName,
            fontSize: fontSize,
            fontWeight: fontWeight,
            activeColor: activeColor,
            inactiveColor: inactiveColor,
            lineLimit: lineLimit,
            lineSpacing: lineSpacing,
            textAlignment: textAlignment,
            usesWordLift: usesWordLift,
            reduceMotion: reduceMotion
        )
        view.setDisplayAnchor(displayAnchor)
    }
}

struct KaraokeGlyphCluster {
    let characterRange: NSRange
    let glyphRange: NSRange
    let segmentIndices: [Int]

    func fillFraction(
        segments: [LyricTimingSegment],
        fillFractions: [Double]
    ) -> Double {
        var completedDuration = 0.0
        var totalDuration = 0.0

        for index in segmentIndices where segments.indices.contains(index) && fillFractions.indices.contains(index) {
            let duration = segments[index].duration
            guard duration.isFinite, duration > 0 else { continue }
            totalDuration += duration
            completedDuration += duration * min(1, max(0, fillFractions[index]))
        }

        if totalDuration > 0 {
            return min(1, max(0, completedDuration / totalDuration))
        }
        return segmentIndices.allSatisfy {
            fillFractions.indices.contains($0) && fillFractions[$0] >= 1
        } ? 1 : 0
    }
}

enum KaraokeGlyphClusterLayout {
    static func clusters(
        for line: LyricLine,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) -> [KaraokeGlyphCluster]? {
        guard let segments = line.timingSegments, !segments.isEmpty else { return nil }
        layoutManager.ensureLayout(for: textContainer)

        var clusters: [KaraokeGlyphCluster] = []
        var startIndex = line.text.startIndex
        for (segmentIndex, segment) in segments.enumerated() {
            guard let endIndex = line.text.index(
                startIndex,
                offsetBy: segment.text.count,
                limitedBy: line.text.endIndex
            ), String(line.text[startIndex..<endIndex]) == segment.text else {
                return nil
            }

            let characterRange = NSRange(startIndex..<endIndex, in: line.text)
            startIndex = endIndex
            var actualCharacterRange = NSRange(location: NSNotFound, length: 0)
            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: characterRange,
                actualCharacterRange: &actualCharacterRange
            )
            guard actualCharacterRange.location != NSNotFound,
                  actualCharacterRange.length > 0,
                  glyphRange.location != NSNotFound,
                  glyphRange.length > 0 else {
                return nil
            }

            if let last = clusters.last,
               last.characterRange == actualCharacterRange,
               last.glyphRange == glyphRange {
                clusters[clusters.count - 1] = KaraokeGlyphCluster(
                    characterRange: last.characterRange,
                    glyphRange: last.glyphRange,
                    segmentIndices: last.segmentIndices + [segmentIndex]
                )
            } else {
                clusters.append(KaraokeGlyphCluster(
                    characterRange: actualCharacterRange,
                    glyphRange: glyphRange,
                    segmentIndices: [segmentIndex]
                ))
            }
        }

        guard startIndex == line.text.endIndex else { return nil }
        return clusters
    }
}

final class KaraokeTextRendererView: NSView {
    private struct WordFragment {
        let rect: NSRect
        let imageRect: NSRect
        let baseImage: CGImage
        let activeImage: CGImage
    }

    private struct Configuration {
        let line: LyricLine
        let fontName: String?
        let fontSize: CGFloat
        let fontWeight: KaraokeFontWeight
        let activeColor: NSColor
        let inactiveColor: NSColor
        let lineLimit: Int
        let lineSpacing: CGFloat
        let textAlignment: NSTextAlignment
        let usesWordLift: Bool

        func matches(_ other: Configuration) -> Bool {
            line == other.line
                && fontName == other.fontName
                && fontSize == other.fontSize
                && fontWeight == other.fontWeight
                && activeColor.isEqual(other.activeColor)
                && inactiveColor.isEqual(other.inactiveColor)
                && lineLimit == other.lineLimit
                && lineSpacing == other.lineSpacing
                && textAlignment == other.textAlignment
                && usesWordLift == other.usesWordLift
        }
    }

    private let baseStorage = NSTextStorage()
    private let baseLayout = NSLayoutManager()
    private let baseContainer = NSTextContainer(size: .zero)
    private let activeStorage = NSTextStorage()
    private let activeLayout = NSLayoutManager()
    private let activeContainer = NSTextContainer(size: .zero)

    private var line = LyricLine(text: "", startTime: 0)
    private var fillFractions: [Double] = []
    private var reduceMotion = false
    private var configuration: Configuration?
    private var glyphClusters: [KaraokeGlyphCluster]?
    private var wordImages: [NSRange: [WordFragment]] = [:]
    private var needsGlyphClusterRebuild = true

    private var displayAnchor: KaraokePlaybackTimeAnchor?
    private var wordDisplayLink: CADisplayLink?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setDisplayAnchor(displayAnchor)
    }

    func setDisplayAnchor(_ anchor: KaraokePlaybackTimeAnchor?) {
        displayAnchor = anchor
        guard window != nil, anchor?.isPlaying == true, fillFractions.contains(where: { $0 < 1 }) else {
            wordDisplayLink?.invalidate()
            wordDisplayLink = nil
            return
        }
        guard wordDisplayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(refreshWordProgress(_:)))
        link.add(to: .main, forMode: .common)
        wordDisplayLink = link
    }

    @objc private func refreshWordProgress(_ link: CADisplayLink) {
        guard let displayAnchor else { return }
        let time = displayAnchor.time(at: ContinuousClock.now, upperBound: line.endTime)
        let fractions = KaraokeTiming.fillFractions(for: line, at: time) ?? []
        guard fractions != fillFractions else { return }
        fillFractions = fractions
        needsDisplay = true
        if fractions.allSatisfy({ $0 >= 1 }) { setDisplayAnchor(nil) }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUpTextKit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUpTextKit()
    }

    private func setUpTextKit() {
        baseStorage.addLayoutManager(baseLayout)
        baseLayout.addTextContainer(baseContainer)
        activeStorage.addLayoutManager(activeLayout)
        activeLayout.addTextContainer(activeContainer)
        for container in [baseContainer, activeContainer] {
            container.lineFragmentPadding = 0
        }
        setAccessibilityElement(false)
    }

    func configure(
        line: LyricLine,
        fillFractions: [Double],
        fontName: String?,
        fontSize: CGFloat,
        fontWeight: KaraokeFontWeight,
        activeColor: Color,
        inactiveColor: Color,
        lineLimit: Int,
        lineSpacing: CGFloat,
        textAlignment: NSTextAlignment? = nil,
        usesWordLift: Bool = false,
        reduceMotion: Bool = false
    ) {
        let newFillFractions = fillFractions
        let newConfiguration = Configuration(
            line: line,
            fontName: fontName,
            fontSize: fontSize,
            fontWeight: fontWeight,
            activeColor: NSColor(activeColor),
            inactiveColor: NSColor(inactiveColor),
            lineLimit: lineLimit,
            lineSpacing: lineSpacing,
            textAlignment: textAlignment ?? line.appKitTextAlignment,
            usesWordLift: usesWordLift
        )

        if let configuration, configuration.matches(newConfiguration) {
            if self.fillFractions != newFillFractions || self.reduceMotion != reduceMotion {
                self.fillFractions = newFillFractions
                self.reduceMotion = reduceMotion
                needsDisplay = true
            }
            return
        }

        configuration = newConfiguration
        self.line = line
        self.fillFractions = newFillFractions
        self.reduceMotion = reduceMotion

        let font = makeFont(name: fontName, size: fontSize, weight: fontWeight.nsWeight)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = newConfiguration.textAlignment
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = lineLimit == 1 ? .byTruncatingTail : .byWordWrapping

        baseStorage.setAttributedString(NSAttributedString(
            string: line.text,
            attributes: [
                .font: font,
                .foregroundColor: newConfiguration.inactiveColor,
                .paragraphStyle: paragraph,
            ]
        ))
        activeStorage.setAttributedString(NSAttributedString(
            string: line.text,
            attributes: [
                .font: font,
                .foregroundColor: newConfiguration.activeColor,
                .paragraphStyle: paragraph,
            ]
        ))

        for container in [baseContainer, activeContainer] {
            container.maximumNumberOfLines = lineLimit
            container.lineBreakMode = paragraph.lineBreakMode
        }
        updateContainerWidth(max(1, bounds.width))
        glyphClusters = nil
        wordImages.removeAll()
        needsGlyphClusterRebuild = true
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        updateContainerWidth(max(1, bounds.width))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        wordImages.removeAll()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        wordImages.removeAll()
        needsDisplay = true
    }

    var singleLineWidth: CGFloat {
        ceil(baseStorage.size().width) + 2
    }

    func fittingSize(forWidth width: CGFloat) -> CGSize {
        updateContainerWidth(width)
        baseLayout.ensureLayout(for: baseContainer)
        let used = baseLayout.usedRect(for: baseContainer)
        return CGSize(width: width, height: max(1, ceil(used.height)) + wordLiftHeadroom * 2)
    }

    override var intrinsicContentSize: NSSize {
        fittingSize(forWidth: max(1, bounds.width))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        baseLayout.ensureLayout(for: baseContainer)
        activeLayout.ensureLayout(for: activeContainer)

        let used = baseLayout.usedRect(for: baseContainer)
        let origin = NSPoint(x: 0, y: max(0, (bounds.height - used.height) / 2 - used.minY))
        let baseGlyphs = baseLayout.glyphRange(for: baseContainer)
        guard let segments = line.timingSegments,
              segments.count == fillFractions.count else {
            baseLayout.drawGlyphs(forGlyphRange: baseGlyphs, at: origin)
            return
        }

        if needsGlyphClusterRebuild {
            glyphClusters = KaraokeGlyphClusterLayout.clusters(
                for: line,
                layoutManager: activeLayout,
                textContainer: activeContainer
            )
            needsGlyphClusterRebuild = false
        }

        guard let clusters = glyphClusters else {
            baseLayout.drawGlyphs(forGlyphRange: baseGlyphs, at: origin)
            activeLayout.drawGlyphs(forGlyphRange: baseGlyphs, at: origin)
            return
        }

        if configuration?.usesWordLift == true {
            drawLiftedWords(clusters: clusters, segments: segments, origin: origin)
            return
        }

        baseLayout.drawGlyphs(forGlyphRange: baseGlyphs, at: origin)

        var completedGlyphRanges: [NSRange] = []
        var partialCluster: (cluster: KaraokeGlyphCluster, fraction: Double)?
        for cluster in clusters {
            let fraction = cluster.fillFraction(segments: segments, fillFractions: fillFractions)
            if fraction >= 1, partialCluster == nil {
                if let last = completedGlyphRanges.last,
                   NSMaxRange(last) == cluster.glyphRange.location {
                    completedGlyphRanges[completedGlyphRanges.count - 1] = NSUnionRange(last, cluster.glyphRange)
                } else {
                    completedGlyphRanges.append(cluster.glyphRange)
                }
            } else if fraction > 0, partialCluster == nil {
                partialCluster = (cluster, fraction)
            }
        }

        for glyphRange in completedGlyphRanges {
            activeLayout.drawGlyphs(forGlyphRange: glyphRange, at: origin)
        }

        if let partialCluster {
            var clipRect = activeLayout.boundingRect(
                forGlyphRange: partialCluster.cluster.glyphRange,
                in: activeContainer
            )
            clipRect.origin.x += origin.x
            clipRect.origin.y += origin.y
            clipRect.size.width *= CGFloat(partialCluster.fraction)
            if clipRect.width > 0, clipRect.height > 0 {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: clipRect).addClip()
                activeLayout.drawGlyphs(
                    forGlyphRange: partialCluster.cluster.glyphRange,
                    at: origin
                )
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    private var wordLiftHeadroom: CGFloat {
        guard let configuration, configuration.usesWordLift else { return 0 }
        return KaraokeWordLift.maximumOffset(fontSize: configuration.fontSize)
    }

    private func drawLiftedWords(
        clusters: [KaraokeGlyphCluster],
        segments: [LyricTimingSegment],
        origin: NSPoint
    ) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        // Pixel-align the resting displacement so the moving image joins the
        // directly drawn, completed words without a final positional jump.
        let maximumLift = (wordLiftHeadroom * scale).rounded() / scale
        for cluster in clusters {
            let progress = cluster.fillFraction(segments: segments, fillFractions: fillFractions)
            let lift = reduceMotion ? 0 : maximumLift * KaraokeWordLift.fraction(for: progress)
            let liftedOrigin = NSPoint(x: origin.x, y: origin.y - lift)

            // Cache only the word being sung. The same images support a soft
            // sweep with Reduce Motion enabled, without moving its baseline.
            if progress > 0, progress < 1,
               let context = NSGraphicsContext.current?.cgContext {
                if wordImages[cluster.glyphRange] == nil {
                    wordImages[cluster.glyphRange] = makeWordImages(cluster: cluster, scale: scale)
                }
                if let fragments = wordImages[cluster.glyphRange] {
                    let totalWidth = fragments.reduce(CGFloat(0)) { $0 + $1.rect.width }
                    var precedingWidth: CGFloat = 0
                    for fragment in fragments {
                        let imageRect = fragment.imageRect.offsetBy(dx: liftedOrigin.x, dy: liftedOrigin.y)
                        drawWordImage(fragment.baseImage, in: imageRect, context: context)
                        drawSoftSweep(
                            in: imageRect,
                            textMinX: fragment.rect.minX + liftedOrigin.x,
                            precedingWidth: precedingWidth,
                            totalWidth: totalWidth,
                            progress: progress,
                            context: context
                        ) {
                            drawWordImage(fragment.activeImage, in: imageRect, context: context)
                        }
                        precedingWidth += fragment.rect.width
                    }
                    continue
                }
            }

            // Also serves as a fallback if a bitmap could not be allocated.
            // Move both colors together so no dim copy remains at the old baseline.
            baseLayout.drawGlyphs(forGlyphRange: cluster.glyphRange, at: liftedOrigin)
            if progress >= 1 {
                activeLayout.drawGlyphs(forGlyphRange: cluster.glyphRange, at: liftedOrigin)
            } else if progress > 0 {
                drawPartialWord(cluster: cluster, progress: progress, origin: liftedOrigin)
            }
        }
    }

    private func makeWordImages(cluster: KaraokeGlyphCluster, scale: CGFloat) -> [WordFragment]? {
        var ranges: [NSRange] = []
        activeLayout.enumerateLineFragments(forGlyphRange: cluster.glyphRange) { _, _, _, range, _ in
            let intersection = NSIntersectionRange(range, cluster.glyphRange)
            if intersection.length > 0 { ranges.append(intersection) }
        }
        var fragments: [WordFragment] = []
        for range in ranges {
            let rect = activeLayout.boundingRect(forGlyphRange: range, in: activeContainer)
            // Include antialiased edges and align the cached pixels to the
            // text layout. Only the image's destination moves each frame.
            let padded = rect.insetBy(dx: -2, dy: -2)
            let imageRect = NSRect(
                x: floor(padded.minX * scale) / scale,
                y: floor(padded.minY * scale) / scale,
                width: (ceil(padded.maxX * scale) - floor(padded.minX * scale)) / scale,
                height: (ceil(padded.maxY * scale) - floor(padded.minY * scale)) / scale
            )
            guard let base = wordImage(layout: baseLayout, range: range, rect: imageRect, scale: scale),
                  let active = wordImage(layout: activeLayout, range: range, rect: imageRect, scale: scale) else {
                return nil
            }
            fragments.append(WordFragment(rect: rect, imageRect: imageRect, baseImage: base, activeImage: active))
        }
        return fragments
    }

    private func wordImage(layout: NSLayoutManager, range: NSRange, rect: NSRect, scale: CGFloat) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int((rect.width * scale).rounded()), height: Int((rect.height * scale).rounded()),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layout.drawGlyphs(forGlyphRange: range, at: NSPoint(x: -rect.minX, y: -rect.minY))
        return context.makeImage()
    }

    private func drawWordImage(_ image: CGImage, in rect: NSRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        // TextKit snaps glyph origins to pixels. Moving a cached image instead
        // preserves fractional vertical positions throughout the small lift.
        context.interpolationQuality = .high
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: NSRect(origin: .zero, size: rect.size))
    }

    private func drawPartialWord(cluster: KaraokeGlyphCluster, progress: Double, origin: NSPoint) {
        // A timing segment can wrap onto several visual lines. Fill those
        // fragments in reading order instead of clipping their combined rectangle.
        var fragments: [(range: NSRange, rect: NSRect)] = []
        activeLayout.enumerateLineFragments(forGlyphRange: cluster.glyphRange) { _, _, _, range, _ in
            let intersection = NSIntersectionRange(range, cluster.glyphRange)
            guard intersection.length > 0 else { return }
            let rect = self.activeLayout.boundingRect(forGlyphRange: intersection, in: self.activeContainer)
            fragments.append((intersection, rect))
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let totalWidth = fragments.reduce(CGFloat(0)) { $0 + $1.rect.width }
        var precedingWidth: CGFloat = 0
        for fragment in fragments {
            let rect = fragment.rect.offsetBy(dx: origin.x, dy: origin.y)
            drawSoftSweep(
                in: rect.insetBy(dx: -2, dy: -2),
                textMinX: rect.minX,
                precedingWidth: precedingWidth,
                totalWidth: totalWidth,
                progress: progress,
                context: context
            ) {
                activeLayout.drawGlyphs(forGlyphRange: fragment.range, at: origin)
            }
            precedingWidth += fragment.rect.width
        }
    }

    private func drawSoftSweep(
        in rect: NSRect,
        textMinX: CGFloat,
        precedingWidth: CGFloat,
        totalWidth: CGFloat,
        progress: Double,
        context: CGContext,
        draw: () -> Void
    ) {
        guard totalWidth > 0,
              let gradient = Self.sweepGradient else { return }
        let feather = min((configuration?.fontSize ?? 36) * 0.6, totalWidth * 0.65)
        // Travel from fully outside the leading edge to fully outside the
        // trailing edge, so starting/finishing a word never pops in brightness.
        // Unroll wrapped fragments into one continuous reading-order sweep.
        let edge = textMinX - precedingWidth + (totalWidth + feather) * progress
        context.saveGState()
        context.clip(to: rect)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: edge - feather, y: rect.midY),
            end: CGPoint(x: edge, y: rect.midY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static let sweepGradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
        locations: [0, 1]
    )

    private func updateContainerWidth(_ width: CGFloat) {
        let size = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        guard baseContainer.containerSize != size || activeContainer.containerSize != size else {
            return
        }
        baseContainer.containerSize = size
        activeContainer.containerSize = size
        glyphClusters = nil
        wordImages.removeAll()
        needsGlyphClusterRebuild = true
    }

    private func makeFont(name: String?, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if let name {
            let descriptor = NSFontDescriptor(name: name, size: size).addingAttributes([
                .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]
            ])
            if let font = NSFont(descriptor: descriptor, size: size) {
                return font
            }
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }
}
