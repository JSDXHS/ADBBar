import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class UpdateController {
    public enum Phase: Equatable {
        case idle
        case checking
        case upToDate(version: String)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, progress: Double)
        case verifying(ReleaseInfo)
        case installing(ReleaseInfo)
        case openedDMG(ReleaseInfo, dmgURL: URL)
        case failed(String)
    }

    public var phase: Phase = .idle

    @ObservationIgnored private let showToast: (ToastMessage.Style, String, String?, URL?) -> Void

    public init(showToast: @escaping (ToastMessage.Style, String, String?, URL?) -> Void) {
        self.showToast = showToast
    }

    public var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .installing:
            return true
        default:
            return false
        }
    }

    public func checkForUpdates() {
        guard !isBusy else { return }
        phase = .checking
        Task { [weak self] in
            guard let self else { return }
            do {
                let release = try await UpdateService.checkForUpdates()
                if release.version > UpdateService.currentVersion {
                    self.phase = .available(release)
                    self.showToast(.info, "发现新版本 v\(release.version.displayString)", nil, nil)
                } else {
                    let currentLabel = UpdateService.currentVersionString ?? release.version.displayString
                    self.phase = .upToDate(version: currentLabel)
                }
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    public func downloadAndInstall(_ release: ReleaseInfo) {
        guard !isBusy else { return }
        phase = .downloading(release, progress: 0)
        Task { [weak self] in
            guard let self else { return }
            do {
                let dmgURL = try await UpdateService.downloadAndVerifyDMG(
                    release: release,
                    onProgress: { [weak self] ratio in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if case .downloading = self.phase {
                                self.phase = .downloading(release, progress: ratio)
                            }
                        }
                    },
                    onVerifying: { [weak self] in
                        Task { @MainActor [weak self] in
                            self?.phase = .verifying(release)
                        }
                    }
                )

                self.phase = .installing(release)
                let outcome = try await UpdateService.installOrOpenDMG(dmgURL: dmgURL)
                switch outcome {
                case .scheduledRelaunch:
                    NSApp.terminate(nil)
                case .openedDMG(let url):
                    self.phase = .openedDMG(release, dmgURL: url)
                    self.showToast(.info, "已下载并打开 DMG，请拖入「应用程序」覆盖安装", nil, nil)
                }
            } catch {
                self.phase = .failed(error.localizedDescription)
                self.showToast(.error, "更新失败：\(error.localizedDescription)", nil, nil)
            }
        }
    }

    public func openReleasePage(_ release: ReleaseInfo) {
        NSWorkspace.shared.open(release.htmlURL)
    }
}
