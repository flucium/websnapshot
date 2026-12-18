import SwiftUI


extension EnvironmentValues {
    @Entry var showLibraryHistory: Binding<Bool> = .constant(false)
    @Entry var showLibraryDetails: Binding<Bool> = .constant(false)
    @Entry var showLibraryTags: Binding<Bool> = .constant(true)
}
