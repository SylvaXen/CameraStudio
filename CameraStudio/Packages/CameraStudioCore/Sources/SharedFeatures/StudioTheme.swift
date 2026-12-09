import Foundation
import SwiftUI
import SharedContracts

public enum StudioTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    static let preferenceKey = "CameraStudio.theme"
    static var preference: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }
    public var id: Self { self }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@MainActor func themePicker(model: WorkbenchModel) -> some View {
    @Bindable var model = model
    let language = model.language
    return Picker(language.text("外观"), selection: $model.theme) {
        ForEach(StudioTheme.allCases) { Text(language.text($0.title)).tag($0) }
    }
}
