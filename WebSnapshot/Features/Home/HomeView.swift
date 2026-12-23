import SwiftUI
import SwiftData
import AppKit
import Combine


struct HomeView: View {
    @StateObject private var homeViewState = HomeViewState()

    @StateObject private var libraryViewState = LibraryViewState()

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
            FetchView {
                url in

                libraryViewState.showSavedPDF(url)

                homeViewState.navigationDestination = .library
            }
            
        case .library:
            LibraryView(libraryViewState: libraryViewState)
        
        case .settings:
            SettingsView()
        
        default:
            EmptyView()
        
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $homeViewState.navigationDestination) {
                
                NavigationLink(value: NavigationDestination.fetch) {
                    Label("Fetch", systemImage: "globe")
                }

                NavigationLink(value: NavigationDestination.library) {
                    Label("Library", systemImage: "books.vertical")
                }

                if homeViewState.navigationDestination == .library, libraryViewState.selectedPDFFile == nil {
                    LibrarySidebar(libraryViewState: libraryViewState)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    homeViewState.navigationDestination = .settings
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(homeViewState.navigationDestination == .settings ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityAddTraits(homeViewState.navigationDestination == .settings ? .isSelected : [])
                .padding(10)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 260)
        } detail: {
            detail(homeViewState.navigationDestination)
        }
        .onAppear {
            updateApplicationAppearance(appearance)
        }
        .disabled(librarySyncState.isSwitching)
        .onReceive(librarySyncService.crypto.$sessionID.dropFirst()) {
            sessionID in

            if sessionID == nil, libraryViewState.selectedPDFFile?.isEncrypted == true {
                libraryViewState.selectedPDFFile = nil
            }
            
        }
        .onChange(of: homeViewState.navigationDestination) {
            previous, _ in

            if previous == .library {
                LibraryViewService.closeDisplayedPDF(libraryViewState)
            }
        }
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
