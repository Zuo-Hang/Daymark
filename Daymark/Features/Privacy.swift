import SwiftUI
import LocalAuthentication
#if os(iOS)
import UIKit
#endif

@MainActor @Observable final class Privacy {
    private static let key = "Daymark.appLock.v1"
    private(set) var enabled = UserDefaults.standard.bool(forKey: key)
    private(set) var locked = UserDefaults.standard.bool(forKey: key)
    var error: String?
    var verifying = false
    private var generation = 0
    #if os(iOS)
    private weak var originalWindow: UIWindow?
    private var shield: UIWindow?
    func enterBackground() {
        generation += 1
        locked = enabled
        if locked { shield?.makeKey() }
    }
    func update(_ phase: ScenePhase, scene: UIWindowScene) {
        if phase == .active && !locked {
            shield?.isHidden = true
            shield = nil
            if let originalWindow, !originalWindow.isHidden { originalWindow.makeKey() }
            originalWindow = nil
            return
        }
        if shield == nil {
            originalWindow = scene.windows.first(where: { $0.isKeyWindow })
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.rootViewController = UIHostingController(rootView: LockScreen(privacy: self))
            cover.backgroundColor = .systemBackground
            cover.isHidden = false
            shield = cover
        }
        if locked {
            scene.windows.filter { $0 !== shield }.forEach { $0.endEditing(true) }
            shield?.makeKey()
        }
    }
    #else
    func enterBackground() {
        if !verifying { generation += 1; locked = enabled }
    }
    #endif
    func verify(changeSetting: Bool = false) async {
        guard !verifying else { return }
        let token = generation
        verifying = true
        error = nil
        defer { verifying = false }
        do {
            let context = LAContext()
            let reason = changeSetting ? "验证身份以修改 Daymark 应用锁" : "解锁 Daymark 私人记录"
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason),
                  token == generation else { return }
            if changeSetting {
                enabled.toggle()
                UserDefaults.standard.set(enabled, forKey: Self.key)
            }
            locked = false
            #if os(iOS)
            if let scene = shield?.windowScene, scene.activationState == .foregroundActive {
                update(.active, scene: scene)
            }
            #endif
        } catch { self.error = "未通过验证，请重试或检查设备密码设置。" }
    }
}

struct LockScreen: View {
    @Environment(\.daymarkTheme) private var theme
    let privacy: Privacy
    var body: some View {
        VStack(spacing: DS.inset) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(theme.accent)
            Text("Daymark").font(.title.bold())
            if privacy.locked {
                Button("验证身份并解锁") { Task { await privacy.verify() } }
                    .buttonStyle(.borderedProminent).disabled(privacy.verifying)
                if let error = privacy.error { Text(error).font(.caption) }
                if let voice = VoiceCapture.active {
                    Button("停止录音", role: .destructive) { voice.finish() }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
    }
}

#if os(iOS)
struct ShieldAnchor: UIViewRepresentable {
    let privacy: Privacy
    let phase: ScenePhase
    final class Anchor: UIView {
        var changed: ((UIWindowScene) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { changed?(scene) }
        }
    }
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {
        view.changed = { scene in privacy.update(phase, scene: scene) }
        if let scene = view.window?.windowScene { privacy.update(phase, scene: scene) }
    }
}
#endif
