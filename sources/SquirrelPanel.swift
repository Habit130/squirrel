//
//  SquirrelPanel.swift
//  Squirrel
//
//  Created by Leo Liu on 5/10/24.
//

import AppKit

enum PanelInteraction {
  case select(Int)
  case page(Bool)
  case moveCaret(Bool)

  var operation: String? {
    switch self {
    case .select: return "mouse_selection"
    case .page: return "paging"
    case .moveCaret: return nil
    }
  }

  func perform(using api: RimeApi_stdbool, session: RimeSessionId) -> Bool {
    switch self {
    case .select(let index):
      return api.select_candidate_on_current_page(session, index)
    case .page(let previous):
      return api.change_page(session, previous)
    case .moveCaret(let forward):
      let position = api.get_caret_pos(session)
      guard let input = api.get_input(session) else { return false }
      if forward {
        guard position > 0 else { return false }
        api.set_caret_pos(session, position - 1)
      } else {
        guard position < String(cString: input).utf8.count else { return false }
        api.set_caret_pos(session, position + 1)
      }
      return true
    }
  }
}

final class SquirrelPanel: NSPanel {
  private let view: SquirrelView
  private let back: NSView
  var inputController: SquirrelInputController? {
    didSet { if oldValue !== inputController { resetInteraction() } }
  }
  private(set) var rollingMenu = RollingCommit.Menu.normal
  private(set) var published: CompositionPresentation?

  var position: NSRect
  private var screenRect: NSRect = .zero
  private var cachedScreenFrame: NSRect = .zero
  private var screenCacheValid = false
  private var screenParametersObserver: NSObjectProtocol?
  private var maxHeight: CGFloat = 0

  private var statusMessage: String = ""
  private var statusTimer: Timer?
  fileprivate var pendingHide: DispatchWorkItem?
  fileprivate var showEpoch: UInt64 = 0

  private var preedit: String = ""
  private var selRange: NSRange = .empty
  private var caretPos: Int = 0
  private var candidates: [String] = .init()
  private var firstCandidateBody: CandidateLine.Body?
  // periphery:ignore - isolated harness counts real panel.update returns
  private(set) var updateCompletionCount: UInt64 = 0
  // periphery:ignore - isolated harness reads the last published page state
  var fixtureCandidates: [String] { candidates }
  // periphery:ignore - isolated harness reads the last published page state
  var fixturePage: Int { page }
  // periphery:ignore - isolated harness reads the last published page state
  var fixtureLastPage: Bool { lastPage }
  // periphery:ignore - isolated harness reads the last published page state
  var fixturePreedit: String { preedit }
  private var comments: [String] = .init()
  private var labels: [String] = .init()
  private var index: Int = 0
  private var cursorIndex: Int = 0
  private var trackingScroll = false
  private var scrollDirection: CGVector = .zero
  private var scrollTime: Date = .distantPast
  private var page: Int = 0
  private var lastPage: Bool = true
  private var pressed: (candidate: Int?, caret: Int?, pageUp: Bool?)?

