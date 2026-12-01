#if os(macOS)
import Foundation
import ServiceManagement

/// Complete input state needed to build the `GanymedeMenuBar.app` `NSMenu`
/// tree (#1092). Pure value type so unit tests assert every menu item,
/// visibility rule, disabled state, submenu, and action without AppKit.
struct MenuBarPresentation: Equatable, Sendable {
    var snapshot: MenuBarSnapshot
    var primaryServer: MenuBarDiscoveredServer?
    var isMainAppRunning: Bool
    var isServerTransitioning: Bool
    var logFileURL: URL
    var homeDirectory: URL
    var bundledVersion: String?
    var serviceError: String?

    init(
        snapshot: MenuBarSnapshot,
        primaryServer: MenuBarDiscoveredServer? = nil,
        isMainAppRunning: Bool = false,
        isServerTransitioning: Bool = false,
        logFileURL: URL = BackgroundServer.defaultLogFileURL(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundledVersion: String? = nil,
        serviceError: String? = nil
    ) {
        self.snapshot = snapshot
        self.primaryServer = primaryServer
        self.isMainAppRunning = isMainAppRunning
        self.isServerTransitioning = isServerTransitioning
        self.logFileURL = logFileURL
        self.homeDirectory = homeDirectory
        self.bundledVersion = bundledVersion
        self.serviceError = serviceError
    }
}

/// Every user-invocable action in the persistent menu bar menu (#1092).
enum MenuBarAction: Equatable, Sendable {
    case openApp
    case openSettings
    case startBackgroundServer
    case restartBackgroundServer
    case stopBackgroundServer
    case openLoginItems
    case viewServerLog
    case openNotebook(URL)
    case kernelAction(MenuBarKernelAction, MenuBarKernel)
    case openServerInBrowser(URL)
    case stopOtherServer(MenuBarDiscoveredServer)
    case quitMainApp
    case quitMenuBar
}

/// Pure, AppKit-independent representation of a menu row in `GanymedeMenuBar.app`.
enum MenuBarMenuItem: Equatable, Sendable {
    case header(String)
    case info(String)
    case action(title: String, action: MenuBarAction, isEnabled: Bool = true)
    case submenu(title: String, items: [MenuBarMenuItem])
    case separator
}

/// Builds the full menu hierarchy for `GanymedeMenuBar.app` (#1092).
enum MenuBarMenuBuilder {
    static func build(from presentation: MenuBarPresentation) -> [MenuBarMenuItem] {
        let snapshot = presentation.snapshot
        var items: [MenuBarMenuItem] = []

        // 1. App launcher
        items.append(.action(title: "Open Ganymede", action: .openApp))
        items.append(.action(title: "Settings…", action: .openSettings))
        items.append(.separator)

        // 2. Background Server section
        items.append(.header(backgroundServerHeader(for: presentation)))
        if let serviceError = presentation.serviceError, !serviceError.isEmpty {
            items.append(.info(serviceError))
        }
        switch snapshot.serverMode {
        case .backgroundNeedsApproval:
            items.append(.action(title: "Open Login Items…", action: .openLoginItems))
            items.append(.action(
                title: "Stop Server",
                action: .stopBackgroundServer,
                isEnabled: !presentation.isServerTransitioning
            ))
        case .backgroundRunning, .backgroundEnabled:
            items.append(.action(
                title: "Restart Server",
                action: .restartBackgroundServer,
                isEnabled: !presentation.isServerTransitioning
            ))
            items.append(.action(
                title: "Stop Server",
                action: .stopBackgroundServer,
                isEnabled: !presentation.isServerTransitioning
            ))
        case .embeddedRunning, .failed, .stopped:
            items.append(.action(
                title: "Start Server",
                action: .startBackgroundServer,
                isEnabled: !presentation.isServerTransitioning
            ))
        }
        items.append(.action(title: "View Server Log", action: .viewServerLog))
        if snapshot.serverMode == .backgroundRunning || snapshot.serverMode == .embeddedRunning {
            items.append(.info(snapshot.mcpLine))
            items.append(.info(snapshot.tailnetLine))
        }

        // 3. Running Kernels (primary background server)
        items.append(.separator)
        items.append(.header(snapshot.kernelsHeader))
        if let actionError = snapshot.actionError, !actionError.isEmpty {
            items.append(.info(actionError))
        }
        if snapshot.kernels.isEmpty {
            items.append(.info(snapshot.emptyKernelsLine))
        } else {
            for kernel in snapshot.kernels {
                items.append(kernelSubmenu(
                    kernel: kernel,
                    serverRoot: presentation.primaryServer?.root
                ))
            }
        }

        // 4. Recent Executions (hidden when server returns 404 / unsupported)
        if snapshot.showRecentExecutions {
            items.append(.separator)
            items.append(.header("Recent Executions"))
            if let executions = snapshot.executions, !executions.isEmpty {
                for execution in executions {
                    items.append(.info(execution.label()))
                }
            } else {
                items.append(.info(snapshot.emptyExecutionsLine))
            }
        }

        // 5. Other Servers (N) (hidden when empty)
        if !snapshot.otherServers.isEmpty {
            items.append(.separator)
            items.append(.header("Other Servers (\(snapshot.otherServers.count))"))
            for instance in snapshot.otherServers {
                items.append(otherServerSubmenu(instance, presentation: presentation))
            }
        }

        // 6. Quit controls
        items.append(.separator)
        if presentation.isMainAppRunning {
            items.append(.action(title: "Quit Ganymede", action: .quitMainApp))
        }
        items.append(.action(title: "Quit Menu Bar", action: .quitMenuBar))

        return items
    }

