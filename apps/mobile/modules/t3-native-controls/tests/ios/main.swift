import ObjectiveC
import UIKit

func check(_ passed: Bool, _ message: String) {
  if !passed {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
  }
}

/// React Native's Fabric view: lifecycle selectors resolve through the Objective-C runtime,
/// and focusability follows `RCTViewIsInteractiveAccessibilityElement`.
@objc(RCTViewComponentView)
class RCTViewComponentView: UIView {
  var role: String?
  var needsInvalidateLayer = false

  override var canBecomeFocused: Bool {
    guard isAccessibilityElement else { return false }
    return !accessibilityTraits.intersection([.button, .link, .adjustable]).isEmpty
      || ["radio", "checkbox", "tab", "switch", "menuitem"].contains(role ?? "")
  }

  @objc dynamic func finalizeUpdates(_ updateMask: UInt) {
    if needsInvalidateLayer {
      needsInvalidateLayer = false
      invalidateLayer()
    }
  }

  // Without `cursor: pointer`, React Native drops the hover style on every non-zero invalidation.
  @objc dynamic func invalidateLayer() {
    guard !layer.bounds.size.equalTo(.zero) else { return }
    hoverStyle = nil
  }

  @objc dynamic func unmountChildComponentView(_ child: UIView, index: Int) {
    child.removeFromSuperview()
  }

  @objc dynamic func prepareForRecycle() {}
}

@objc(MenuView)
final class MenuView: RCTViewComponentView {}

@objc(MenuViewImplementation)
class MenuViewImplementation: UIButton {}

@objc(FabricMenuViewImplementation)
final class FabricMenuViewImplementation: MenuViewImplementation {}

@objc(RNGestureHandlerDetector)
final class RNGestureHandlerDetector: UIView {}

@objc(RNBetterHoverGestureRecognizer)
final class RNBetterHoverGestureRecognizer: UIHoverGestureRecognizer {}

final class GlassView: ExpoView {
  let effectView = UIVisualEffectView()

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(effectView)
  }
}

// A command-line Catalyst process cannot create a UIWindow; the screen stands in as the root.
let screen = RCTViewComponentView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))

@MainActor
func view(_ frame: CGRect, in parent: UIView = screen, role: String? = nil, traits: UIAccessibilityTraits = []) -> RCTViewComponentView {
  let view = RCTViewComponentView(frame: frame)
  view.role = role
  view.isAccessibilityElement = role != nil || !traits.isEmpty
  view.accessibilityTraits = traits
  parent.addSubview(view)
  return view
}

@MainActor
func button(_ frame: CGRect, in parent: UIView = screen) -> RCTViewComponentView {
  view(frame, in: parent, traits: .button)
}

@MainActor
@discardableResult
func child(_ frame: CGRect, in parent: UIView, radius: CGFloat = 0, curve: CALayerCornerCurve = .circular) -> RCTViewComponentView {
  let child = view(frame, in: parent)
  child.layer.cornerRadius = radius
  child.layer.cornerCurve = curve
  return child
}

@MainActor
func icon(in parent: UIView) {
  let image = UIImageView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
  image.center = CGPoint(x: parent.bounds.midX, y: parent.bounds.midY)
  parent.addSubview(image)
}

@MainActor
func expectHover(_ view: UIView, _ shape: UIShape?, _ message: String) {
  check(view.hoverStyle != nil, "\(message): expected a hover style")
  check(view.hoverStyle?.shape == shape,
        "\(message): expected \(String(describing: shape)), got \(String(describing: view.hoverStyle?.shape))")
}

@MainActor
func expectNoHover(_ view: UIView, _ message: String) {
  check(view.hoverStyle == nil, "\(message): expected no hover style")
}

@MainActor
func expectGeometry(_ view: UIView, radius: CGFloat, continuous: Bool, corners: UIRectCorner, _ message: String) {
  let geometry = T3VisionHover.resolveGeometry(for: view, kind: .auto)
  check(geometry.rect == view.bounds, "\(message): rect \(geometry.rect)")
  check(abs((geometry.cornerRadius ?? -1) - radius) < 0.01, "\(message): radius \(String(describing: geometry.cornerRadius))")
  check(geometry.isContinuous == continuous, "\(message): continuous \(geometry.isContinuous)")
  check(geometry.maskedCorners == corners, "\(message): corners \(geometry.maskedCorners.rawValue)")
}

