import SwiftUI
import UIKit

/// A stored preference: its UserDefaults key and the value used when nothing is stored.
struct ReaderPreference<Value> {
    let key: String
    let defaultValue: Value
}

/// Every user preference, in one table. Views read and write them with
/// `@AppStorage(ReaderPreferences.x) var x: T`. Keys are the original
/// UserDefaults keys, so stored settings survive. Speech rate is owned by
/// SpeechReader.
enum ReaderPreferences {
    static let fontSize = ReaderPreference(key: "readerFontSize", defaultValue: 17.5)
    static let lineSpacing = ReaderPreference(key: "readerLineSpacing", defaultValue: 3.0)
    static let fontWeight = ReaderPreference(key: "readerFontWeight.v3", defaultValue: Double(UIFont.Weight.regular.rawValue))
    static let hyphenation = ReaderPreference(key: "readerHyphenation", defaultValue: false)
    static let justified = ReaderPreference(key: "readerJustified", defaultValue: false)
    static let fontFamily = ReaderPreference(key: "readerFontFamily", defaultValue: ReaderFontFamily.system)
    static let theme = ReaderPreference(key: "readerTheme", defaultValue: ReaderThemeName.light)
    static let highlightStyle = ReaderPreference(key: "readerHighlightStyle", defaultValue: HighlightStyle.marker)
    static let pageMode = ReaderPreference(key: "readerPageMode", defaultValue: PageMode.scroll)
    static let keepAwake = ReaderPreference(key: "readerKeepAwake", defaultValue: false)
    static let paperTexture = ReaderPreference(key: "readerPaperTexture", defaultValue: true)
    static let lampIntensity = ReaderPreference(key: "readerLamp", defaultValue: 0.0)
    static let showWhereWasI = ReaderPreference(key: "readerWhereWasI", defaultValue: true)
    static let lastBookID = ReaderPreference(key: "lastBookID", defaultValue: "")
    static let librarySort = ReaderPreference(key: "librarySort", defaultValue: LibrarySort.recent)
}

extension AppStorage {
    init(_ preference: ReaderPreference<Value>) where Value == Bool {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }

    init(_ preference: ReaderPreference<Value>) where Value == Double {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }

    init(_ preference: ReaderPreference<Value>) where Value == String {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }

    init(_ preference: ReaderPreference<Value>) where Value: RawRepresentable, Value.RawValue == String {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }
}