  init(position: NSRect) {
    self.position = position
    self.view = SquirrelView(frame: position)
    self.back = Self.makeBackgroundView()
    super.init(contentRect: position, styleMask: .nonactivatingPanel, backing: .buffered, defer: true)
    self.level = .init(Int(CGShieldingWindowLevel()))
    self.hasShadow = true
    self.isOpaque = false
    self.backgroundColor = .clear
    back.wantsLayer = true
    back.layer?.mask = view.shape
    let contentView = NSView()
    contentView.addSubview(back)
    contentView.addSubview(view)
    contentView.addSubview(view.textView)
    self.contentView = contentView
    screenParametersObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.screenCacheValid = false
    }
  }

  deinit {
    if let screenParametersObserver {
      NotificationCenter.default.removeObserver(screenParametersObserver)
    }
  }

  var linear: Bool {
    view.currentTheme.linear
  }
  var vertical: Bool {
    view.currentTheme.vertical
  }
  var inlinePreedit: Bool {
    view.currentTheme.inlinePreedit
  }
  var inlineCandidate: Bool {
    view.currentTheme.inlineCandidate
  }

  func showsFirstCandidate(inlinePreview: String?) -> Bool {
    guard isVisible, alphaValue > 0, contentView?.isHidden == false,
          page == 0, index == 0, cursorIndex == 0, let first = candidates.first else { return false }
    return firstCandidateBody?.displays(first, inlinePreview: inlinePreview) == true
  }

  // swiftlint:disable:next cyclomatic_complexity
  override func sendEvent(_ event: NSEvent) {
    // A queued exit or mouse-up can arrive after the menu was dismissed.
    // Do not redraw the previous page or act on its hit targets.
    guard published != nil, !ignoresMouseEvents, statusTimer == nil else {
      super.sendEvent(event)
      return
    }
    switch event.type {
    case .leftMouseDown:
      inputController?.cancelRollingCommit()
      // A press may be cancelled. Keep the engine's highlight for
      // mouse exit and the next keyboard selection.
      pressed = view.click(at: mousePosition())
    case .leftMouseUp:
      let down = pressed
      pressed = nil
      guard let down else { break }
      let (index, preeditIndex, pagingUp) = view.click(at: mousePosition())
      if let pagingUp, pagingUp == down.pageUp {
        _ = inputController?.page(up: pagingUp)
      } else if let preeditIndex, preeditIndex == down.caret, (0..<preedit.utf16.count).contains(preeditIndex) {
        if preeditIndex != caretPos { _ = inputController?.moveCaret(forward: preeditIndex < caretPos) }
      } else if let index, index == down.candidate, candidates.indices.contains(index) {
        _ = inputController?.selectCandidate(index)
      }
    case .mouseEntered:
      acceptsMouseMovedEvents = true
    case .mouseExited:
      acceptsMouseMovedEvents = false
      if cursorIndex != index {
        update(preedit: preedit, selRange: selRange, caretPos: caretPos, candidates: candidates, comments: comments, labels: labels, highlighted: index, page: page, lastPage: lastPage, update: false)
      }
      pressed = nil
    case .mouseMoved:
      let (index, _, _) = view.click(at: mousePosition())
      if let index = index, cursorIndex != index && index >= 0 && index < candidates.count {
        inputController?.cancelRollingCommit()
        update(preedit: preedit, selRange: selRange, caretPos: caretPos, candidates: candidates, comments: comments, labels: labels, highlighted: index, page: page, lastPage: lastPage, update: false)
      }
    case .scrollWheel:
      // A trackpad can keep sending deltas after the menu changed.
      // Only the page that saw the gesture begin may consume them.
      if event.phase == .began { trackingScroll = true }
      if event.phase == .cancelled {
        trackingScroll = false
        scrollDirection = .zero
      }
      guard trackingScroll || (event.phase.isEmpty && event.momentumPhase.isEmpty) else { break }
      inputController?.cancelRollingCommit()
      if event.phase == .began {
        scrollDirection = .zero
      } else if event.phase == .ended || (event.phase.isEmpty && !event.momentumPhase.isEmpty) {
        trackingScroll = false
        if abs(scrollDirection.dx) > abs(scrollDirection.dy) && abs(scrollDirection.dx) > 10 {
          _ = inputController?.page(up: (scrollDirection.dx < 0) == vertical)
        } else if abs(scrollDirection.dx) < abs(scrollDirection.dy) && abs(scrollDirection.dy) > 10 {
          _ = inputController?.page(up: scrollDirection.dy > 0)
        }
        scrollDirection = .zero
      } else if event.phase.isEmpty && event.momentumPhase.isEmpty {
        if scrollTime.timeIntervalSinceNow < -1 {
          scrollDirection = .zero
        }
        scrollTime = .now
        if (scrollDirection.dy >= 0 && event.scrollingDeltaY > 0) || (scrollDirection.dy <= 0 && event.scrollingDeltaY < 0) {
          scrollDirection.dy += event.scrollingDeltaY
        } else {
          scrollDirection = .zero
        }
        if abs(scrollDirection.dy) > 10 {
          _ = inputController?.page(up: scrollDirection.dy > 0)
          scrollDirection = .zero
        }
      } else {
        scrollDirection.dx += event.scrollingDeltaX
        scrollDirection.dy += event.scrollingDeltaY
      }
    default:
      break
    }
    super.sendEvent(event)
  }

  // A mouse release and partial scroll belong only to the menu on
  // which they started. Hover redraws preserve that menu.
  func resetInteraction() {
    published = nil
    pressed = nil
    trackingScroll = false
    scrollDirection = .zero
  }

  func publish(_ menu: RollingCommit.Menu, for presentation: CompositionPresentation) {
    rollingMenu = menu
    if !ignoresMouseEvents && statusTimer == nil { published = presentation }
  }

  func hide(immediately: Bool = false) {
    rollingMenu = .normal
    firstCandidateBody = nil
    resetInteraction()
    candidates = []
    comments = []
    labels = []
    preedit = ""
    statusTimer?.invalidate()
    statusTimer = nil
    maxHeight = 0
    contentView?.isHidden = true
    ignoresMouseEvents = true
    if immediately {
      pendingHide?.cancel()
      pendingHide = nil
      if isVisible { orderOut(nil) }
    } else if pendingHide == nil && isVisible {
      schedulePanelRemoval(self)
    }
  }

  // swiftlint:disable:next cyclomatic_complexity function_parameter_count
  func update(preedit: String, selRange: NSRange, caretPos: Int, candidates: [String], comments: [String], labels: [String],
              highlighted index: Int, page: Int, lastPage: Bool, update: Bool, collapsed: Bool = false) {
    defer { updateCompletionCount += 1 }
    rollingMenu = .normal
    firstCandidateBody = nil
    if update {
      resetInteraction()
      self.preedit = preedit
      self.selRange = selRange
      self.caretPos = caretPos
      self.candidates = candidates
      self.comments = comments
      self.labels = labels
      self.index = index
      self.page = page
      self.lastPage = lastPage
    }
    cursorIndex = index

    // A collapsed inline composition has no panel text, but it still
    // supersedes any status notice and its scheduled dismissal.
    if collapsed || !candidates.isEmpty || !preedit.isEmpty {
      statusMessage = ""
      statusTimer?.invalidate()
      statusTimer = nil
    }
    if candidates.isEmpty && preedit.isEmpty {
      if !statusMessage.isEmpty {
        show(status: statusMessage)
        statusMessage = ""
      } else if statusTimer == nil {
        hide()
      }
      return
    }

    let theme = view.currentTheme
    currentScreen()

    let text = NSMutableAttributedString()
    let preeditRange: NSRange
    let highlightedPreeditRange: NSRange

    if !preedit.isEmpty {
      preeditRange = NSRange(location: 0, length: preedit.utf16.count)
      highlightedPreeditRange = selRange

      let line = NSMutableAttributedString(string: preedit)
      line.addAttributes(theme.preeditAttrs, range: preeditRange)
      line.addAttributes(theme.preeditHighlightedAttrs, range: selRange)
      text.append(line)

      text.addAttribute(.paragraphStyle, value: theme.preeditParagraphStyle, range: NSRange(location: 0, length: text.length))
      if !candidates.isEmpty {
        text.append(NSAttributedString(string: "\n", attributes: theme.preeditAttrs))
      }
    } else {
      preeditRange = .empty
      highlightedPreeditRange = .empty
    }

    var candidateRanges = [NSRange]()
    for i in 0..<candidates.count {
      let attrs = i == index ? theme.highlightedAttrs : theme.attrs
      if i == 0 {
        let color = attrs[.foregroundColor] as? NSColor
        firstCandidateBody = CandidateLine.Body(format: theme.candidateFormat, textAlpha: color?.alphaComponent ?? 0)
      }
      let labelAttrs = i == index ? theme.labelHighlightedAttrs : theme.labelAttrs
      let commentAttrs = i == index ? theme.commentHighlightedAttrs : theme.commentAttrs

      let label = if theme.candidateFormat.contains(/\[label\]/) {
        if labels.count > 1 && i < labels.count {
          labels[i]
        } else if labels.count == 1 && i < labels.first!.count {
          String(labels.first![labels.first!.index(labels.first!.startIndex, offsetBy: i)])
        } else {
          "\(i+1)"
        }
      } else {
        ""
      }

      let candidate = candidates[i].precomposedStringWithCanonicalMapping
      let comment = comments[i].precomposedStringWithCanonicalMapping

      var commentAttrsForRow = commentAttrs
      // Apply semantic accent/warning colors only for non-highlighted rows
      if let inputController, !inputController.specialCommentIndices.isEmpty && i != index {
        if let accent = inputController.specialCommentIndices[.commentHighlight], accent.contains(i) {
          commentAttrsForRow[.foregroundColor] = theme.accentCommentTextColor
        } else if let warning = inputController.specialCommentIndices[.commentWarning], warning.contains(i) {
          commentAttrsForRow[.foregroundColor] = theme.warningCommentTextColor
        }
      }
      let (line, labeledLine) = CandidateLine.build(
        format: theme.candidateFormat,
        label: label,
        candidate: candidate,
        comment: comment,
        labelAttrs: labelAttrs,
        candidateAttrs: attrs,
        commentAttrs: commentAttrsForRow
      )

      let lineSeparator = NSAttributedString(string: linear ? "  " : "\n", attributes: attrs)
      if i > 0 {
        text.append(lineSeparator)
      }
      let str = lineSeparator.mutableCopy() as! NSMutableAttributedString
      if vertical {
        str.addAttribute(.verticalGlyphForm, value: 1, range: NSRange(location: 0, length: str.length))
      }
      view.separatorWidth = str.boundingRect(with: .zero).width

      let paragraphStyleCandidate = (i == 0 ? theme.firstParagraphStyle : theme.paragraphStyle).mutableCopy() as! NSMutableParagraphStyle
      if linear {
        paragraphStyleCandidate.paragraphSpacingBefore -= theme.linespace
        paragraphStyleCandidate.lineSpacing = theme.linespace
      }
      if !linear, let labelEnd = labeledLine.string.firstMatch(of: /\[(candidate|comment)\]/)?.range.lowerBound {
        let labelString = labeledLine.attributedSubstring(from: NSRange(location: 0, length: labelEnd.utf16Offset(in: labeledLine.string)))
        let labelWidth = labelString.boundingRect(with: .zero, options: [.usesLineFragmentOrigin]).width
        paragraphStyleCandidate.headIndent = labelWidth
      }
      line.addAttribute(.paragraphStyle, value: paragraphStyleCandidate, range: NSRange(location: 0, length: line.length))

      candidateRanges.append(NSRange(location: text.length, length: line.length))
      text.append(line)
    }

    view.textView.textContentStorage?.attributedString = text
    view.textView.setLayoutOrientation(vertical ? .vertical : .horizontal)

    // Force TextKit 2 layout before measuring wrapped text and highlight bounds.
    let textWidth = maxTextWidth()
    let maxTextHeight = vertical ? screenRect.width - theme.edgeInset.width * 2 : screenRect.height - theme.edgeInset.height * 2
    view.textContainer.size = NSSize(width: textWidth, height: maxTextHeight)
    view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)

    // Keep very tall wrapped text from auto-scrolling past the first line.
    view.textView.scrollToBeginningOfDocument(nil)

    view.drawView(candidateRanges: candidateRanges, hilightedIndex: index, preeditRange: preeditRange, highlightedPreeditRange: highlightedPreeditRange, canPageUp: page > 0, canPageDown: !lastPage)
    show()
  }

  func updateStatus(long longMessage: String, short shortMessage: String) {
    let theme = view.currentTheme
    switch theme.statusMessageType {
    case .mix:
      statusMessage = shortMessage.isEmpty ? longMessage : shortMessage
    case .long:
      statusMessage = longMessage
    case .short:
      if !shortMessage.isEmpty {
        statusMessage = shortMessage
      } else if let initial = longMessage.first {
        statusMessage = String(initial)
      } else {
        statusMessage = ""
      }
    }
  }

  func load(config: SquirrelConfig, forDarkMode isDark: Bool) {
    if isDark {
      view.darkTheme = SquirrelTheme()
      view.darkTheme.load(config: config, dark: true)
    } else {
      view.lightTheme = SquirrelTheme()
      view.lightTheme.load(config: config, dark: isDark)
    }
  }
}