/// React Native's mask path: one circular arc per corner (`RCTPathCreateWithRoundedRect`).
func reactNativeMask(_ bounds: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) -> CAShapeLayer {
  let path = CGMutablePath()
  path.addArc(center: CGPoint(x: bounds.minX + topLeft, y: bounds.minY + topLeft), radius: topLeft,
              startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: false)
  path.addArc(center: CGPoint(x: bounds.maxX - topRight, y: bounds.minY + topRight), radius: topRight,
              startAngle: 3 * .pi / 2, endAngle: 0, clockwise: false)
  path.addArc(center: CGPoint(x: bounds.maxX - bottomRight, y: bounds.maxY - bottomRight), radius: bottomRight,
              startAngle: 0, endAngle: .pi / 2, clockwise: false)
  path.addArc(center: CGPoint(x: bounds.minX + bottomLeft, y: bounds.maxY - bottomLeft), radius: bottomLeft,
              startAngle: .pi / 2, endAngle: .pi, clockwise: false)
  path.closeSubpath()
  let mask = CAShapeLayer()
  mask.path = path
  return mask
}

let finalizeSelector = NSSelectorFromString("finalizeUpdates:")
let layoutSelector = #selector(UIView.layoutSubviews)
let originalFinalize = class_getMethodImplementation(RCTViewComponentView.self, finalizeSelector)
let originalButtonLayout = class_getMethodImplementation(UIButton.self, layoutSelector)
let originalViewMoveToWindow = class_getMethodImplementation(UIView.self, #selector(UIView.didMoveToWindow))

// Off Vision Pro the subscriber installs nothing, so React Native's views run untouched.
do {
  check(!T3VisionHover.isSupported, "This Mac must not report an iOS app on Vision Pro")
  T3VisionHoverSubscriber().subscriberDidRegister()
  check(class_getMethodImplementation(RCTViewComponentView.self, finalizeSelector) == originalFinalize,
        "The subscriber must not swizzle React Native views off Vision Pro")
  let pressable = button(CGRect(x: 0, y: 0, width: 120, height: 44))
  pressable.finalizeUpdates(0)
  expectNoHover(pressable, "No hover before install")
  pressable.removeFromSuperview()
}

T3VisionHover.install()
let installedFinalize = class_getMethodImplementation(RCTViewComponentView.self, finalizeSelector)
check(installedFinalize != originalFinalize, "install() must hook finalizeUpdates:")

// 1. Only enabled, visible, focusable controls hover.
do {
  let pressable = button(CGRect(x: 0, y: 0, width: 120, height: 44))
  pressable.finalizeUpdates(0)
  expectHover(pressable, nil, "A button gets the system hover shape")

  let radio = view(CGRect(x: 0, y: 50, width: 120, height: 44), role: "radio")
  radio.finalizeUpdates(0)
  expectHover(radio, nil, "A radio is focusable through its role")

  pressable.accessibilityTraits.insert(.notEnabled)
  pressable.finalizeUpdates(0)
  expectNoHover(pressable, "A disabled Pressable loses its hover")

  let hidden = button(CGRect(x: 0, y: 100, width: 120, height: 44))
  hidden.accessibilityElementsHidden = true
  hidden.finalizeUpdates(0)
  expectNoHover(hidden, "A VoiceOver-hidden Pressable needs a marker")

  let plain = view(CGRect(x: 0, y: 150, width: 120, height: 44))
  plain.finalizeUpdates(0)
  expectNoHover(plain, "A plain View never hovers")

  for (label, configure) in [
    ("isUserInteractionEnabled", { (view: UIView) in view.isUserInteractionEnabled = false }),
    ("isHidden", { (view: UIView) in view.isHidden = true }),
    ("alpha", { (view: UIView) in view.alpha = 0 }),
    ("zero bounds", { (view: UIView) in view.frame.size = .zero }),
  ] {
    let target = button(CGRect(x: 0, y: 200, width: 120, height: 44))
    configure(target)
    target.finalizeUpdates(0)
    expectNoHover(target, "\(label) blocks hover")
  }

  let scrim = button(CGRect(x: 0, y: 0, width: 360, height: 700))
  scrim.finalizeUpdates(0)
  expectNoHover(scrim, "A full-screen dismiss scrim never hovers")
  scrim.frame.size = CGSize(width: 300, height: 600)
  scrim.finalizeUpdates(0)
  expectHover(scrim, nil, "A large card that is not full screen still hovers")

  // A small detached wrapper before mounting must not make its child look full screen.
  let detachedWrapper = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
  let detachedButton = button(detachedWrapper.bounds, in: detachedWrapper)
  detachedButton.finalizeUpdates(0)
  expectHover(detachedButton, nil, "A button inside a small detached wrapper is not a scrim")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 2. A marker turns hover on for a VoiceOver-hidden Pressable and restores it on removal.
do {
  let pressable = view(CGRect(x: 0, y: 0, width: 44, height: 44))
  pressable.accessibilityElementsHidden = true
  icon(in: pressable)
  let marker = T3HoverEffectView()
  pressable.addSubview(marker)
  expectHover(pressable, .circle, "The marker enables the compact icon hover")
  marker.shapeKind = .rect
  expectHover(pressable, .rect, "The marker's shape overrides the inferred one")
  marker.disabled = true
  expectNoHover(pressable, "A disabled marker removes the hover")
  marker.disabled = false
  expectHover(pressable, .rect, "Re-enabling the marker restores its shape")
  marker.removeFromSuperview()
  expectNoHover(pressable, "Removing the marker restores the default")

  // Fabric mounts the marker before its parent has props or layout.
  let pending = RCTViewComponentView(frame: .zero)
  let container = UIView()
  pending.addSubview(container)
  let nested = T3HoverEffectView()
  nested.shapeKind = .circle
  container.addSubview(nested)
  expectNoHover(pending, "A marker in an unlaid-out parent waits for layout")
  pending.frame = CGRect(x: 0, y: 50, width: 44, height: 44)
  container.frame = pending.bounds
  pending.finalizeUpdates(0)
  expectHover(pending, .circle, "The marker attaches through a container view")
  nested.removeFromSuperview()
  expectNoHover(pending, "Unmounting the marker detaches it")

  // Reparenting into a detached container view (RCTViewComponentView.currentContainerView) re-attaches on didMoveToWindow.
  let reparented = view(CGRect(x: 0, y: 100, width: 44, height: 44))
  let reparentMarker = T3HoverEffectView()
  reparentMarker.shapeKind = .capsule
  reparented.addSubview(reparentMarker)
  expectHover(reparented, .circle, "Marker attaches before reparenting")
  let detachedContainer = UIView(frame: reparented.bounds)
  detachedContainer.addSubview(reparentMarker)
  expectNoHover(reparented, "Marker detaches while inside detached container")
  reparented.addSubview(detachedContainer)
  reparentMarker.didMoveToWindow()
  expectHover(reparented, .circle, "Marker re-attaches when container joins parent")

  // A marker directly inside MenuView must not skip past it onto the menu's parent view.
  let outer = view(CGRect(x: 0, y: 150, width: 80, height: 44))
  let menuHost = MenuView(frame: outer.bounds)
  outer.addSubview(menuHost)
  let misplacedMarker = T3HoverEffectView()
  misplacedMarker.shapeKind = .rect
  menuHost.addSubview(misplacedMarker)
  expectNoHover(outer, "Marker inside MenuView must not attach to outer view")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 3. A uniform layer radius keeps its curve, mask and pill shapes.
do {
  let rounded = button(CGRect(x: 0, y: 0, width: 120, height: 44))
  rounded.layer.cornerRadius = 12
  rounded.layer.cornerCurve = .continuous
  rounded.finalizeUpdates(0)
  expectHover(rounded, .rect(cornerRadius: 12, cornerCurve: .continuous), "Continuous radius")

  rounded.layer.cornerCurve = .circular
  rounded.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
  rounded.finalizeUpdates(0)
  expectHover(rounded, .rect(cornerRadius: 12, cornerCurve: .circular, maskedCorners: [.topLeft, .topRight]),
              "Masked circular radius")

  let pill = button(CGRect(x: 0, y: 50, width: 120, height: 44))
  pill.layer.cornerRadius = 999
  pill.finalizeUpdates(0)
  expectHover(pill, .capsule, "An oversized radius is a capsule")

  let disc = button(CGRect(x: 0, y: 100, width: 44, height: 44))
  disc.layer.cornerRadius = 22
  disc.finalizeUpdates(0)
  expectHover(disc, .circle, "A square at half-side radius is a circle")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 4. iOS 26 corner configurations count as corners.
if #available(iOS 26.0, *) {
  let configured = button(CGRect(x: 0, y: 0, width: 120, height: 44))
  configured.cornerConfiguration = .corners(radius: 18)
  configured.finalizeUpdates(0)
  expectHover(configured, .rect(cornerRadius: 18, cornerCurve: .continuous), "Corner configuration radius")

  let effect = UIVisualEffectView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
  effect.cornerConfiguration = .capsule()
  let metrics = T3VisionHover.cornerMetrics(of: effect)
  check(metrics?.cornerRadius == 20 && metrics?.maskedCorners == .allCorners,
        "A capsule effect view reads its effective radius: \(String(describing: metrics))")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 5. Per-corner masks, on the layer or on React Native's background layer.
do {
  let topRounded = button(CGRect(x: 0, y: 0, width: 200, height: 60))
  let mask = CAShapeLayer()
  mask.path = UIBezierPath(roundedRect: topRounded.bounds, byRoundingCorners: [.topLeft, .topRight],
                           cornerRadii: CGSize(width: 20, height: 20)).cgPath
  topRounded.layer.mask = mask
  topRounded.finalizeUpdates(0)
  check(topRounded.hoverStyle != nil, "A masked control hovers")
  expectGeometry(topRounded, radius: 20, continuous: true, corners: [.topLeft, .topRight],
                 "UIKit's continuous rounded-rect mask")

  let bottomRounded = button(CGRect(x: 0, y: 100, width: 200, height: 60))
  let background = CALayer()
  background.frame = bottomRounded.bounds
  background.zPosition = -1024
  background.mask = reactNativeMask(bottomRounded.bounds, topLeft: 0, topRight: 0, bottomLeft: 16, bottomRight: 16)
  bottomRounded.layer.addSublayer(background)
  bottomRounded.finalizeUpdates(0)
  expectGeometry(bottomRounded, radius: 16, continuous: false, corners: [.bottomLeft, .bottomRight],
                 "React Native's background layer mask")

  let capsuleMask = button(CGRect(x: 0, y: 200, width: 100, height: 40))
  let pillLayer = CAShapeLayer()
  pillLayer.path = UIBezierPath(roundedRect: capsuleMask.bounds, cornerRadius: 20).cgPath
  capsuleMask.layer.mask = pillLayer
  capsuleMask.finalizeUpdates(0)
  expectHover(capsuleMask, .capsule, "A full-height continuous mask stays a capsule")

  let circleMask = button(CGRect(x: 0, y: 250, width: 40, height: 40))
  let circleLayer = CAShapeLayer()
  circleLayer.path = UIBezierPath(roundedRect: circleMask.bounds, cornerRadius: 20).cgPath
  circleMask.layer.mask = circleLayer
  circleMask.finalizeUpdates(0)
  expectHover(circleMask, .circle, "A full-size continuous square mask stays a circle")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 6. A lone child that fills the control lends its corners, through wrappers and glass.
do {
  let chip = button(CGRect(x: 0, y: 0, width: 120, height: 44))
  let wrapper = child(chip.bounds, in: chip)
  child(wrapper.bounds, in: wrapper, radius: 16, curve: .continuous)
  chip.addSubview(T3HoverEffectView())
  chip.finalizeUpdates(0)
  expectHover(chip, .rect(cornerRadius: 16, cornerCurve: .continuous), "A nested rounded child")

  if #available(iOS 26.0, *) {
    let glassButton = button(CGRect(x: 0, y: 50, width: 100, height: 40))
    let glass = GlassView()
    glass.frame = glassButton.bounds
    glassButton.addSubview(glass)
    glass.effectView.frame = glass.bounds
    glass.effectView.cornerConfiguration = .capsule()
    glassButton.finalizeUpdates(0)
    expectHover(glassButton, .capsule, "A GlassView's effect view corners")
  }
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 7. A compact touch target takes the shape of its centered disc; a wide row does not.
do {
  let action = button(CGRect(x: 0, y: 0, width: 44, height: 44))
  child(CGRect(x: 7, y: 7, width: 30, height: 30), in: action, radius: 15)
  action.finalizeUpdates(0)
  expectHover(action, .fixedRect(CGRect(x: 7, y: 7, width: 30, height: 30), cornerRadius: 15, cornerCurve: .circular),
              "A 30pt disc inside a 44pt target")

  let wide = button(CGRect(x: 0, y: 50, width: 62, height: 44))
  child(CGRect(x: 9, y: 0, width: 44, height: 44), in: wide, radius: 22)
  wide.finalizeUpdates(0)
  expectHover(wide, .fixedRect(CGRect(x: 9, y: 0, width: 44, height: 44), cornerRadius: 22, cornerCurve: .circular),
              "A 44pt disc inside a 62pt target")

  let row = button(CGRect(x: 0, y: 100, width: 320, height: 48))
  child(CGRect(x: 16, y: 14, width: 20, height: 20), in: row, radius: 10)
  row.finalizeUpdates(0)
  expectHover(row, nil, "A row keeps its full width")

  let loadMore = button(CGRect(x: 0, y: 150, width: 320, height: 48))
  child(CGRect(x: 145, y: 9, width: 30, height: 30), in: loadMore, radius: 15)
  loadMore.finalizeUpdates(0)
  expectHover(loadMore, nil, "A wide row with a centered disc keeps its full width")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 8. Icon-only compact buttons hover as a circle; labelled ones do not.
do {
  let standard = button(CGRect(x: 0, y: 0, width: 48, height: 48))
  icon(in: standard)
  standard.finalizeUpdates(0)
  expectHover(standard, .circle, "A 48pt icon button")

  let tall = button(CGRect(x: 0, y: 50, width: 32, height: 40))
  icon(in: tall)
  tall.finalizeUpdates(0)
  expectHover(tall, .fixedRect(CGRect(x: 0, y: 4, width: 32, height: 32), cornerRadius: 16, cornerCurve: .circular),
              "A 32x40 icon button")

  let small = button(CGRect(x: 0, y: 100, width: 32, height: 32))
  icon(in: small)
  small.finalizeUpdates(0)
  expectHover(small, .circle, "A 32pt icon button")

  let labelled = button(CGRect(x: 0, y: 150, width: 48, height: 48))
  icon(in: labelled)
  let badge = UILabel(frame: CGRect(x: 4, y: 14, width: 40, height: 20))
  labelled.addSubview(badge)
  labelled.finalizeUpdates(0)
  expectHover(labelled, nil, "A compact button with a label")
  labelled.unmountChildComponentView(badge, index: 1)
  expectHover(labelled, .circle, "Unmounting the label re-syncs the fixed-size icon button")

  let filled = button(CGRect(x: 0, y: 200, width: 48, height: 48))
  filled.layer.backgroundColor = UIColor.red.cgColor
  icon(in: filled)
  filled.finalizeUpdates(0)
  expectHover(filled, nil, "A compact button with a visible fill")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 9. Rows flush with a rounded clipping section take its outer corners.
do {
  let section = child(CGRect(x: 16, y: 0, width: 300, height: 168), in: screen, radius: 24, curve: .continuous)
  section.clipsToBounds = true
  // Fabric finalizes a new row before mounting it; it is shaped again once it reaches the window.
  let top = RCTViewComponentView(frame: CGRect(x: 0, y: 0, width: 300, height: 56))
  top.isAccessibilityElement = true
  top.accessibilityTraits = .button
  top.finalizeUpdates(0)
  expectHover(top, nil, "An unmounted row cannot see its section yet")
  section.addSubview(top)
  top.didMoveToWindow()
  expectHover(top, .rect(cornerRadius: 24, cornerCurve: .continuous, maskedCorners: [.topLeft, .topRight]),
              "Mounting reshapes the row")
  let middleWrapper = UIView(frame: CGRect(x: 0, y: 56, width: 300, height: 56))
  section.addSubview(middleWrapper)
  let middle = button(middleWrapper.bounds, in: middleWrapper)
  let bottom = button(CGRect(x: 0, y: 112, width: 300, height: 56), in: section)
  for row in [middle, bottom] {
    row.finalizeUpdates(0)
  }
  expectHover(top, .rect(cornerRadius: 24, cornerCurve: .continuous, maskedCorners: [.topLeft, .topRight]), "Top row")
  expectHover(middle, .rect, "Middle row")
  expectHover(bottom, .rect(cornerRadius: 24, cornerCurve: .continuous, maskedCorners: [.bottomLeft, .bottomRight]),
              "Bottom row")

  top.frame.origin.y = 10
  top.finalizeUpdates(0)
  expectHover(top, .rect, "A row moved off the top edge loses its top corners")

  // Appending a row below an unchanged bottom row clears its bottom corners when the section grows.
  let growing = child(CGRect(x: 16, y: 270, width: 300, height: 56), in: screen, radius: 24, curve: .continuous)
  growing.clipsToBounds = true
  let first = button(CGRect(x: 0, y: 0, width: 300, height: 56), in: growing)
  first.finalizeUpdates(0)
  expectHover(first, .rect(cornerRadius: 24, cornerCurve: .continuous), "Initial sole row")
  growing.frame.size.height = 112
  growing.finalizeUpdates(0)
  expectHover(first, .rect(cornerRadius: 24, cornerCurve: .continuous, maskedCorners: [.topLeft, .topRight]),
              "Growing the section clears stale bottom corners from the unchanged first row")
  growing.clipsToBounds = false
  growing.finalizeUpdates(0)
  expectHover(first, nil, "Disabling clipping clears inherited corners from unchanged rows")

  let single = child(CGRect(x: 16, y: 200, width: 300, height: 56), in: screen, radius: 24, curve: .continuous)
  single.clipsToBounds = true
  let only = button(single.bounds, in: single)
  only.finalizeUpdates(0)
  expectHover(only, .rect(cornerRadius: 24, cornerCurve: .continuous), "A single row")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 10. A tap menu's overlay button owns the hover; a long-press menu leaves it to the content.
do {
  let host = MenuView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
  screen.addSubview(host)
  let overlay = FabricMenuViewImplementation(frame: host.bounds)
  host.addSubview(overlay)
  let content = RCTViewComponentView(frame: CGRect(x: 2, y: 2, width: 36, height: 36))
  content.isAccessibilityElement = true
  content.accessibilityTraits = .button
  content.layer.cornerRadius = 18
  content.finalizeUpdates(0)
  expectHover(content, .circle, "Unmounted content cannot see the menu button yet")
  host.insertSubview(content, at: 0)
  content.didMoveToWindow()
  expectNoHover(content, "The occluded content must not double-highlight")
  expectHover(overlay, .fixedRect(CGRect(x: 2, y: 2, width: 36, height: 36), cornerRadius: 18, cornerCurve: .circular),
              "Mounting content into an existing menu updates the overlay button immediately")

  let disabledHost = MenuView(frame: CGRect(x: 0, y: 100, width: 120, height: 40))
  screen.addSubview(disabledHost)
  let disabledContent = button(disabledHost.bounds, in: disabledHost)
  let disabledMarker = T3HoverEffectView()
  disabledMarker.disabled = true
  disabledContent.addSubview(disabledMarker)
  let disabledOverlay = FabricMenuViewImplementation(frame: disabledHost.bounds)
  disabledOverlay.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect)
  disabledHost.addSubview(disabledOverlay)
  disabledOverlay.layoutSubviews()
  expectNoHover(disabledOverlay, "A disabled marker clears a default menu hoverStyle on first layout")

  let pillHost = MenuView(frame: CGRect(x: 0, y: 50, width: 120, height: 40))
  screen.addSubview(pillHost)
  let pill = button(pillHost.bounds, in: pillHost)
  pill.layer.cornerRadius = 20
  let pillOverlay = FabricMenuViewImplementation(frame: pillHost.bounds)
  pillHost.addSubview(pillOverlay)
  pillOverlay.layoutSubviews()
  expectHover(pillOverlay, .capsule, "The menu button adopts its content's pill")
  let pillMarker = T3HoverEffectView()
  pill.addSubview(pillMarker)
  pillMarker.disabled = true
  expectNoHover(pillOverlay, "A disabled marker on the content turns the menu hover off")

  overlay.isUserInteractionEnabled = false
  host.finalizeUpdates(0)
  expectNoHover(overlay, "A long-press menu button ignores gaze")
  expectHover(content, .circle, "The long-press menu's content keeps its own hover")

  // Widening a menu button around fixed-size content switches dynamic .circle to .fixedRect.
  let stretchHost = MenuView(frame: CGRect(x: 0, y: 150, width: 36, height: 36))
  screen.addSubview(stretchHost)
  let fixedDisc = button(CGRect(x: 0, y: 0, width: 36, height: 36), in: stretchHost)
  fixedDisc.layer.cornerRadius = 18
  let stretchOverlay = FabricMenuViewImplementation(frame: stretchHost.bounds)
  stretchHost.addSubview(stretchOverlay)
  stretchOverlay.layoutSubviews()
  expectHover(stretchOverlay, .circle, "Matching bounds starts as a dynamic circle")
  stretchHost.frame.size.width = 120
  stretchOverlay.frame = stretchHost.bounds
  stretchOverlay.layoutSubviews()
  expectHover(stretchOverlay, .fixedRect(CGRect(x: 0, y: 0, width: 36, height: 36), cornerRadius: 18, cornerCurve: .circular),
              "Widening the menu button switches to a fixedRect matching the content")
  stretchHost.prepareForRecycle()
  expectNoHover(stretchOverlay, "Recycling a MenuView clears its overlay button hover")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 11. React Native's resets and recycling, idempotent install, and untouched UIButtons.
do {
  let pressable = button(CGRect(x: 0, y: 0, width: 120, height: 44))
  pressable.layer.cornerRadius = 12
  pressable.finalizeUpdates(0)
  pressable.invalidateLayer()
  expectHover(pressable, .rect(cornerRadius: 12, cornerCurve: .circular), "invalidateLayer restores the hover")
  pressable.needsInvalidateLayer = true
  pressable.finalizeUpdates(0)
  expectHover(pressable, .rect(cornerRadius: 12, cornerCurve: .circular), "A layout pass restores the hover")

  pressable.frame.size = .zero
  pressable.needsInvalidateLayer = true
  pressable.finalizeUpdates(0)
  expectNoHover(pressable, "Collapsing to zero bounds clears hover even when invalidateLayer skips resetting it")
  pressable.frame.size = CGSize(width: 120, height: 44)
  pressable.needsInvalidateLayer = true
  pressable.finalizeUpdates(0)

  pressable.prepareForRecycle()
  expectNoHover(pressable, "Recycling clears the hover")
  pressable.finalizeUpdates(0)
  expectHover(pressable, .rect(cornerRadius: 12, cornerCurve: .circular), "A recycled view re-applies the same shape")

  let hidden = view(CGRect(x: 0, y: 50, width: 120, height: 44))
  T3VisionHover.setOverride(.enabled(.capsule), on: hidden)
  expectHover(hidden, .capsule, "An override enables hover")
  hidden.prepareForRecycle()
  hidden.finalizeUpdates(0)
  expectNoHover(hidden, "Recycling drops a stale override")

  T3VisionHover.install()
  check(class_getMethodImplementation(RCTViewComponentView.self, finalizeSelector) == installedFinalize,
        "A second install() must not hook again")
  check(class_getMethodImplementation(UIButton.self, layoutSelector) == originalButtonLayout,
        "Hooking the menu button must not change UIButton.layoutSubviews")
  check(class_getMethodImplementation(UIView.self, #selector(UIView.didMoveToWindow)) == originalViewMoveToWindow,
        "Hooking React Native views must not change UIView.didMoveToWindow")

  let container = UIView(frame: CGRect(x: 0, y: 100, width: 120, height: 44))
  screen.addSubview(container)
  let content = child(container.bounds, in: container, radius: 22)
  let plainButton = UIButton(frame: container.bounds)
  container.addSubview(plainButton)
  plainButton.layoutSubviews()
  expectNoHover(plainButton, "An unrelated UIButton keeps UIKit's hover")
  check(content.hoverStyle == nil, "An unrelated UIButton's sibling is untouched")
  screen.subviews.forEach { $0.removeFromSuperview() }
}

// 12. Pointer interaction attaches for mouse/trackpad hover, skips JS Gesture.Hover views, and cleans up.
do {
  let ownPointerInteractions: (UIView) -> [UIPointerInteraction] = { view in
    view.interactions.compactMap { $0 as? UIPointerInteraction }.filter { interaction in
      interaction.delegate.map { NSStringFromClass(type(of: $0)).contains("PointerDelegate") } ?? false
    }
  }

  let pill = button(CGRect(x: 0, y: 0, width: 120, height: 36))
  pill.layer.cornerRadius = 18
  pill.finalizeUpdates(0)
  check(ownPointerInteractions(pill).count == 1,
        "Interactive controls attach a UIPointerInteraction for mouse/trackpad hover")
  pill.finalizeUpdates(0)
  check(ownPointerInteractions(pill).count == 1,
        "Repeated sync must not stack duplicate pointer interactions")
  pill.prepareForRecycle()
  check(ownPointerInteractions(pill).isEmpty,
        "Recycling removes the pointer interaction")

  let jsHoverRow = button(CGRect(x: 0, y: 50, width: 320, height: 56))
  jsHoverRow.addGestureRecognizer(RNBetterHoverGestureRecognizer())
  jsHoverRow.finalizeUpdates(0)
  expectHover(jsHoverRow, nil, "A JS-hover row still gets gaze hoverStyle")
  check(ownPointerInteractions(jsHoverRow).isEmpty,
        "A view with its own RNBetterHoverGestureRecognizer skips UIPointerInteraction")

  let detector = RNGestureHandlerDetector(frame: CGRect(x: 0, y: 120, width: 320, height: 56))
  detector.addGestureRecognizer(RNBetterHoverGestureRecognizer())
  screen.addSubview(detector)
  let wrappedRow = RCTViewComponentView(frame: detector.bounds)
  wrappedRow.isAccessibilityElement = true
  wrappedRow.accessibilityTraits = .button
  detector.addSubview(wrappedRow)
  wrappedRow.finalizeUpdates(0)
  check(ownPointerInteractions(wrappedRow).isEmpty,
        "A row wrapped in an RNGestureHandlerDetector with Gesture.Hover skips UIPointerInteraction")

  let menuHost = MenuView(frame: CGRect(x: 0, y: 200, width: 140, height: 32))
  screen.addSubview(menuHost)
  let menuContent = child(menuHost.bounds, in: menuHost, radius: 16)
  let overlay = FabricMenuViewImplementation(frame: menuHost.bounds)
  menuHost.addSubview(overlay)
  overlay.layoutSubviews()
  check(ownPointerInteractions(overlay).count == 1,
        "Tap-mode menu overlay button gets UIPointerInteraction")
  overlay.isUserInteractionEnabled = false
  overlay.layoutSubviews()
  check(ownPointerInteractions(overlay).isEmpty,
        "Long-press menu overlay button drops UIPointerInteraction")
  _ = menuContent
  screen.subviews.forEach { $0.removeFromSuperview() }
}

print("T3VisionHover tests passed")
