#!/bin/bash
set -euo pipefail
module_dir=$(cd "$(dirname "$0")/.." && pwd)
sdk=$(xcrun --sdk macosx --show-sdk-path)
compiler=$(xcrun --find swiftc)
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
# Compile the real hover code; only the Expo bridge is stubbed. ExpoView is a Fabric
# RCTViewComponentView, which tests/ios/main.swift fakes along with the menu button.
python3 - "$module_dir" "$output/main.swift" <<'PYTHON'
import sys
from pathlib import Path
module = Path(sys.argv[1])
source = (module / "ios/T3VisionHover.swift").read_text()
source = source.replace("import ExpoModulesCore\n", "")
stubs = """
public final class AppContext {}
class ExpoView: RCTViewComponentView {
  public required init(appContext: AppContext? = nil) { super.init(frame: .zero) }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }
}
open class ExpoAppDelegateSubscriber: UIResponder {}
"""
Path(sys.argv[2]).write_text(source + "\n" + stubs + "\n" + (module / "tests/ios/main.swift").read_text())
PYTHON
"$compiler" -swift-version 6 -target "$(uname -m)-apple-ios18.0-macabi" -sdk "$sdk" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" \
  "$output/main.swift" -o "$output/hover-tests"
"$output/hover-tests"