private extension SquirrelPanel {
  func mousePosition() -> NSPoint {
    var point = NSEvent.mouseLocation
    point = self.convertPoint(fromScreen: point)
    return view.convert(point, from: nil)
  }

  func currentScreen() {
    // NSScreen.screens/.main round-trips to the window server and occasionally
    // stalls for several milliseconds. That stall landed inside the measured
    // panel update and made paired capture deltas fail even though admission
    // itself was microseconds. Refresh only when the caret leaves the cached
    // screen or the display configuration changes.
    if screenCacheValid, cachedScreenFrame.contains(position.origin) {
      screenRect = cachedScreenFrame
      return
    }
    var resolved = NSScreen.main?.frame ?? screenRect
    for screen in NSScreen.screens where screen.frame.contains(position.origin) {
      resolved = screen.frame
      break
    }
    cachedScreenFrame = resolved
    screenRect = resolved
    screenCacheValid = true
  }

  func maxTextWidth() -> CGFloat {
    let theme = view.currentTheme
    let font: NSFont = theme.font
    let fontScale = font.pointSize / 12
    let textWidthRatio = min(1, 1 / (vertical ? 4 : 3) + fontScale / 12)
    let maxWidth = if vertical {
      screenRect.height * textWidthRatio - theme.edgeInset.height * 2
    } else {
      screenRect.width * textWidthRatio - theme.edgeInset.width * 2
    }
    return maxWidth
  }

