import SwiftUI

@main
struct AirconApp: App {
    @StateObject private var remote = Remote()
    @State private var link: SetupLink?
    @State private var settings = false

    var body: some Scene {
        WindowGroup {
            Group {
                if remote.device == nil {
                    SetupView(remote: remote, link: link, canClose: false).id(link?.id)
                } else {
                    RemoteView(remote: remote) { link = nil; settings = true }
                        .sheet(isPresented: $settings) {
                            SetupView(remote: remote, link: link, canClose: true).id(link?.id)
                        }
                }
            }
            .onOpenURL { url in
                guard let l = SetupLink(url) else { return }
                link = l
                if remote.device != nil { settings = true }
            }
        }
    }
}
