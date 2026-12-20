import ExpoModulesCore
import UIKit

enum T3HoverShapeKind: String, Equatable {
  case auto, capsule, circle, rect
}

enum T3HoverOverride: Equatable {
  case none
  case enabled(T3HoverShapeKind)
  case disabled
}

/// A hover shape in its view's bounds. A nil radius leaves the shape to UIKit.
struct T3HoverGeometry: Equatable {
  let rect: CGRect
  let cornerRadius: CGFloat?
  let isContinuous: Bool
  let maskedCorners: UIRectCorner

  init(rect: CGRect, cornerRadius: CGFloat?, isContinuous: Bool, maskedCorners: UIRectCorner) {
    self.rect = rect
    self.cornerRadius = cornerRadius
    self.isContinuous = isContinuous
    // `.allCorners` is all bits set; UIKit compares shapes by raw mask.
    self.maskedCorners = maskedCorners.isSuperset(of: [.topLeft, .topRight, .bottomLeft, .bottomRight])
      ? .allCorners : maskedCorners
  }

  // Never `UIShape.path`: iOS apps on visionOS resolve bezier shapes in superview coordinates.
  func shape(in bounds: CGRect) -> UIShape? {
    guard let cornerRadius else { return nil }
    let curve: UICornerCurve = isContinuous ? .continuous : .circular
    if rect != bounds {
      return .fixedRect(rect, cornerRadius: cornerRadius, cornerCurve: curve, maskedCorners: maskedCorners)
    }
    if cornerRadius > 0, maskedCorners == .allCorners, cornerRadius >= min(rect.width, rect.height) / 2 - 0.5 {
      return abs(rect.width - rect.height) < 0.5 ? .circle : .capsule
    }
    return cornerRadius == 0 ? .rect : .rect(cornerRadius: cornerRadius, cornerCurve: curve, maskedCorners: maskedCorners)
  }
}

public final class T3VisionHoverSubscriber: ExpoAppDelegateSubscriber {
  public func subscriberDidRegister() {
    guard T3VisionHover.isSupported else { return }
    T3VisionHover.install()
  }
}