  // swiftlint:disable:next cyclomatic_complexity
  func show() {
    showEpoch &+= 1
    pendingHide?.cancel()
    pendingHide = nil
    contentView?.isHidden = false
    ignoresMouseEvents = false
    currentScreen()
    let theme = view.currentTheme
    if theme.native || view.darkTheme.available {
      self.appearance = NSApp.effectiveAppearance
    } else {
      // user configured only a light theme, set window appearance to light.
      self.appearance = NSAppearance(named: .aqua)
    }

    view.textView.textContainerInset = theme.edgeInset

    var textWidth = maxTextWidth()
    // Measure natural text height before constraining the panel.
    view.textContainer.size = NSSize(width: textWidth, height: .greatestFiniteMagnitude)

    // Do not let NSTextView shrink the container to the current view width; it can loop or hide text.
    view.textContainer.widthTracksTextView = false
    view.textContainer.heightTracksTextView = false

    view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)
    view.textView.bounds.origin = .zero

    var contentRect = view.contentRect

    // Compute the largest size possible for a giant panel
    var naturalPanelSize = NSSize.zero
    if vertical {
      naturalPanelSize.width = contentRect.height + theme.edgeInset.height * 2
      naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
    } else {
      naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
      naturalPanelSize.height = contentRect.height + theme.edgeInset.height * 2
    }

