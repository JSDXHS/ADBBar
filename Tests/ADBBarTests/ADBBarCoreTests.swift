import AppKit
import CoreImage
import XCTest
@testable import ADBBarCore

final class ADBBarCoreTests: XCTestCase {
    func testParseDevicesListOutput() {
        let sample = """
        List of devices attached
        EMU0001234             device usb:0-1 product:OnePlus8Pro_CH model:IN2020 device:OnePlus8Pro transport_id:1
        192.168.1.55:5555      device product:coral model:Pixel_4_XL device:coral transport_id:2
        emulator-5554          unauthorized transport_id:3
        R3CN10ABCDE            offline transport_id:4
        """

        let devices = ADBService.parseDevicesListOutput(sample)
        XCTAssertEqual(devices.count, 4)

        XCTAssertEqual(devices[0].serial, "EMU0001234")
        XCTAssertEqual(devices[0].state, .device)
        XCTAssertEqual(devices[0].connectionType, .usb)
        XCTAssertEqual(devices[0].rawModel, "IN2020")
        XCTAssertEqual(devices[0].rawProduct, "OnePlus8Pro_CH")

        XCTAssertEqual(devices[1].serial, "192.168.1.55:5555")
        XCTAssertEqual(devices[1].connectionType, .wifi)
        XCTAssertEqual(devices[1].effectiveIPAddress, "192.168.1.55")

        XCTAssertEqual(devices[2].state, .unauthorized)
        XCTAssertFalse(devices[2].state.isOnline)

        XCTAssertEqual(devices[3].state, .offline)
    }

    func testParseDeviceDetailsOutput() {
        let sample = """
        __MFG__
        OnePlus
        __MOD__
        IN2020
        __VER__
        11
        __SDK__
        30
        __WMS__
        Physical size: 1080x2376
        __BAT__
          AC powered: false
          USB powered: false
          Wireless powered: false
          status: 3
          level: 72
        __IP__
            inet 192.168.1.108/24 brd 192.168.1.255 scope global wlan0
        __IP2__
        192.168.1.0/24 dev wlan0 proto kernel scope link src 192.168.1.108
        """

        let details = ADBService.parseDeviceDetailsOutput(sample)
        XCTAssertEqual(details.manufacturer, "OnePlus")
        XCTAssertEqual(details.model, "IN2020")
        XCTAssertEqual(details.androidVersion, "11")
        XCTAssertEqual(details.apiLevel, "30")
        XCTAssertEqual(details.resolution, "1080x2376")
        XCTAssertEqual(details.batteryLevel, 72)
        XCTAssertFalse(details.isCharging)
        XCTAssertEqual(details.ipAddress, "192.168.1.108")
    }

    func testDeviceDisplayNameDeduplication() {
        let d1 = ADBDevice(serial: "123", state: .device, manufacturer: "OnePlus", model: "OnePlus 8 Pro")
        XCTAssertEqual(d1.displayName, "OnePlus 8 Pro")

        let d2 = ADBDevice(serial: "456", state: .device, manufacturer: "xiaomi", model: "23127PN0CC")
        XCTAssertEqual(d2.displayName, "Xiaomi 23127PN0CC")
    }

    func testParseForegroundActivity() {
        let sample = """
          mCurrentFocus=null
          mFocusedApp=ActivityRecord{21e6ce4 u0 com.example.shop/com.example.shop.search.SearchResultActivity t15644}
        """
        let activity = ADBService.parseForegroundActivity(from: sample)
        XCTAssertEqual(activity, "com.example.shop/com.example.shop.search.SearchResultActivity")
    }

    func testADBErrorTranslator() {
        let options = InstallOptions()
        let sigError = """
        adb: failed to install /tmp/app.apk: Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: Package com.example.demo signatures do not match previously installed version; ignoring!]
        """
        let t1 = ADBErrorTranslator.translateInstallError(rawOutput: sigError, options: options)
        XCTAssertEqual(t1.extractedPackageName, "com.example.demo")
        XCTAssertEqual(t1.suggestedAction, .uninstallAndRetry(packageName: "com.example.demo"))
        XCTAssertTrue(t1.friendlyMessage.contains("签名"))

        let testOnlyError = "Failure [INSTALL_FAILED_TEST_ONLY: installPackageLI]"
        let t2 = ADBErrorTranslator.translateInstallError(rawOutput: testOnlyError, options: options)
        XCTAssertEqual(t2.suggestedAction, .retryWithTestOnly)

        var noDowngradeOptions = InstallOptions()
        noDowngradeOptions.allowDowngrade = false
        let downgradeError = "Failure [INSTALL_FAILED_VERSION_DOWNGRADE]"
        let t3 = ADBErrorTranslator.translateInstallError(rawOutput: downgradeError, options: noDowngradeOptions)
        XCTAssertEqual(t3.suggestedAction, .enableDowngradeAndRetry)
    }

    func testAPKBinaryManifestParserUTF8AndUTF16() {
        let strings = ["manifest", "package", "versionName", "com.adbbar.sample", "2.4.1"]

        let utf8Data = buildMockAXML(strings: strings, utf8: true)
        let parsedUTF8 = APKMetadataParser.parseBinaryManifest(data: utf8Data)
        XCTAssertEqual(parsedUTF8.packageName, "com.adbbar.sample")
        XCTAssertEqual(parsedUTF8.versionName, "2.4.1")

        let utf16Data = buildMockAXML(strings: strings, utf8: false)
        let parsedUTF16 = APKMetadataParser.parseBinaryManifest(data: utf16Data)
        XCTAssertEqual(parsedUTF16.packageName, "com.adbbar.sample")
        XCTAssertEqual(parsedUTF16.versionName, "2.4.1")
    }

