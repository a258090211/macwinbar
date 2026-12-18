import AppKit

@main
struct RestoreDock {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.isEmpty || arguments == ["--reset-delays"] else {
            print("""
            ./Support/restore-dock.sh  根据 WindowBar 备份恢复程序坞，保留后续修改。
            ./Support/restore-dock.sh --reset-delays  仅在备份丢失或损坏时使用。清除恰为 24 小时的唤醒延迟，归档损坏的备份。
            """)
            exit(arguments == ["--help"] ? 0 : 2)
        }
        let bundleID = "local.fengmiao.WindowBar"
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            fail("WindowBar 正在运行。请从菜单选择「恢复系统程序坞」，或退出后再运行此脚本。")
        }
        guard let defaults = UserDefaults(suiteName: bundleID) else { fail("无法打开 WindowBar 偏好设置。") }
        let dock = DockMode(defaults: defaults)
        do {
            if arguments == ["--reset-delays"] {
                try dock.resetSuppressedDelays()
                print("已检查并清除 24 小时的唤醒延迟。程序坞位置和自动隐藏设置保持不变。")
            } else {
                guard dock.enabled else { fail("未找到 WindowBar 程序坞备份，未修改设置。") }
                try dock.restore()
                print("已根据 WindowBar 备份恢复程序坞。")
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