    let maxAllowedWidth = screenRect.width * 0.95
    let maxAllowedHeight = screenRect.height * 0.95

    let requiresFullScreen = naturalPanelSize.width > maxAllowedWidth || naturalPanelSize.height > maxAllowedHeight

    if requiresFullScreen {
      // Expand line length before fullscreen scaling to avoid wasting screen space on narrow text.
      let area = contentRect.width * contentRect.height
      let screenRatio = maxAllowedWidth / maxAllowedHeight

      let optimalTextWidth: CGFloat
      if vertical {
        // Width = screen height in vertical mode
        optimalTextWidth = sqrt(area / screenRatio)
      } else {
        optimalTextWidth = sqrt(area * screenRatio)
      }

      // If there's extra room for text, tighten the layout
      if optimalTextWidth > textWidth {
        textWidth = optimalTextWidth
        view.textContainer.size = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)

        contentRect = view.contentRect

        if vertical {
          naturalPanelSize.width = contentRect.height + theme.edgeInset.height * 2
          naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
        } else {
          naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
          naturalPanelSize.height = contentRect.height + theme.edgeInset.height * 2
        }
      }
    }

    var panelRect = NSRect.zero

    if requiresFullScreen {
      let scaleX = maxAllowedWidth / naturalPanelSize.width
      let scaleY = maxAllowedHeight / naturalPanelSize.height
      let scale = min(scaleX, scaleY)

      panelRect.size = NSSize(width: naturalPanelSize.width * scale, height: naturalPanelSize.height * scale)

      panelRect.origin = NSPoint(
        x: screenRect.minX + (screenRect.width - panelRect.width) / 2,
        y: screenRect.minY + (screenRect.height - panelRect.height) / 2
      )

      maxHeight = 0
    } else {
      if theme.memorizeSize && (vertical && position.midY / screenRect.height < 0.5) ||
          (vertical && position.minX + max(contentRect.width, maxHeight) + theme.edgeInset.width * 2 > screenRect.maxX) {
        if contentRect.width >= maxHeight {
          maxHeight = contentRect.width
        } else {
          contentRect.size.width = maxHeight
          if vertical {
            naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
          } else {
            naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
          }
        }
      }

      panelRect.size = naturalPanelSize

      if vertical {
        // Anchor vertical panels on one side of the cursor to avoid jumping while typing.
        if position.midY / screenRect.height >= 0.5 {
          panelRect.origin.y = position.minY - SquirrelTheme.offsetHeight - panelRect.height + theme.pagingOffset
        } else {
          panelRect.origin.y = position.maxY + SquirrelTheme.offsetHeight
        }
        panelRect.origin.x = position.minX - panelRect.width - SquirrelTheme.offsetHeight
        if view.preeditRange.length > 0, let preeditTextRange = view.convert(range: view.preeditRange) {
          let preeditRect = view.contentRect(range: preeditTextRange)
          panelRect.origin.x += preeditRect.height + theme.edgeInset.width
        }
      } else {
        panelRect.origin = NSPoint(x: position.minX - theme.pagingOffset, y: position.minY - SquirrelTheme.offsetHeight - panelRect.height)
      }

      if panelRect.maxX > screenRect.maxX { panelRect.origin.x = screenRect.maxX - panelRect.width }
      if panelRect.minX < screenRect.minX { panelRect.origin.x = screenRect.minX }
      if panelRect.minY < screenRect.minY {
        if vertical { panelRect.origin.y = screenRect.minY } else { panelRect.origin.y = position.maxY + SquirrelTheme.offsetHeight }
      }
      if panelRect.maxY > screenRect.maxY { panelRect.origin.y = screenRect.maxY - panelRect.height }
      if panelRect.minY < screenRect.minY { panelRect.origin.y = screenRect.minY }
    }

    // setFrame synchronizes with the window server and occasionally stalls for
    // several milliseconds. Keep the first appearance positioned before
    // orderFront. Later keys commit a changed frame on the next main-queue
    // turn so this update returns after publishing candidate text, not after
    // pixels. An unchanged frame is left in place.
    if !frame.equalTo(panelRect) {
      if isVisible {
        let rect = panelRect
        DispatchQueue.main.async { [weak self] in
          self?.setFrame(rect, display: true)
        }
      } else {
        self.setFrame(panelRect, display: true)
      }
    }

    // Keep the window frame at the scaled physical size while drawing in natural coordinates through bounds.
    contentView!.frame = NSRect(origin: .zero, size: panelRect.size)
    contentView!.bounds = NSRect(origin: .zero, size: naturalPanelSize)

    if vertical {
      contentView!.boundsRotation = -90
      contentView!.setBoundsOrigin(NSPoint(x: 0, y: naturalPanelSize.width))
    } else {
      contentView!.boundsRotation = 0
      contentView!.setBoundsOrigin(.zero)
    }

    view.textView.boundsRotation = 0
    view.textView.setBoundsOrigin(.zero)

    // Subviews must read the post-rotation bounds; Cocoa adjusts the origin and swaps dimensions in vertical mode.
    let subviewFrame = contentView!.bounds
    view.frame = subviewFrame

    var textFrame = subviewFrame
    textFrame.size.width -= theme.pagingOffset
    textFrame.origin.x += theme.pagingOffset
    view.textView.frame = textFrame

    if theme.translucency {
      var backFrame = subviewFrame
      backFrame.size.width += theme.pagingOffset
      back.frame = backFrame
      back.appearance = NSApp.effectiveAppearance
      back.isHidden = false
    } else {
      back.isHidden = true
    }

    alphaValue = theme.alpha
    invalidateShadow()
    if !isVisible {
      orderFront(nil)
    }
    // voila!
  }

  func show(status message: String) {
    resetInteraction()
    let theme = view.currentTheme
    let text = NSMutableAttributedString(string: message, attributes: theme.attrs)
    text.addAttribute(.paragraphStyle, value: theme.paragraphStyle, range: NSRange(location: 0, length: text.length))
    view.textContentStorage.attributedString = text
    view.textView.setLayoutOrientation(vertical ? .vertical : .horizontal)
    view.drawView(candidateRanges: [NSRange(location: 0, length: text.length)], hilightedIndex: -1,
                  preeditRange: .empty, highlightedPreeditRange: .empty, canPageUp: false, canPageDown: false)
    show()

    statusTimer?.invalidate()
    statusTimer = Timer.scheduledTimer(withTimeInterval: SquirrelTheme.showStatusDuration, repeats: false) { timer in
      guard self.statusTimer === timer else { return }
      self.hide()
    }
  }

  static func makeBackgroundView() -> NSView {
    if #available(macOS 26.0, *) {
      let glassView = NSGlassEffectView()
      glassView.style = .clear
      return glassView
    } else {
      let visualEffectView = NSVisualEffectView()
      visualEffectView.blendingMode = .behindWindow
      visualEffectView.material = .hudWindow
      visualEffectView.state = .active
      return visualEffectView
    }
  }
}

// orderOut waits for the window server. A show() after scheduling changes the
// epoch, so a cancelled or stale removal cannot hide the next composition.
private func schedulePanelRemoval(_ panel: SquirrelPanel) {
  let epoch = panel.showEpoch
  let removal = DispatchWorkItem { [weak panel] in
    guard let panel, panel.showEpoch == epoch else { return }
    panel.pendingHide = nil
    panel.orderOut(nil)
  }
  panel.pendingHide = removal
  DispatchQueue.main.async(execute: removal)
}
