# Vendored SwiftUIMath

Upstream: [gonzalezreal/swiftui-math](https://github.com/gonzalezreal/swiftui-math) — native
SwiftUI + Core Graphics math typesetting, no WebView and no JavaScript. MIT licensed.
Vendored from `main` (tree `cf7c701`) on 2026-12-11.

This is the **real upstream renderer**, not a reimplementation. It ships the full
typesetter (`Internal/Display/Typesetter.swift`, ~116 KB), the LaTeX parser
(`Internal/Syntax/Parser.swift`), real OpenType math metrics, and the Latin Modern font.
Vektor uses it on both the iPhone and the Apple Watch.

## Why the sources are patched

Upstream is a Swift 6 package built by SwiftPM. Vektor builds packages with `swiftc`
directly (see `tools/build_ipa_unsigned.sh`) on Xcode 15.2 / Swift 5.9.2, so three
mechanical patches are applied. They do not change layout behaviour:

1. **`@Entry` → explicit `EnvironmentKey`** in `TypesettingStyle.swift`,
   `RenderingMode.swift`, and `Font.swift` (`@Entry` needs Swift 5.10+).
2. **`Bundle.module` → `MathResources.bundle`** in `Internal/Font/FontRegistry.swift`.
   SwiftPM generates `Bundle.module`; here the resource bundle is copied next to the
   executable and looked up through `Bundle.main`.
3. **`.compactMap(\.self)` → `.compactMap { $0 }`** in the atom description files,
   because key-path-as-function inference differs on the 5.9 compiler.
4. **Unconstrained width means natural width** in `Math.swift`. A horizontal `ScrollView`
   (or any ideal-size measurement) proposes zero/nil width; upstream collapsed the
   formula to an empty node. Vektor treats that as `100_000` so the view reports its
   natural size.
5. **Long-formula wrapping** in `Internal/Display/Typesetter.swift`: upstream disabled all
   later line breaks after a formula used 60% of the width early (it mistook the
   three-atom look-ahead window for the remaining atom count). The shortcut is removed,
   so long equations wrap instead of overflowing the bubble.

`VektorMathSupport.swift` is Vektor's own file: `Math.canRender` for the raw-source
fallback, and `Math.naturalSize` for sizing horizontal scrollers. It is not upstream code.

Everything else is byte-for-byte upstream.

## Fonts

`mathFonts.bundle` is pruned to the default Latin Modern face (`latinmodern-math.otf` +
its metrics `.plist`), its GUST/OFL licences, and an `Info.plist`. That is ~0.8 MB per app
bundle instead of ~7 MB. `Math.Font` can still be extended with the other faces by
copying them back from upstream and adding them to the build script's resource copy.

## Updating

1. Clone upstream at the desired revision.
2. Replace `Sources/SwiftUIMath` (keep this file and `mathFonts.bundle`'s pruned face).
3. Re-apply the three patches above.
4. `python3 tools/validate_project.py` and `./tools/build_ipa_unsigned.sh`.