    static func backgroundServerHeader(for presentation: MenuBarPresentation) -> String {
        if presentation.isServerTransitioning {
            return "Background Server · Updating…"
        }
        if presentation.serviceError != nil {
            return "Background Server · Error"
        }
        switch presentation.snapshot.serverMode {
        case .backgroundRunning:
            return "Background Server · Running"
        case .backgroundEnabled:
            return "Background Server · Starting…"
        case .backgroundNeedsApproval:
            return "Background Server · Needs Approval"
        case .embeddedRunning:
            return "Background Server · Stopped"
        case .failed:
            return "Background Server · Error"
        case .stopped:
            return "Background Server · Stopped"
        }
    }

    private static func kernelSubmenu(
        kernel: MenuBarKernel, serverRoot: URL?
    ) -> MenuBarMenuItem {
        var subItems: [MenuBarMenuItem] = []
        if let serverRoot, let notebookURL = kernel.openNotebookURL(serverRoot: serverRoot) {
            subItems.append(.action(title: "Open Notebook", action: .openNotebook(notebookURL)))
            subItems.append(.separator)
        }
        subItems.append(.action(title: "Interrupt", action: .kernelAction(.interrupt, kernel)))
        subItems.append(.action(title: "Restart", action: .kernelAction(.restart, kernel)))
        subItems.append(.separator)
        subItems.append(.action(title: "Shut Down", action: .kernelAction(.shutDown, kernel)))
        return .submenu(title: kernel.label, items: subItems)
    }

    private static func otherServerSubmenu(
        _ instance: MenuBarServerInstance,
        presentation: MenuBarPresentation
    ) -> MenuBarMenuItem {
        var subItems: [MenuBarMenuItem] = [
            .info(instance.server.subtitle(
                homeDirectory: presentation.homeDirectory,
                bundledVersion: presentation.bundledVersion
            )),
            .separator,
        ]
        if let kernelsError = instance.kernelsError {
            subItems.append(.info("Couldn’t load kernels: \(kernelsError)"))
        } else if instance.kernels.isEmpty {
            subItems.append(.info("No running kernels"))
        } else {
            for kernel in instance.kernels {
                subItems.append(kernelSubmenu(kernel: kernel, serverRoot: instance.server.root))
            }
        }
        subItems.append(.separator)
        subItems.append(.action(
            title: "Open in Browser",
            action: .openServerInBrowser(instance.server.openHTMLURL ?? instance.server.url)
        ))
        if instance.canStop {
            subItems.append(.action(
                title: "Stop Server",
                action: .stopOtherServer(instance.server)
            ))
        }
        return .submenu(
            title: instance.summaryLabel(homeDirectory: presentation.homeDirectory),
            items: subItems
        )
    }
}
#endif