    func testResolveMainLauncherActivitySkipsLeakCanary() {
        let pkg = "com.example.app"
        let querySample = """
        2 activities found:
          Activity #0:
            priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
            com.example.app/com.example.app.MainActivity
          Activity #1:
            priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
            com.example.app/leakcanary.internal.activity.LeakLauncherActivity
        """
        let queryCandidates = ADBService.parseLauncherActivities(fromQueryOutput: querySample, packageName: pkg)
        XCTAssertEqual(queryCandidates, [
            "com.example.app/com.example.app.MainActivity",
            "com.example.app/leakcanary.internal.activity.LeakLauncherActivity"
        ])
        XCTAssertEqual(
            ADBService.selectBestLauncherActivity(candidates: queryCandidates, packageName: pkg),
            "com.example.app/com.example.app.MainActivity"
        )

        // 即使 LeakLauncherActivity 排在最前面，也应跳过调试入口并选中真正的主入口
        let reversed = [
            "com.example.app/leakcanary.internal.activity.LeakLauncherActivity",
            "com.example.app/com.example.app.MainActivity"
        ]
        XCTAssertEqual(
            ADBService.selectBestLauncherActivity(candidates: reversed, packageName: pkg),
            "com.example.app/com.example.app.MainActivity"
        )

        let dumpsysSample = """
              android.intent.action.MAIN:
                283d18b com.example.app/leakcanary.internal.activity.LeakLauncherActivity filter 87ac268
                  Action: "android.intent.action.MAIN"
                  Category: "android.intent.category.LAUNCHER"
                f0ea008 com.example.app/com.example.app.MainActivity filter c2cc3a1
                  Action: "android.intent.action.MAIN"
                  Category: "android.intent.category.LAUNCHER"
              com.example.app.push.target:
                bbcd711 com.example.app/com.example.app.push.PushTargetActivity filter 114f076
                  Action: "com.example.app.push.target"
        """
        let dumpsysCandidates = ADBService.parseLauncherActivities(fromDumpsysOutput: dumpsysSample, packageName: pkg)
        XCTAssertEqual(dumpsysCandidates, [
            "com.example.app/leakcanary.internal.activity.LeakLauncherActivity",
            "com.example.app/com.example.app.MainActivity"
        ])
        XCTAssertEqual(
            ADBService.selectBestLauncherActivity(candidates: dumpsysCandidates, packageName: pkg),
            "com.example.app/com.example.app.MainActivity"
        )
    }

    func testParseScreenStateAndButtonAvailability() {
        // 1. 亮屏且已解锁（真机实测输出）
        let awakeUnlocked = ADBService.parseScreenState(
            powerOutput: """
              mWakefulness=Awake
            Display Power: state=ON
            """,
            keyguardOutput: """
                KeyguardServiceDelegate
                  showing=false
                  showingAndNotOccluded=true
            """
        )
        XCTAssertEqual(awakeUnlocked.isScreenOn, true)
        XCTAssertEqual(awakeUnlocked.isKeyguardLocked, false)
        let devUnlocked = ADBDevice(serial: "1", state: .device, isScreenOn: awakeUnlocked.isScreenOn, isKeyguardLocked: awakeUnlocked.isKeyguardLocked)
        XCTAssertFalse(devUnlocked.canWakeOrUnlock)
        XCTAssertFalse(devUnlocked.isShowingLockscreen)
        XCTAssertTrue(devUnlocked.canSleepScreen)

        // 2. 亮屏但处于锁屏页
        let awakeLocked = ADBService.parseScreenState(
            powerOutput: "  mWakefulness=Awake\nDisplay Power: state=ON",
            keyguardOutput: "  KeyguardServiceDelegate\n    showing=true\n    showingAndNotOccluded=false"
        )
        XCTAssertEqual(awakeLocked.isScreenOn, true)
        XCTAssertEqual(awakeLocked.isKeyguardLocked, true)
        let devLocked = ADBDevice(serial: "2", state: .device, isScreenOn: awakeLocked.isScreenOn, isKeyguardLocked: awakeLocked.isKeyguardLocked)
        XCTAssertTrue(devLocked.canWakeOrUnlock)
        XCTAssertTrue(devLocked.isShowingLockscreen)
        XCTAssertTrue(devLocked.canSleepScreen)

        // 3. 熄屏状态（含 DOZE / Asleep）
        let asleepState = ADBService.parseScreenState(
            powerOutput: "  mWakefulness=Asleep\nDisplay Power: state=OFF",
            keyguardOutput: "  isKeyguardShowing=true"
        )
        XCTAssertEqual(asleepState.isScreenOn, false)
        XCTAssertEqual(asleepState.isKeyguardLocked, true)
        let devAsleep = ADBDevice(serial: "3", state: .device, isScreenOn: asleepState.isScreenOn, isKeyguardLocked: asleepState.isKeyguardLocked)
        XCTAssertTrue(devAsleep.canWakeOrUnlock)
        XCTAssertFalse(devAsleep.isShowingLockscreen)
        XCTAssertFalse(devAsleep.canSleepScreen)
    }

    func testScreenRecordingResolutionScaling() {
        XCTAssertNil(ScreenRecordingResolutionScale.scaledSize(from: "1080x2376", scale: .original))
        // 1080 * 0.75 = 810 -> 16 像素向下对齐 = 800; 2376 * 0.75 = 1782 -> 16 像素向下对齐 = 1776
        XCTAssertEqual(ScreenRecordingResolutionScale.scaledSize(from: "1080x2376", scale: .percent75), "800x1776")
        // 1080 * 0.5 = 540 -> 528; 2376 * 0.5 = 1188 -> 1184
        XCTAssertEqual(ScreenRecordingResolutionScale.scaledSize(from: "1080 x 2376", scale: .percent50), "528x1184")
        XCTAssertNil(ScreenRecordingResolutionScale.scaledSize(from: "invalid", scale: .percent50))
        XCTAssertNil(ScreenRecordingResolutionScale.scaledSize(from: nil, scale: .percent75))
    }

