import SwiftUI
import SwiftData
import AppKit


struct HomeView: View {
    @StateObject private var homeViewState = HomeViewState()
    
    @EnvironmentObject private var librarySyncService: LibrarySyncService
    
    @Query private var appearanceSettings: [AppearanceSettings]
    
    @Binding var settingsRequested: Bool
    
    private var librarySyncState: LibrarySyncState {
        librarySyncService.librarySyncState
    }

    private var appearance: AppearanceSettings.Appearance {
        appearance(appearanceSettings)
    }

    private func appearance(_ settings: [AppearanceSettings]) -> AppearanceSettings.Appearance {
        settings.first?.appearance ?? .system
    }

    private func updateApplicationAppearance(_ appearance: AppearanceSettings.Appearance) {
        let applicationAppearance: NSAppearance? = switch appearance {
            
        case .light:
            NSAppearance(named: .aqua)
        
        case .dark:
            NSAppearance(named: .darkAqua)
            
        case .system:
            nil
        }

        NSApp.appearance = applicationAppearance

        for window in NSApp.windows {
            window.appearance = applicationAppearance
            
            window.contentView?.appearance = applicationAppearance
        }
    }
    
    @ViewBuilder
    private func detail(_ navigationDestination: NavigationDestination?) -> some View {
        switch navigationDestination {
            
        case .fetch:
            FetchView()
            
        case .library:
            LibraryView()
        
        case .settings:
            SettingsView()
        
        default:
            EmptyView()
        
        }
    }

    var body: some View {
        // Side
        NavigationSplitView {
            List(selection: $homeViewState.navigationDestination) {
                
                NavigationLink(value: NavigationDestination.fetch) {
                    Label("Fetch", systemImage: "magnifyingglass")
                }

                NavigationLink(value: NavigationDestination.library) {
                    Label("Library", systemImage: "folder")
                }

                NavigationLink(value: NavigationDestination.settings) {
                    Label("Settings", systemImage: "gear")
                }
                
            }
        } detail: {
            detail(homeViewState.navigationDestination)
        }
        .onAppear {
            updateApplicationAppearance(appearance)
        }
        .disabled(librarySyncState.isSwitching)
        .onChange(of: appearance) {
            
            _, changedAppearance in
            
            updateApplicationAppearance(changedAppearance)
        }
        .onChange(of: settingsRequested, initial: true) {
            
            guard settingsRequested else {
                return
            }

            homeViewState.navigationDestination = .settings
            
            settingsRequested = false
            
        }
    }
}

#Preview {
    let librarySyncService = LibrarySyncService()
    
    let libraryContentService = LibraryContentService(librarySyncService)

    HomeView(settingsRequested: .constant(false))
        .environmentObject(libraryContentService)
        .environmentObject(librarySyncService)
}
