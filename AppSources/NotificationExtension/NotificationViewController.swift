import UIKit
import SwiftUI
import UserNotifications
import UserNotificationsUI

/// 睡前整理通知長按展開預覽的 `UNNotificationContentExtension` 控制器。
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private var hostingController: UIHostingController<WrapUpNotificationView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        embedSwiftUIView()
    }

    func didReceive(_ notification: UNNotification) {
        // 每次收到通知展開時重新讀取最新快取資料
        hostingController?.rootView = WrapUpNotificationView()
    }

    private func embedSwiftUIView() {
        let controller = UIHostingController(rootView: WrapUpNotificationView())
        controller.view.backgroundColor = .black
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controller.view)

        NSLayoutConstraint.activate([
            controller.view.topAnchor.constraint(equalTo: view.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        controller.didMove(toParent: self)
        self.hostingController = controller
    }
}