    func testScreenRecordingArgumentsAndTimeLimitFallback() {
        let options = ScreenRecordingOptions(
            bitRate: .ultra,
            resolutionScale: .percent75,
            timeLimit: .unlimited,
            showTaps: true,
            includeBugreportInfo: true
        )

        // Android 11 (API 30) 不支持 `--time-limit 0`，应回退为 180
        let argsAPI30 = ScreenRecorderService.buildScreenrecordArguments(
            options: options,
            deviceResolution: "1080x2400",
            apiLevel: 30,
            remotePath: "/data/local/tmp/rec.mp4"
        )
        XCTAssertEqual(argsAPI30, [
            "screenrecord",
            "--size", "800x1792",
            "--bit-rate", "16000000",
            "--time-limit", "180",
            "--bugreport",
            "/data/local/tmp/rec.mp4"
        ])

        // Android 14 (API 34) 允许 `--time-limit 0`
        let argsAPI34 = ScreenRecorderService.buildScreenrecordArguments(
            options: options,
            deviceResolution: "1080x2400",
            apiLevel: 34,
            remotePath: "/data/local/tmp/rec.mp4"
        )
        XCTAssertEqual(argsAPI34, [
            "screenrecord",
            "--size", "800x1792",
            "--bit-rate", "16000000",
            "--time-limit", "0",
            "--bugreport",
            "/data/local/tmp/rec.mp4"
        ])

        let remoteCmd = ScreenRecorderService.buildRemoteShellCommand(screenrecordArgs: argsAPI34)
        XCTAssertTrue(remoteCmd.hasPrefix("echo __PID__:$$; exec screenrecord "))
    }

    func testScreenRecordingHelpersAndErrorTranslation() {
        XCTAssertEqual(ScreenRecorderService.parseRemotePID(from: "__PID__:12345"), 12345)
        XCTAssertEqual(ScreenRecorderService.parseRemotePID(from: "  __PID__:99 \n"), 99)
        XCTAssertNil(ScreenRecorderService.parseRemotePID(from: "__PID__:0"))
        XCTAssertNil(ScreenRecorderService.parseRemotePID(from: "random output"))

        let remotePath = ScreenRecorderService.makeRemoteTempPath()
        XCTAssertTrue(remotePath.hasPrefix("/data/local/tmp/adbbar_rec_"))
        XCTAssertTrue(remotePath.hasSuffix(".mp4"))

        let localURL = ScreenRecorderService.makeLocalOutputURL(
            directory: "/tmp/adbbar-recs",
            deviceName: "Xiaomi 14 / Pro:Test"
        )
        XCTAssertEqual(localURL.deletingLastPathComponent().path, "/tmp/adbbar-recs")
        XCTAssertTrue(localURL.lastPathComponent.hasPrefix("ADBRec_"))
        XCTAssertTrue(localURL.lastPathComponent.hasSuffix("_Xiaomi_14_-_Pro-Test.mp4"))

        XCTAssertEqual(ScreenRecordingTask.formatDuration(0), "00:00")
        XCTAssertEqual(ScreenRecordingTask.formatDuration(65.9), "01:05")

        let encoderErr = ScreenRecorderService.translateRecordingError("ERROR: unable to get output buffers", exitCode: 1)
        XCTAssertTrue(encoderErr.contains("编码器"))

        let spaceErr = ScreenRecorderService.translateRecordingError("write failed: No space left on device", exitCode: 1)
        XCTAssertTrue(spaceErr.contains("空间不足"))
    }

    func testAppSettingsBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "customAdbPath": "/opt/homebrew/bin/adb",
          "customScrcpyPath": "",
          "pushDestination": "/sdcard/Custom/",
          "screenshotDirectory": "/tmp/shots",
          "copyScreenshotToClipboard": false,
          "showDeviceCountInMenuBar": false,
          "enableNotifications": true,
          "installOptions": {
            "replaceExisting": true,
            "allowDowngrade": false,
            "grantPermissions": true,
            "allowTestOnly": true,
            "autoLaunchAfterInstall": true
          }
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertEqual(decoded.customAdbPath, "/opt/homebrew/bin/adb")
        XCTAssertEqual(decoded.pushDestination, "/sdcard/Custom/")
        XCTAssertEqual(decoded.screenshotDirectory, "/tmp/shots")
        XCTAssertFalse(decoded.copyScreenshotToClipboard)
        XCTAssertFalse(decoded.showDeviceCountInMenuBar)
        XCTAssertTrue(decoded.installOptions.allowTestOnly)
        XCTAssertTrue(decoded.installOptions.autoLaunchAfterInstall)