/// Gaze highlights for iPad apps on Apple Vision Pro. React Native only shapes hover for
/// `cursor: pointer`, and resets `hoverStyle` to nil on every layer invalidation otherwise.
@MainActor
enum T3VisionHover {
  nonisolated static var isSupported: Bool {
    if #available(iOS 26.1, *) {
      return ProcessInfo.processInfo.isiOSAppOnVision
    }
    return false
  }

  static let viewClass: AnyClass? = NSClassFromString("RCTViewComponentView")
  private static let menuButtonClass: AnyClass? = NSClassFromString("MenuViewImplementation")
  private static var installed = false
  private static var stateKey: UInt8 = 0
  private static let corners: [(UIRectCorner, CACornerMask)] = [
    (.topLeft, .layerMinXMinYCorner), (.topRight, .layerMaxXMinYCorner),
    (.bottomLeft, .layerMinXMaxYCorner), (.bottomRight, .layerMaxXMaxYCorner),
  ]
  // UIKit's continuous corners leave each edge this many radii from the corner.
  private static let continuousCornerExtent: CGFloat = 1.528665

  private struct AppliedHover: Equatable {
    let shape: UIShape?
  }

  private final class State {
    var override = T3HoverOverride.none
    var applied: AppliedHover?
    var geometry: T3HoverGeometry?
    var pointerInteraction: UIPointerInteraction?
    var wasClippingRounded = false
  }

  @MainActor
  private final class PointerDelegate: NSObject, UIPointerInteractionDelegate {
    func pointerInteraction(
      _ interaction: UIPointerInteraction,
      styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
      guard let view = interaction.view else { return nil }
      return T3VisionHover.pointerStyle(for: view)
    }
  }

  private static let pointerDelegate = PointerDelegate()
  private static weak var finalizingView: UIView?

  private typealias VoidMethod = @convention(c) (UIView, Selector) -> Void
  private typealias UpdateMethod = @convention(c) (UIView, Selector, UInt) -> Void
  private typealias UnmountChildMethod = @convention(c) (UIView, Selector, UIView, Int) -> Void

  static func install() {
    guard !installed else { return }
    installed = true
    if let viewClass {
      let finalize = NSSelectorFromString("finalizeUpdates:")
      hook(viewClass, finalize) { original in
        let block: @convention(block) (UIView, UInt) -> Void = { view, mask in
          MainActor.assumeIsolated {
            let previous = finalizingView
            finalizingView = view
            unsafeBitCast(original, to: UpdateMethod.self)(view, finalize, mask)
            finalizingView = previous
            didFinalizeUpdates(view)
          }
        }
        return block
      }
      let unmountChild = NSSelectorFromString("unmountChildComponentView:index:")
      hook(viewClass, unmountChild) { original in
        let block: @convention(block) (UIView, UIView, Int) -> Void = { view, child, index in
          unsafeBitCast(original, to: UnmountChildMethod.self)(view, unmountChild, child, index)
          MainActor.assumeIsolated { didUnmountChild(from: view) }
        }
        return block
      }
      hook(viewClass, NSSelectorFromString("invalidateLayer"), then: didInvalidateLayer)
      hook(viewClass, NSSelectorFromString("prepareForRecycle"), then: didPrepareForRecycle)
      // Fabric finalizes a view before mounting it, so ancestors are only known once it moves.
      hook(viewClass, #selector(UIView.didMoveToWindow), then: didMoveToWindow)
    }
    if let menuButtonClass {
      hook(menuButtonClass, #selector(UIView.layoutSubviews), then: syncMenuButton)
    }
  }

  private static func hook(_ cls: AnyClass, _ selector: Selector, then after: @escaping @MainActor (UIView) -> Void) {
    hook(cls, selector) { original in
      let block: @convention(block) (UIView) -> Void = { view in
        unsafeBitCast(original, to: VoidMethod.self)(view, selector)
        MainActor.assumeIsolated { after(view) }
      }
      return block
    }
  }

  /// Adds the method to `cls` when it only inherits it, so the superclass keeps its own IMP.
  private static func hook(_ cls: AnyClass, _ selector: Selector, _ makeBlock: (IMP) -> Any) {
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    let replacement = imp_implementationWithBlock(makeBlock(method_getImplementation(method)))
    if !class_addMethod(cls, selector, replacement, method_getTypeEncoding(method)) {
      method_setImplementation(method, replacement)
    }
  }

  private static func didFinalizeUpdates(_ view: UIView) {
    if type(of: view) === viewClass {
      sync(view: view)
      syncClippingDescendantsIfNeeded(of: view)
    }
    syncEnclosingIfNeeded(for: view)
  }

  private static func didInvalidateLayer(_ view: UIView) {
    guard type(of: view) === viewClass else { return }
    state(of: view, creating: false)?.applied = nil
    guard finalizingView !== view else { return }
    sync(view: view)
    syncClippingDescendantsIfNeeded(of: view)
    syncEnclosingIfNeeded(for: view)
  }

  private static func didUnmountChild(from view: UIView) {
    if type(of: view) === viewClass {
      sync(view: view)
    }
    syncEnclosingIfNeeded(for: view)
  }

  private static func didMoveToWindow(_ view: UIView) {
    // On Vision Pro, leaving the window only happens on teardown or detach; avoid re-syncing every view.
    if isSupported && view.window == nil { return }
    if type(of: view) === viewClass {
      sync(view: view)
      syncClippingDescendantsIfNeeded(of: view)
    }
    if view.superview != nil {
      syncEnclosingIfNeeded(for: view)
    }
  }

  private static func didPrepareForRecycle(_ view: UIView) {
    if type(of: view) !== viewClass {
      if let button = menuButton(hostedBy: view) {
        clearHover(on: button)
        objc_setAssociatedObject(button, &stateKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
      }
      return
    }
    clearHover(on: view)
    objc_setAssociatedObject(view, &stateKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
  }

  private static func state(of view: UIView, creating: Bool) -> State? {
    if let state = objc_getAssociatedObject(view, &stateKey) as? State {
      return state
    }
    guard creating else { return nil }
    let state = State()
    objc_setAssociatedObject(view, &stateKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return state
  }

  static func setOverride(_ override: T3HoverOverride, on view: UIView) {
    guard let state = state(of: view, creating: override != .none), state.override != override else { return }
    state.override = override
    sync(view: view)
    syncEnclosingIfNeeded(for: view)
  }

  static func sync(view: UIView) {
    apply(isInteractive(view: view).map { resolveGeometry(for: view, kind: $0) }, to: view)
  }

  private static func apply(_ geometry: T3HoverGeometry?, to view: UIView) {
    guard let geometry else {
      if state(of: view, creating: false) != nil {
        clearHover(on: view)
      }
      return
    }
    guard let state = state(of: view, creating: true) else { return }
    state.geometry = geometry
    syncPointerInteraction(on: view, state: state)
    let next = AppliedHover(shape: geometry.shape(in: view.bounds))
    guard state.applied != next else { return }
    view.hoverStyle = UIHoverStyle(effect: .highlight, shape: next.shape)
    state.applied = next
  }

  private static func syncPointerInteraction(on view: UIView, state: State) {
    if hasJSHoverRecognizer(view) {
      if let interaction = state.pointerInteraction {
        view.removeInteraction(interaction)
        state.pointerInteraction = nil
      }
      return
    }
    if state.pointerInteraction == nil {
      let interaction = UIPointerInteraction(delegate: pointerDelegate)
      view.addInteraction(interaction)
      state.pointerInteraction = interaction
    }
  }

  private static func hasJSHoverRecognizer(_ view: UIView) -> Bool {
    let isJSHover: (UIGestureRecognizer) -> Bool = {
      NSStringFromClass(type(of: $0)) == "RNBetterHoverGestureRecognizer"
    }
    if (view.gestureRecognizers ?? []).contains(where: isJSHover) {
      return true
    }
    guard let superview = view.superview,
      NSStringFromClass(type(of: superview)) == "RNGestureHandlerDetector"
    else { return false }
    return (superview.gestureRecognizers ?? []).contains(where: isJSHover)
  }

  /// Mouse and trackpad pointers on Vision Pro use `UIPointerInteraction` rather than `hoverStyle`.
  static func pointerStyle(for view: UIView) -> UIPointerStyle? {
    guard let container = view.superview, view.window != nil,
      let geometry = state(of: view, creating: false)?.geometry,
      !hasJSHoverRecognizer(view)
    else { return nil }
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    if let radius = geometry.cornerRadius {
      parameters.visiblePath = bezierPath(
        for: geometry.rect, cornerRadius: radius, maskedCorners: geometry.maskedCorners
      )
    }
    let preview = UITargetedPreview(view: view, parameters: parameters)
    if geometry.rect.width > 260 || geometry.rect.height > 96 {
      return UIPointerStyle(
        effect: .hover(preview, preferredTintMode: .overlay, prefersShadow: false, prefersScaledContent: false),
        shape: nil
      )
    }
    let rectInContainer = view.convert(geometry.rect, to: container)
    let shape = geometry.cornerRadius.map { radius -> UIPointerShape in
      if geometry.maskedCorners == .allCorners {
        return .roundedRect(rectInContainer, radius: radius)
      }
      return .path(bezierPath(for: rectInContainer, cornerRadius: radius, maskedCorners: geometry.maskedCorners))
    }
    return UIPointerStyle(effect: .highlight(preview), shape: shape)
  }

  private static func bezierPath(
    for rect: CGRect,
    cornerRadius: CGFloat,
    maskedCorners: UIRectCorner
  ) -> UIBezierPath {
    let clamped = min(cornerRadius, min(rect.width, rect.height) / 2)
    if maskedCorners == .allCorners {
      return UIBezierPath(roundedRect: rect, cornerRadius: clamped)
    }
    return UIBezierPath(
      roundedRect: rect,
      byRoundingCorners: maskedCorners,
      cornerRadii: CGSize(width: clamped, height: clamped)
    )
  }

  private static func syncClippingDescendantsIfNeeded(of container: UIView) {
    let isClippingRounded = isVisible(container)
      && (container.clipsToBounds || container.layer.masksToBounds)
      && cornerMetrics(of: container) != nil
    let existing = state(of: container, creating: isClippingRounded)
    guard let existing, isClippingRounded || existing.wasClippingRounded else { return }
    existing.wasClippingRounded = isClippingRounded
    guard let viewClass else { return }
    var level = container.subviews
    for _ in 0..<3 {
      var next: [UIView] = []
      for child in level where !(child is T3HoverEffectView) && !(child is UIScrollView) {
        if type(of: child) === viewClass {
          sync(view: child)
        } else if child.isKind(of: viewClass), let button = menuButton(hostedBy: child) {
          syncMenuButton(button)
        }
        next.append(contentsOf: child.subviews)
      }
      level = next
    }
  }

  static func syncEnclosingIfNeeded(for view: UIView) {
    guard let viewClass else { return }
    var current: UIView? = view
    for depth in 0...4 {
      guard let candidate = current, !(candidate is UIScrollView), !(candidate is UIWindow) else { return }
      if type(of: candidate) === viewClass {
        if depth > 0 {
          sync(view: candidate)
        }
      } else if candidate.isKind(of: viewClass), let button = menuButton(hostedBy: candidate) {
        syncMenuButton(button)
      }
      current = candidate.superview
    }
  }

  private static func menuButton(hostedBy host: UIView) -> UIView? {
    guard let menuButtonClass else { return nil }
    return host.subviews.first { $0.isKind(of: menuButtonClass) }
  }

  private static func clearHover(on view: UIView) {
    if view.hoverStyle != nil {
      view.hoverStyle = nil
    }
    if let existing = state(of: view, creating: false) {
      if let interaction = existing.pointerInteraction {
        view.removeInteraction(interaction)
        existing.pointerInteraction = nil
      }
      existing.geometry = nil
      existing.applied = nil
    }
  }

  /// `@react-native-menu/menu` lays its button over the menu's content. In long-press mode the
  /// button ignores touches, so the content keeps its own hover.
  static func syncMenuButton(_ button: UIView) {
    let siblings = button.superview?.subviews.filter {
      $0 !== button && !($0 is T3HoverEffectView) && isVisible($0)
    } ?? []
    defer {
      if siblings.count == 1, type(of: siblings[0]) === viewClass {
        sync(view: siblings[0])
      }
    }
    guard button.isUserInteractionEnabled, isVisible(button) else {
      clearHover(on: button)
      return
    }
    guard !siblings.isEmpty else { return }
    guard siblings.count == 1, let content = siblings.first else {
      return apply(T3HoverGeometry(rect: button.bounds, cornerRadius: nil, isContinuous: true, maskedCorners: .allCorners), to: button)
    }
    let kind: T3HoverShapeKind
    switch state(of: content, creating: false)?.override ?? .none {
    case .disabled:
      clearHover(on: button)
      return
    case .enabled(let shape): kind = shape
    case .none: kind = .auto
    }
    let geometry = resolveGeometry(for: content, kind: kind)
    apply(T3HoverGeometry(
      rect: content.convert(geometry.rect, to: button),
      cornerRadius: geometry.cornerRadius,
      isContinuous: geometry.isContinuous,
      maskedCorners: geometry.maskedCorners
    ), to: button)
  }

  static func isInteractive(view: UIView) -> T3HoverShapeKind? {
    let override = state(of: view, creating: false)?.override ?? .none
    guard override != .disabled, view.isUserInteractionEnabled, isVisible(view),
      !view.accessibilityTraits.contains(.notEnabled)
    else { return nil }
    let kind: T3HoverShapeKind
    if case .enabled(let shape) = override {
      kind = shape
    } else if !view.accessibilityElementsHidden, view.canBecomeFocused {
      kind = .auto
    } else {
      return nil
    }
    return hasActiveMenuButtonOverlay(view) || isFullScreenScrim(view) ? nil : kind
  }

  private static func isVisible(_ view: UIView) -> Bool {
    !view.isHidden && view.alpha >= 0.01 && view.bounds.width > 0 && view.bounds.height > 0
  }

  private static func hasActiveMenuButtonOverlay(_ view: UIView) -> Bool {
    guard let menuButtonClass, let host = view.superview else { return false }
    return host.subviews.contains {
      $0 !== view && $0.isKind(of: menuButtonClass) && $0.isUserInteractionEnabled && !$0.isHidden
    }
  }

  private static func isFullScreenScrim(_ view: UIView) -> Bool {
    let root: UIView
    if let window = view.window {
      root = window
    } else {
      var current = view
      while let parent = current.superview {
        current = parent
      }
      guard current !== view, current.bounds.width >= 300, current.bounds.height >= 300 else {
        return false
      }
      root = current
    }
    let frame = view.convert(view.bounds, to: root)
    return frame.width >= root.bounds.width * 0.85 && frame.height >= root.bounds.height * 0.85
  }

  static func resolveGeometry(for view: UIView, kind: T3HoverShapeKind) -> T3HoverGeometry {
    let bounds = view.bounds
    let side = min(bounds.width, bounds.height)
    switch kind {
    case .rect:
      return T3HoverGeometry(rect: bounds, cornerRadius: 0, isContinuous: false, maskedCorners: .allCorners)
    case .capsule:
      return T3HoverGeometry(rect: bounds, cornerRadius: side / 2, isContinuous: false, maskedCorners: .allCorners)
    case .circle:
      return circle(in: bounds)
    case .auto:
      return ownOrChildGeometry(for: view)
        ?? compactIconGeometry(for: view)
        ?? clippingAncestorGeometry(for: view)
        ?? T3HoverGeometry(rect: bounds, cornerRadius: nil, isContinuous: true, maskedCorners: .allCorners)
    }
  }

  private static func circle(in bounds: CGRect) -> T3HoverGeometry {
    let side = min(bounds.width, bounds.height)
    return T3HoverGeometry(
      rect: CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side),
      cornerRadius: side / 2, isContinuous: false, maskedCorners: .allCorners
    )
  }

  /// The view's own corners, else those of a lone child that fills it, or that sits centered
  /// inside a compact target (an icon disc inside a larger touch area).
  private static func ownOrChildGeometry(for view: UIView) -> T3HoverGeometry? {
    let bounds = view.bounds
    if let own = cornerMetrics(of: view) {
      return own
    }
    var current = view
    for _ in 0..<4 {
      let children = current.subviews.filter { !($0 is T3HoverEffectView) && isVisible($0) }
      guard children.count == 1, let child = children.first else { return nil }
      let frame = child.convert(child.bounds, to: view)
      if abs(child.frame.width - current.bounds.width) <= 2, abs(child.frame.height - current.bounds.height) <= 2 {
        if let metrics = cornerMetrics(of: child) {
          return T3HoverGeometry(
            rect: bounds, cornerRadius: min(metrics.cornerRadius ?? 0, min(bounds.width, bounds.height) / 2),
            isContinuous: metrics.isContinuous, maskedCorners: metrics.maskedCorners
          )
        }
        current = child
        continue
      }
      guard bounds.width <= 72, bounds.height <= 72,
        abs(frame.midX - bounds.midX) <= 2, abs(frame.midY - bounds.midY) <= 2,
        frame.width >= 20, frame.height >= 20,
        let metrics = cornerMetrics(of: child)
      else { return nil }
      return T3HoverGeometry(
        rect: frame, cornerRadius: metrics.cornerRadius,
        isContinuous: metrics.isContinuous, maskedCorners: metrics.maskedCorners
      )
    }
    return nil
  }

  private static func compactIconGeometry(for view: UIView) -> T3HoverGeometry? {
    let bounds = view.bounds
    let longSide = max(bounds.width, bounds.height)
    let shortSide = min(bounds.width, bounds.height)
    guard longSide <= 56, shortSide >= 24, longSide / shortSide <= 1.5,
      !hasVisibleBackground(view.layer), view.layer.borderWidth < 0.5,
      view.subviews.contains(where: { !($0 is T3HoverEffectView) && isVisible($0) }),
      !containsText(view)
    else { return nil }
    return circle(in: bounds)
  }

  private static func hasVisibleBackground(_ layer: CALayer) -> Bool {
    let layers = [layer] + (layer.sublayers ?? []).filter { $0.zPosition < 0 }
    return layers.contains { ($0.backgroundColor?.alpha ?? 0) >= 0.01 }
  }

  private static func containsText(_ view: UIView) -> Bool {
    view.subviews.contains {
      $0 is UILabel || $0 is UITextView || $0 is UITextField
        || NSStringFromClass(type(of: $0)) == "RCTParagraphComponentView" || containsText($0)
    }
  }

  /// Rows flush with a rounded clipping container (an inset list section) take its outer corners.
  private static func clippingAncestorGeometry(for view: UIView) -> T3HoverGeometry? {
    let bounds = view.bounds
    var current = view.superview
    for _ in 0..<3 {
      guard let ancestor = current, !(ancestor is UIScrollView), !(ancestor is UIWindow) else { return nil }
      if ancestor.clipsToBounds || ancestor.layer.masksToBounds, let metrics = cornerMetrics(of: ancestor) {
        let frame = view.convert(bounds, to: ancestor)
        let edges = ancestor.bounds
        let top = abs(frame.minY - edges.minY) <= 1
        let bottom = abs(frame.maxY - edges.maxY) <= 1
        let left = abs(frame.minX - edges.minX) <= 1
        let right = abs(frame.maxX - edges.maxX) <= 1
        var masked: UIRectCorner = []
        for (corner, touches) in [(UIRectCorner.topLeft, top && left), (.topRight, top && right),
                                  (.bottomLeft, bottom && left), (.bottomRight, bottom && right)]
        where touches && metrics.maskedCorners.contains(corner) {
          masked.insert(corner)
        }
        if !masked.isEmpty {
          return T3HoverGeometry(
            rect: bounds, cornerRadius: min(metrics.cornerRadius ?? 0, min(bounds.width, bounds.height) / 2),
            isContinuous: metrics.isContinuous, maskedCorners: masked
          )
        }
        return left && right
          ? T3HoverGeometry(rect: bounds, cornerRadius: 0, isContinuous: false, maskedCorners: .allCorners)
          : nil
      }
      current = ancestor.superview
    }
    return nil
  }

  /// Rounded corners in the view's bounds, from its layer, its iOS 26 corner configuration
  /// (`GlassView`), or the background layer React Native shapes for per-corner radii.
  static func cornerMetrics(of view: UIView) -> T3HoverGeometry? {
    let bounds = view.bounds
    if let metrics = layerMetrics(view.layer, in: bounds) {
      return metrics
    }
    if #available(iOS 26.0, *),
      let configured = cornerGeometry(corners.map { view.effectiveRadius(corner: $0.0) }, isContinuous: true, in: bounds) {
      return configured
    }
    for sublayer in view.layer.sublayers ?? [] where sublayer.zPosition < 0 {
      if let metrics = layerMetrics(sublayer, in: bounds) {
        return metrics
      }
    }
    return nil
  }

  private static func layerMetrics(_ layer: CALayer, in bounds: CGRect) -> T3HoverGeometry? {
    if layer.cornerRadius > 0.5 {
      return cornerGeometry(
        corners.map { layer.maskedCorners.contains($0.1) ? layer.cornerRadius : 0 },
        isContinuous: layer.cornerCurve == .continuous, in: bounds
      )
    }
    guard let path = (layer.mask as? CAShapeLayer)?.path else { return nil }
    return maskMetrics(path, in: bounds)
  }

  /// Reads each corner's radius from where the path meets the edges. Only element endpoints
  /// count: bezier control points sit on the edges, nearer the corner than the curve.
  private static func maskMetrics(_ path: CGPath, in bounds: CGRect) -> T3HoverGeometry? {
    var points: [CGPoint] = []
    path.applyWithBlock { element in
      let element = element.pointee
      switch element.type {
      case .moveToPoint, .addLineToPoint: points.append(element.points[0])
      case .addQuadCurveToPoint: points.append(element.points[1])
      case .addCurveToPoint: points.append(element.points[2])
      default: break
      }
    }
    let box = path.boundingBoxOfPath
    guard !points.isEmpty, !box.isEmpty else { return nil }
    let onEdge = { (point: CGPoint) in
      abs(point.x - box.minX) <= 0.5 || abs(point.x - box.maxX) <= 0.5
        || abs(point.y - box.minY) <= 0.5 || abs(point.y - box.maxY) <= 0.5
    }
    // React Native draws one circular arc per corner; UIKit's continuous corners add joints off the edges.
    let isContinuous = points.contains { !onEdge($0) }
    let halfWidth = box.width / 2
    let halfHeight = box.height / 2
    let radii = [(box.minX, box.minY), (box.maxX, box.minY), (box.minX, box.maxY), (box.maxX, box.maxY)].map { x, y -> CGFloat in
      let dx = points.filter { abs($0.y - y) <= 0.5 }.map { abs($0.x - x) }.min() ?? 0
      let dy = points.filter { abs($0.x - x) <= 0.5 }.map { abs($0.y - y) }.min() ?? 0
      guard dx > 0.5, dy > 0.5 else { return 0 }
      guard isContinuous else { return min(dx, dy) }
      // UIKit caps continuous corner transitions near the edge midpoint on the shorter axis.
      let clampedX = dx >= halfWidth - 1.5
      let clampedY = dy >= halfHeight - 1.5
      if clampedX && clampedY { return min(halfWidth, halfHeight) }
      let extent = clampedX ? dy : clampedY ? dx : min(dx, dy)
      return extent / continuousCornerExtent
    }
    return cornerGeometry(radii, isContinuous: isContinuous, in: bounds)
  }

  private static func cornerGeometry(_ radii: [CGFloat], isContinuous: Bool, in bounds: CGRect) -> T3HoverGeometry? {
    var masked: UIRectCorner = []
    var radius: CGFloat = 0
    for ((corner, _), value) in zip(corners, radii) where value > 0.5 {
      masked.insert(corner)
      radius = max(radius, value)
    }
    guard !masked.isEmpty else { return nil }
    return T3HoverGeometry(
      rect: bounds, cornerRadius: min(radius, min(bounds.width, bounds.height) / 2),
      isContinuous: isContinuous, maskedCorners: masked
    )
  }
}

/// A zero-size child that turns gaze hover on or off for the React view it sits in, for
/// controls that hide from VoiceOver and so never report themselves as focusable.
final class T3HoverEffectView: ExpoView {
  var shapeKind = T3HoverShapeKind.auto {
    didSet { updateTarget() }
  }
  var disabled = false {
    didSet { updateTarget() }
  }
  private weak var attachedTarget: UIView?

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true
    backgroundColor = .clear
  }

  deinit {
    MainActor.assumeIsolated { detach() }
  }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    reattach()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    reattach()
  }

  private func reattach() {
    guard let target = enclosingTarget() else { return detach() }
    if target !== attachedTarget {
      detach()
      attachedTarget = target
    }
    updateTarget()
  }

  private func enclosingTarget() -> UIView? {
    guard let viewClass = T3VisionHover.viewClass else { return nil }
    var current = superview
    for _ in 0..<3 {
      guard let view = current else { return nil }
      if type(of: view) === viewClass {
        return view
      }
      // Cross only React Native's plain internal container views, never another component view.
      if view.isKind(of: viewClass) {
        return nil
      }
      current = view.superview
    }
    return nil
  }

  private func updateTarget() {
    guard let attachedTarget else { return }
    T3VisionHover.setOverride(disabled ? .disabled : .enabled(shapeKind), on: attachedTarget)
  }

  private func detach() {
    guard let target = attachedTarget else { return }
    attachedTarget = nil
    T3VisionHover.setOverride(.none, on: target)
  }
}
