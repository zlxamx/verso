// iPhone 版入口。依赖装配在 PhoneEnvironment，路由在 Route.swift，导航栈在 RootView。
import SwiftUI

@main
struct VersoPhoneApp: App {
  @State private var env = PhoneEnvironment.live()
  @State private var router = Router()

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(env)
        .environment(router)
    }
  }
}