        // 新字段应回退到默认值而不导致整体解码失败
        XCTAssertEqual(decoded.recordingDirectory, AppSettings.defaultScreenshotDirectory)
        XCTAssertEqual(decoded.recordingOptions, ScreenRecordingOptions())
    }

    func testExtractPNGDataHandlesMultiDisplayWarningPrefix() {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let warningPrefix = Data("[Warning] Multiple displays were found, but no display id was specified!\n".utf8)

        XCTAssertEqual(ADBService.extractPNGData(from: pngBytes), pngBytes)
        XCTAssertEqual(ADBService.extractPNGData(from: warningPrefix + pngBytes), pngBytes)
        XCTAssertNil(ADBService.extractPNGData(from: Data("screencap: permission denied".utf8)))
    }

    func testGrantPermissionsDeniedErrorDetectionAndTranslation() {
        let raw = """
        Performing Streamed Install
        adb: failed to install /tmp/test.apk:
        java.lang.SecurityException: You need the android.permission.INSTALL_GRANT_RUNTIME_PERMISSIONS permission to use the PackageManager.INSTALL_GRANT_ALL_REQUESTED_PERMISSIONS flag
        """

        XCTAssertTrue(ADBService.isGrantPermissionsDeniedError(raw))
        XCTAssertFalse(ADBService.isGrantPermissionsDeniedError("INSTALL_FAILED_USER_RESTRICTED"))

        let translated = ADBErrorTranslator.translateInstallError(rawOutput: raw, options: InstallOptions())
        XCTAssertTrue(translated.friendlyMessage.contains("-g"))
    }

    func testScrcpyFallbackDetectionVersionParsingAndArguments() {
        XCTAssertTrue(ScreenRecorderService.shouldFallbackToScrcpy(rawOutput: "Segmentation fault", exitCode: 139))
        XCTAssertTrue(ScreenRecorderService.shouldFallbackToScrcpy(rawOutput: "sh: screenrecord: not found", exitCode: 127))
        XCTAssertFalse(ScreenRecorderService.shouldFallbackToScrcpy(rawOutput: "No space left on device", exitCode: 1))

        XCTAssertEqual(
            ScreenRecorderService.parseScrcpyVersion(from: "scrcpy 5.1 <https://github.com/Genymobile/scrcpy>"),
            ScrcpyVersion(major: 5, minor: 1, patch: 0)
        )
        XCTAssertEqual(
            ScreenRecorderService.parseScrcpyVersion(from: "scrcpy 2.4.1"),
            ScrcpyVersion(major: 2, minor: 4, patch: 1)
        )
        XCTAssertNil(ScreenRecorderService.parseScrcpyVersion(from: "unknown output"))
        XCTAssertTrue(ScrcpyVersion(major: 2, minor: 3) < ScrcpyScreenRecordingSession.minimumSupportedVersion)
        XCTAssertFalse(ScrcpyVersion(major: 2, minor: 4) < ScrcpyScreenRecordingSession.minimumSupportedVersion)

        let options = ScreenRecordingOptions(
            bitRate: .high,
            resolutionScale: .percent75,
            timeLimit: .threeMinutes,
            showTaps: true,
            includeBugreportInfo: false
        )
        let args = ScreenRecorderService.buildScrcpyRecordArguments(
            serial: "ABC123",
            options: options,
            deviceResolution: "1080x2400",
            outputPath: "/tmp/out.mp4",
            allowTimeLimit: true
        )
        XCTAssertTrue(args.contains("--no-window"))
        XCTAssertTrue(args.contains("--no-audio"))
        XCTAssertFalse(args.contains("--no-control"))
        XCTAssertTrue(args.contains("--record=/tmp/out.mp4"))
        XCTAssertTrue(args.contains("--max-size=1792"))
        XCTAssertTrue(args.contains("--video-bit-rate=8000000"))
        XCTAssertTrue(args.contains("--time-limit=180"))
        XCTAssertTrue(args.contains("--show-touches"))

        var optionsNoTaps = options
        optionsNoTaps.showTaps = false
        let argsNoTaps = ScreenRecorderService.buildScrcpyRecordArguments(
            serial: "ABC123",
            options: optionsNoTaps,
            deviceResolution: "1080x2400",
            outputPath: "/tmp/out.mp4",
            allowTimeLimit: false
        )
        XCTAssertTrue(argsNoTaps.contains("--no-control"))
        XCTAssertFalse(argsNoTaps.contains("--show-touches"))
        XCTAssertFalse(argsNoTaps.contains(where: { $0.hasPrefix("--time-limit=") }))
    }

    func testScrcpyAvailabilityValidationAndErrorTranslation() {
        let options = ScreenRecordingOptions(timeLimit: .threeMinutes)

        // 未安装 scrcpy
        XCTAssertThrowsError(
            try ScrcpyScreenRecordingSession.validateScrcpyAvailability(
                scrcpyPath: nil,
                versionOutput: nil,
                versionCommandSucceeded: false,
                options: options,
                nativeErrorSummary: "原生录屏崩溃"
            )
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("brew install scrcpy"))
        }

        // 版本过低 (< 2.4)
        XCTAssertThrowsError(
            try ScrcpyScreenRecordingSession.validateScrcpyAvailability(
                scrcpyPath: "/opt/homebrew/bin/scrcpy",
                versionOutput: "scrcpy 2.3.1",
                versionCommandSucceeded: true,
                options: options,
                nativeErrorSummary: "原生录屏崩溃"
            )
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("2.3.1"))
            XCTAssertTrue(error.localizedDescription.contains("brew upgrade scrcpy"))
        }

        // scrcpy 4.0 且带时长限制 -> 跳过 --time-limit
        let v4 = try? ScrcpyScreenRecordingSession.validateScrcpyAvailability(
            scrcpyPath: "/opt/homebrew/bin/scrcpy",
            versionOutput: "scrcpy 4.0",
            versionCommandSucceeded: true,
            options: options,
            nativeErrorSummary: "原生录屏崩溃"
        )
        XCTAssertEqual(v4?.version, ScrcpyVersion(major: 4, minor: 0))
        XCTAssertEqual(v4?.skippedTimeLimitForBuggyVersion, true)

        // scrcpy 5.1 -> 正常允许 --time-limit
        let v5 = try? ScrcpyScreenRecordingSession.validateScrcpyAvailability(
            scrcpyPath: "/opt/homebrew/bin/scrcpy",
            versionOutput: "scrcpy 5.1",
            versionCommandSucceeded: true,
            options: options,
            nativeErrorSummary: "原生录屏崩溃"
        )
        XCTAssertEqual(v5?.version, ScrcpyVersion(major: 5, minor: 1))
        XCTAssertEqual(v5?.skippedTimeLimitForBuggyVersion, false)

        // 退出码 11（macOS SIGSEGV）错误翻译
        let scrcpyCrashMsg = ScrcpyScreenRecordingSession.translateScrcpyError(
            "",
            exitCode: 11,
            version: ScrcpyVersion(major: 4, minor: 0)
        )
        XCTAssertTrue(scrcpyCrashMsg.contains("brew upgrade scrcpy"))

        let nativeCrashMsg = ScreenRecorderService.translateRecordingError("", exitCode: 11)
        XCTAssertTrue(nativeCrashMsg.contains("崩溃"))
    }

    func testStreamLineBufferSplitsAcrossChunksAndFlushesTail() {
        let buffer = StreamLineBuffer()
        XCTAssertEqual(buffer.append(Data("first ".utf8)), [])
        XCTAssertEqual(buffer.append(Data("line\nsecond ".utf8)), ["first line"])
        XCTAssertEqual(buffer.append(Data("line\r\npartial".utf8)), ["second line"])
        XCTAssertEqual(buffer.flushRemaining(), "partial")
        XCTAssertNil(buffer.flushRemaining())
    }

    // MARK: - 测试用最小 AXML 构造器

    private func buildMockAXML(strings: [String], utf8: Bool) -> Data {
        var poolBody = Data()
        var offsets = Data()
        var currentOffset: UInt32 = 0

        for str in strings {
            offsets.appendUInt32LE(currentOffset)
            let startCount = poolBody.count
            if utf8 {
                let utf16Count = UInt8(str.utf16.count)
                let utf8Bytes = Data(str.utf8)
                poolBody.append(utf16Count)
                poolBody.append(UInt8(utf8Bytes.count))
                poolBody.append(utf8Bytes)
                poolBody.append(0x00)
            } else {
                let utf16Data = str.data(using: .utf16LittleEndian) ?? Data()
                let charCount = UInt16(str.utf16.count)
                poolBody.appendUInt16LE(charCount)
                poolBody.append(utf16Data)
                poolBody.appendUInt16LE(0x0000)
            }
            currentOffset += UInt32(poolBody.count - startCount)
        }
        while poolBody.count % 4 != 0 {
            poolBody.append(0x00)
        }

        let spHeaderSize: UInt16 = 28
        let stringsStart = UInt32(spHeaderSize) + UInt32(offsets.count)
        let spChunkSize = stringsStart + UInt32(poolBody.count)

        var spChunk = Data()
        spChunk.appendUInt16LE(0x0001) // RES_STRING_POOL_TYPE
        spChunk.appendUInt16LE(spHeaderSize)
        spChunk.appendUInt32LE(spChunkSize)
        spChunk.appendUInt32LE(UInt32(strings.count))
        spChunk.appendUInt32LE(0) // styleCount
        spChunk.appendUInt32LE(utf8 ? 0x0000_0100 : 0)
        spChunk.appendUInt32LE(stringsStart)
        spChunk.appendUInt32LE(0) // stylesStart
        spChunk.append(offsets)
        spChunk.append(poolBody)

        // StartElement "manifest" with attributes: package="com.adbbar.sample", versionName="2.4.1"
        var elemChunk = Data()
        let elemHeaderSize: UInt16 = 16
        let attrSize: UInt16 = 20
        let attrCount: UInt16 = 2
        let elemTotalSize: UInt32 = 16 + 20 + UInt32(attrCount) * UInt32(attrSize)

        elemChunk.appendUInt16LE(0x0102) // RES_XML_START_ELEMENT_TYPE
        elemChunk.appendUInt16LE(elemHeaderSize)
        elemChunk.appendUInt32LE(elemTotalSize)
        elemChunk.appendUInt32LE(1) // lineNumber
        elemChunk.appendUInt32LE(0xFFFF_FFFF) // comment

        // ResXMLTree_attrExt (20 bytes)
        elemChunk.appendUInt32LE(0xFFFF_FFFF) // ns
        elemChunk.appendUInt32LE(0) // name = "manifest"
        elemChunk.appendUInt16LE(20) // attributeStart
        elemChunk.appendUInt16LE(attrSize)
        elemChunk.appendUInt16LE(attrCount)
        elemChunk.appendUInt16LE(0) // idIndex
        elemChunk.appendUInt16LE(0) // classIndex
        elemChunk.appendUInt16LE(0) // styleIndex

        // Attribute 0: package -> index 1, value -> index 3
        elemChunk.appendUInt32LE(0xFFFF_FFFF)
        elemChunk.appendUInt32LE(1)
        elemChunk.appendUInt32LE(3)
        elemChunk.appendUInt16LE(8)
        elemChunk.append(0)
        elemChunk.append(0x03) // TYPE_STRING
        elemChunk.appendUInt32LE(3)

        // Attribute 1: versionName -> index 2, value -> index 4
        elemChunk.appendUInt32LE(0xFFFF_FFFF)
        elemChunk.appendUInt32LE(2)
        elemChunk.appendUInt32LE(4)
        elemChunk.appendUInt16LE(8)
        elemChunk.append(0)
        elemChunk.append(0x03)
        elemChunk.appendUInt32LE(4)

        var xml = Data()
        let totalXmlSize = UInt32(8 + spChunk.count + elemChunk.count)
        xml.appendUInt16LE(0x0003) // RES_XML_TYPE
        xml.appendUInt16LE(8)
        xml.appendUInt32LE(totalXmlSize)
        xml.append(spChunk)
        xml.append(elemChunk)
        return xml
    }

    // MARK: - 无线 IP 历史

    func testAppendingWirelessIPHistoryDedupesAndMovesLatestToFront() {
        let history = ["192.168.1.10:5555", "192.168.1.20:5555"]
        let updated = AppSettings.appendingWirelessIPHistory(history, address: "192.168.1.10:5555")
        XCTAssertEqual(updated, ["192.168.1.10:5555", "192.168.1.20:5555"])
    }

    func testAppendingWirelessIPHistoryTrimsAndSkipsEmpty() {
        XCTAssertEqual(
            AppSettings.appendingWirelessIPHistory([], address: "  192.168.1.30:5555  "),
            ["192.168.1.30:5555"]
        )
        XCTAssertEqual(AppSettings.appendingWirelessIPHistory(["a"], address: "   "), ["a"])
    }

    func testAppendingWirelessIPHistoryRespectsLimit() {
        var history: [String] = []
        for i in 0..<15 {
            history = AppSettings.appendingWirelessIPHistory(history, address: "192.168.1.\(i):5555", limit: 5)
        }
        XCTAssertEqual(history.count, 5)
        XCTAssertEqual(history.first, "192.168.1.14:5555")
        XCTAssertEqual(history.last, "192.168.1.10:5555")
    }

    func testAppSettingsDecodesLegacyPayloadWithoutWirelessIPHistory() throws {
        let legacyJSON = """
        {"customAdbPath":"","pushDestination":"/sdcard/Download/","enableNotifications":true}
        """
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(settings.wirelessIPHistory.isEmpty)
    }

    func testAppSettingsRoundTripsWirelessIPHistory() throws {
        let settings = AppSettings(wirelessIPHistory: ["192.168.1.5:5555", "10.0.0.2:5555"])
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.wirelessIPHistory, ["192.168.1.5:5555", "10.0.0.2:5555"])
    }

    @MainActor
    func testAppStateRemembersAndClearsWirelessIPHistory() {
        let state = AppState(
            initialSettings: AppSettings(enableNotifications: false),
            resolveInitialBinariesSynchronously: false,
            persistSettings: { _ in }
        )

        state.rememberWirelessIP("192.168.1.7:5555")
        state.rememberWirelessIP("192.168.1.8:5555")
        state.rememberWirelessIP("192.168.1.7:5555")
        XCTAssertEqual(state.wirelessIPHistory, ["192.168.1.7:5555", "192.168.1.8:5555"])

        state.removeWirelessIP("192.168.1.7:5555")
        XCTAssertEqual(state.wirelessIPHistory, ["192.168.1.8:5555"])

        state.clearWirelessIPHistory()
        XCTAssertTrue(state.wirelessIPHistory.isEmpty)
    }

    func testScreenshotPasteboardWritesExactlyOneImage() {
        let pb = NSPasteboard.withUniqueName()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])

        ADBService.writeScreenshotToPasteboard(png, pasteboard: pb)

        XCTAssertEqual(pb.data(forType: .png), png)
        // WHY: AppKit 会为 png 声明 tiff 别名，但只要不写入真实 tiff 数据，
        // 剪贴板里就只有一张图；writeObjects([NSImage]) 会写入真实 tiff 导致显示两张。
        XCTAssertTrue(pb.data(forType: .tiff)?.isEmpty ?? true, "不应写入第二张（tiff）图片")
    }

    func testScreenshotPasteboardReplacesPreviousContent() {
        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("旧内容", forType: .string)

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xFF])
        ADBService.writeScreenshotToPasteboard(png, pasteboard: pb)

        XCTAssertNil(pb.string(forType: .string), "旧的剪贴板内容应被清除")
        XCTAssertEqual(pb.data(forType: .png), png)
    }

    // MARK: - 检查更新

    func testSemanticVersionParsingAndComparison() {
        let v110 = SemanticVersion(parsing: "v1.1.0")
        let v111 = SemanticVersion(parsing: "1.1.1")
        let v120 = SemanticVersion(parsing: "v1.2.0-beta.1")
        let v200 = SemanticVersion(parsing: "2.0")

        XCTAssertEqual(v110?.displayString, "1.1.0")
        XCTAssertEqual(v111?.displayString, "1.1.1")
        XCTAssertEqual(v120?.displayString, "1.2.0")
        XCTAssertEqual(v200?.displayString, "2.0.0")
        XCTAssertNil(SemanticVersion(parsing: "not-a-version"))
        XCTAssertNil(SemanticVersion(parsing: "1.2.3.4"))

        XCTAssertTrue(v110! < v111!)
        XCTAssertTrue(v111! < v120!)
        XCTAssertTrue(v120! < v200!)
    }

    func testParseLatestReleaseMatchesArchDMGAndChecksums() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/JSDXHS/ADBBar/releases/tag/v1.2.0",
          "body": "## 更新说明\\n- 新增检查更新\\n- 修复若干问题",
          "assets": [
            {
              "name": "ADBBar-1.2.0-x86_64.dmg",
              "browser_download_url": "https://example.com/ADBBar-1.2.0-x86_64.dmg"
            },
            {
              "name": "ADBBar-1.2.0-arm64.dmg",
              "browser_download_url": "https://example.com/ADBBar-1.2.0-arm64.dmg"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://example.com/SHA256SUMS.txt"
            }
          ]
        }
        """

        let armRelease = try UpdateService.parseLatestRelease(data: Data(json.utf8), targetArch: "arm64")
        XCTAssertEqual(armRelease.version, SemanticVersion(major: 1, minor: 2, patch: 0))
        XCTAssertEqual(armRelease.dmgFileName, "ADBBar-1.2.0-arm64.dmg")
        XCTAssertEqual(armRelease.dmgURL?.absoluteString, "https://example.com/ADBBar-1.2.0-arm64.dmg")
        XCTAssertEqual(armRelease.checksumsURL?.absoluteString, "https://example.com/SHA256SUMS.txt")
        XCTAssertEqual(armRelease.briefSummary, "- 新增检查更新\n- 修复若干问题")

        let x64Release = try UpdateService.parseLatestRelease(data: Data(json.utf8), targetArch: "x86_64")
        XCTAssertEqual(x64Release.dmgFileName, "ADBBar-1.2.0-x86_64.dmg")
    }

    func testParseSHA256ChecksumAndComputeDigest() throws {
        let expected = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let sums = """
        \(expected.uppercased())  ADBBar-1.2.0-arm64.dmg
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *ADBBar-1.2.0-x86_64.dmg
        """
        XCTAssertEqual(UpdateService.parseSHA256Checksum(from: sums, fileName: "ADBBar-1.2.0-arm64.dmg"), expected)
        XCTAssertEqual(
            UpdateService.parseSHA256Checksum(from: sums, fileName: "ADBBar-1.2.0-x86_64.dmg"),
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        )
        XCTAssertNil(UpdateService.parseSHA256Checksum(from: sums, fileName: "missing.dmg"))

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("adbbar_sha_test_\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try Data("hello".utf8).write(to: tempURL)
        XCTAssertEqual(try UpdateService.computeSHA256(fileURL: tempURL), expected)
    }

    func testParseTagFromRedirectLocation() {
        XCTAssertEqual(
            UpdateService.parseTagFromRedirectLocation("https://github.com/JSDXHS/ADBBar/releases/tag/v1.1.1"),
            "v1.1.1"
        )
        XCTAssertEqual(
            UpdateService.parseTagFromRedirectLocation("https://github.com/JSDXHS/ADBBar/releases/tag/v1.2.0?foo=bar"),
            "v1.2.0"
        )
        XCTAssertNil(UpdateService.parseTagFromRedirectLocation("https://github.com/JSDXHS/ADBBar/releases"))
    }

    func testParseHTTPProxyAndDeviceDetails() {
        XCTAssertEqual(ADBService.parseHTTPProxy(httpProxy: "192.168.31.136:8888", host: nil, port: nil), "192.168.31.136:8888")
        XCTAssertNil(ADBService.parseHTTPProxy(httpProxy: ":0", host: "", port: "0"))
        XCTAssertNil(ADBService.parseHTTPProxy(httpProxy: "null", host: "null", port: "null"))
        XCTAssertEqual(ADBService.parseHTTPProxy(httpProxy: "null", host: "10.0.0.5", port: "9090"), "10.0.0.5:9090")

        let sample = """
        __MFG__
        Xiaomi
        __MOD__
        M2007J17C
        __PRX__
        192.168.31.136:8888
        __PRXH__
        192.168.31.136
        __PRXP__
        8888
        """
        let details = ADBService.parseDeviceDetailsOutput(sample)
        XCTAssertEqual(details.httpProxy, "192.168.31.136:8888")
    }

    func testForegroundPackageNameExtraction() {
        let valid = ADBDevice(serial: "1", state: .device, foregroundActivity: "com.example.shop/com.example.shop.MainActivity")
        XCTAssertEqual(valid.foregroundPackageName, "com.example.shop")

        let emptyHint = ADBDevice(serial: "2", state: .device, foregroundActivity: "未检测到前台 Activity（可能处于锁屏或桌面）")
        XCTAssertNil(emptyHint.foregroundPackageName)
    }

    func testShellQuotingAndDeepLinkParsing() throws {
        XCTAssertEqual(ADBService.shellSingleQuoted("app://open?a=1&b=2"), "'app://open?a=1&b=2'")
        XCTAssertEqual(ADBService.shellSingleQuoted("it's"), "'it'\\''s'")

        let okOutput = """
        Starting: Intent { act=android.intent.action.VIEW dat=myapp://home/... }
        Status: ok
        LaunchState: COLD
        Activity: com.example.app/.HomeActivity
        TotalTime: 245
        WaitTime: 251
        Complete
        """
        let parsed = try ADBService.parseDeepLinkLaunchOutput(okOutput, uri: "myapp://home")
        XCTAssertEqual(parsed.activity, "com.example.app/.HomeActivity")
        XCTAssertEqual(parsed.totalTimeMs, 245)

        let errorOutput = "Error: Activity not started, unable to resolve Intent { act=android.intent.action.VIEW dat=bad://x }"
        XCTAssertThrowsError(try ADBService.parseDeepLinkLaunchOutput(errorOutput, uri: "bad://x"))
    }

    func testParsePackagePaths() {
        let sample = """
        package:/data/app/~~abc==/com.demo-1/base.apk
        package:/data/app/~~abc==/com.demo-1/split_config.arm64_v8a.apk
        """
        XCTAssertEqual(
            ADBService.parsePackagePaths(from: sample),
            [
                "/data/app/~~abc==/com.demo-1/base.apk",
                "/data/app/~~abc==/com.demo-1/split_config.arm64_v8a.apk"
            ]
        )
    }

    func testBuildInputTextShellScript() throws {
        let script = try ADBService.buildInputTextShellScript(text: "hello world", pressEnter: true)
        XCTAssertEqual(script, "input text 'hello%sworld' && input keyevent 66")

        let multiLine = try ADBService.buildInputTextShellScript(text: "user\npass'1", pressEnter: false)
        XCTAssertEqual(multiLine, "input text 'user' && input keyevent 66 && input text 'pass'\\''1'")

        XCTAssertThrowsError(try ADBService.buildInputTextShellScript(text: "你好世界", pressEnter: false))
    }

    func testSelectBestHostIPv4() {
        let interfaces = [
            NetworkInterfaceIPv4(name: "lo0", address: "127.0.0.1"),
            NetworkInterfaceIPv4(name: "utun3", address: "198.18.0.1"),
            NetworkInterfaceIPv4(name: "en0", address: "192.168.31.136"),
            NetworkInterfaceIPv4(name: "en5", address: "10.10.20.8")
        ]
        XCTAssertEqual(
            LocalNetworkService.selectBestHostIPv4(interfaces: interfaces, preferredDeviceIP: "10.10.20.99"),
            "10.10.20.8"
        )
        XCTAssertEqual(
            LocalNetworkService.selectBestHostIPv4(interfaces: interfaces, preferredDeviceIP: "192.168.31.25"),
            "192.168.31.136"
        )
        XCTAssertTrue(LocalNetworkService.isSameSubnet24("192.168.31.25", "192.168.31.136"))
        XCTAssertFalse(LocalNetworkService.isSameSubnet24("192.168.31.25", "10.10.20.8"))
    }

    func testQRCodeScannerRoundTrip() throws {
        let payload = "https://example.com/deeplink?id=123&tab=home"
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            XCTFail("缺少 CIQRCodeGenerator 滤镜")
            return
        }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else {
            XCTFail("生成二维码失败")
            return
        }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            XCTFail("创建 CGImage 失败")
            return
        }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        XCTAssertEqual(QRCodeScannerService.decodeQRCode(from: nsImage), payload)
    }

    func testAppSettingsBackwardCompatibilityAndDeepLinkHistory() throws {
        let legacyJSON = #"{"customAdbPath":"/opt/homebrew/bin/adb","copyScreenshotToClipboard":false}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.customAdbPath, "/opt/homebrew/bin/adb")
        XCTAssertFalse(decoded.copyScreenshotToClipboard)
        XCTAssertEqual(decoded.proxyPort, "8888")
        XCTAssertEqual(decoded.deepLinkHistory, [])
        XCTAssertEqual(decoded.apkExportDirectory, AppSettings.defaultScreenshotDirectory)

        let updated = AppSettings.appendingDeepLinkHistory(["a://1", "b://2"], uri: "  a://1  ", limit: 2)
        XCTAssertEqual(updated, ["a://1", "b://2"])
        let capped = AppSettings.appendingDeepLinkHistory(updated, uri: "c://3", limit: 2)
        XCTAssertEqual(capped, ["c://3", "a://1"])
        XCTAssertFalse(decoded.cleanScreenshotByDefault)
    }

    func testParseResolutionDensityAndNightMode() {
        let resInfo = ADBService.parseResolutionInfo(from: "Physical size: 1080x2400\nOverride size: 720x1600")
        XCTAssertEqual(resInfo.physical, "1080x2400")
        XCTAssertEqual(resInfo.override, "720x1600")
        XCTAssertEqual(resInfo.effective, "720x1600")

        let densityInfo = ADBService.parseDensityInfo(from: "Physical density: 440\nOverride density: 480")
        XCTAssertEqual(densityInfo.physical, 440)
        XCTAssertEqual(densityInfo.override, 480)

        XCTAssertEqual(ADBService.parseNightMode(from: "Night mode: yes"), .yes)
        XCTAssertEqual(ADBService.parseNightMode(from: "Night mode: no"), .no)
        XCTAssertEqual(ADBService.parseNightMode(from: "Night mode: auto"), .auto)
        XCTAssertEqual(ADBService.parseNightMode(from: "Night mode: custom_schedule"), .auto)
        XCTAssertNil(ADBService.parseNightMode(from: "unknown output"))

        let detailsSample = """
        __WMS__
        Physical size: 1080x2400
        Override size: 1080x1920
        __WMD__
        Physical density: 440
        Override density: 480
        __UIM__
        Night mode: yes
        """
        let details = ADBService.parseDeviceDetailsOutput(detailsSample)
        XCTAssertEqual(details.resolution, "1080x1920")
        XCTAssertEqual(details.physicalResolution, "1080x2400")
        XCTAssertEqual(details.overrideResolution, "1080x1920")
        XCTAssertEqual(details.physicalDensity, 440)
        XCTAssertEqual(details.overrideDensity, 480)
        XCTAssertEqual(details.nightMode, .yes)
    }

    func testDisplayMetricsMathAndOverrideSummary() {
        XCTAssertEqual(DisplayMetricsMath.computeSmallestWidthDp(width: 1080, height: 2400, densityDpi: 440), 392)
        XCTAssertEqual(DisplayMetricsMath.computeTargetDensityDpi(width: 1080, height: 2400, smallestWidthDp: 360), 480)
        XCTAssertEqual(DisplayMetricsMath.computeTargetDensityDpi(width: 1080, height: 2400, smallestWidthDp: 240), 640)
        XCTAssertNil(DisplayMetricsMath.computeTargetDensityDpi(width: 1080, height: 2400, smallestWidthDp: 100))

        let dev = ADBDevice(
            serial: "1",
            state: .device,
            resolution: "1080x1920",
            physicalResolution: "1080x2400",
            overrideResolution: "1080x1920",
            physicalDensity: 440,
            overrideDensity: 480
        )
        XCTAssertTrue(dev.hasDisplayOverride)
        XCTAssertEqual(dev.smallestWidthDp, 360)
        XCTAssertEqual(dev.displayOverrideSummary, "1080×1920 · 360dp (480dpi)")

        let clean = ADBDevice(serial: "2", state: .device, resolution: "1080x2400", physicalResolution: "1080x2400", physicalDensity: 440)
        XCTAssertFalse(clean.hasDisplayOverride)
        XCTAssertNil(clean.displayOverrideSummary)
    }

    func testUnlockPasscodeStoreEncryptionPermissionsAndIsolation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("adbbar_passcode_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = UnlockPasscodeStore(directoryURL: tempDir)
        let secretA = "246810"
        let secretB = "ab'cd 99"

        try store.setPasscode(secretA, for: "serial-a")
        try store.setPasscode(secretB, for: "serial-b")

        // 1. 新实例可正确解密还原，且按设备独立隔离
        let reloaded = UnlockPasscodeStore(directoryURL: tempDir)
        XCTAssertEqual(reloaded.passcode(for: "serial-a"), secretA)
        XCTAssertEqual(reloaded.passcode(for: "serial-b"), secretB)
        XCTAssertNil(reloaded.passcode(for: "serial-c"))
        XCTAssertEqual(reloaded.configuredSerials(), Set(["serial-a", "serial-b"]))

        // 2. 磁盘密文文件不得包含明文密码
        let encURL = tempDir.appendingPathComponent("unlock_passcodes.enc")
        let keyURL = tempDir.appendingPathComponent("unlock.key")
        let encData = try Data(contentsOf: encURL)
        XCTAssertNil(encData.range(of: Data(secretA.utf8)))
        XCTAssertNil(encData.range(of: Data(secretB.utf8)))

        // 3. 密钥和密文文件权限必须为 0600
        let encMode = (try FileManager.default.attributesOfItem(atPath: encURL.path)[.posixPermissions] as? NSNumber)?.intValue
        let keyMode = (try FileManager.default.attributesOfItem(atPath: keyURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(encMode, 0o600)
        XCTAssertEqual(keyMode, 0o600)

        // 4. 校验拒绝空密码和非 ASCII 字符
        XCTAssertThrowsError(try store.setPasscode("", for: "serial-a"))
        XCTAssertThrowsError(try store.setPasscode("密码123", for: "serial-a"))
        XCTAssertThrowsError(try store.setPasscode("1234\n", for: "serial-a"))

        // 5. 移除单台与清空全部（同步清理 unlock.key）
        try reloaded.removePasscode(for: "serial-a")
        XCTAssertNil(reloaded.passcode(for: "serial-a"))
        XCTAssertEqual(reloaded.passcode(for: "serial-b"), secretB)
        try reloaded.removeAllPasscodes()
        XCTAssertTrue(reloaded.configuredSerials().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: encURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: keyURL.path))

        // 6. 密钥损坏后重新写入应自动重建密钥自愈
        try Data("corrupted".utf8).write(to: keyURL)
        try reloaded.setPasscode("998877", for: "serial-z")
        XCTAssertEqual(UnlockPasscodeStore(directoryURL: tempDir).passcode(for: "serial-z"), "998877")
    }

    func testBuildWakeAndUnlockScript() throws {
        let plain = try ADBService.buildWakeAndUnlockScript(passcode: nil)
        XCTAssertTrue(plain.contains("input keyevent 224"))
        XCTAssertFalse(plain.contains("input text"))

        let withPass = try ADBService.buildWakeAndUnlockScript(passcode: "p's 12")
        XCTAssertTrue(withPass.contains("input keyevent 224"))
        XCTAssertTrue(withPass.contains("wm dismiss-keyguard"))
        XCTAssertTrue(withPass.contains("input text 'p'\\''s%s12' && sleep 0.15 && input keyevent 66"))

        // 多行锁屏输出下，必须先匹配 =true 再匹配 =false，防止误跳过密码输入
        let trueRange = try XCTUnwrap(withPass.range(of: "*showing=true*"))
        let falseRange = try XCTUnwrap(withPass.range(of: "*showing=false*"))
        XCTAssertTrue(trueRange.lowerBound < falseRange.lowerBound)

        XCTAssertThrowsError(try ADBService.buildWakeAndUnlockScript(passcode: "中文密码")) { error in
            XCTAssertFalse(error.localizedDescription.contains("中文密码"))
        }
    }

    func testSetHTTPProxyRejectsPortOrWhitespaceInHost() async {
        do {
            _ = try await ADBService.setHTTPProxy(adbPath: "/usr/bin/true", serial: "dev-1", host: "192.168.1.1:8888", port: 8888)
            XCTFail("预期拒绝包含冒号的 host")
        } catch {}

        do {
            _ = try await ADBService.setHTTPProxy(adbPath: "/usr/bin/true", serial: "dev-1", host: "192.168.1.1 8888", port: 8888)
            XCTFail("预期拒绝包含空格的 host")
        } catch {}
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
