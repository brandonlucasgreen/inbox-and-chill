import SwiftUI

/// A source's icon is named by `ConnectorKindDescriptor.systemImage`, which
/// is an SF Symbol name — except for the brands whose own mark ships as a
/// custom symbol in `Assets.xcassets` (`<name>.symbolset`). A custom symbol
/// sizes with the font and tints like an SF Symbol, so every call site keeps
/// its `.font`/`.foregroundStyle` and only swaps the initializer.
///
/// `Image(systemName:)` cannot load an asset-catalog symbol and
/// `Image(_:)` cannot load an SF Symbol, so the split has to be named here.
/// Use `Image(symbol:)` / `Label(_:symbol:)` anywhere a source's icon is
/// drawn; a name missing from `custom` that is not an SF Symbol draws
/// nothing, with no warning.
enum SourceSymbol {
    static let custom: Set<String> = ["buffer"]
}

extension Image {
    init(symbol name: String) {
        if SourceSymbol.custom.contains(name) {
            self.init(name)
        } else {
            self.init(systemName: name)
        }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: some StringProtocol, symbol name: String) {
        self.init {
            Text(title)
        } icon: {
            Image(symbol: name)
        }
    }
}
