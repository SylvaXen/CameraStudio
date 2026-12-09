import SwiftUI
import SharedContracts

extension EnvironmentValues {
    @Entry var studioLanguage: StudioLanguage = .system
}

@MainActor
func languagePicker(model: WorkbenchModel) -> some View {
    @Bindable var model = model
    return Picker(model.language.text("语言"), selection: $model.language) {
        ForEach(StudioLanguage.allCases) { language in
            Text(language == .system ? model.language.text("跟随系统") : language.name)
                .tag(language)
        }
    }
}
