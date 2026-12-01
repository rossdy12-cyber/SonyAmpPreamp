import SwiftUI

@main
struct HarborNASApp: App {
    @StateObject private var model = HarborModel()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model).preferredColorScheme(.dark)
        }
    }
}
