import Foundation
import Testing
@testable import AutomationTool
@testable import PlayerAutomationProtocol

@Test func bothExportedCommandsSurviveMovingTheBundle() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let oldBundle = root.appendingPathComponent("kmgccc_player.app")
    let bin = root.appendingPathComponent("com.kains.miuz/Automation/bin")
    try manager.createDirectory(at: oldBundle, withIntermediateDirectories: true)
    try manager.createDirectory(at: bin, withIntermediateDirectories: true)
    let packaged = oldBundle.appendingPathComponent("player-automation")
    let oldCommand = bin.appendingPathComponent("player-automation")
    let newCommand = bin.appendingPathComponent("miuz-automation")
    let script = Data("#!/bin/sh\nexit 0\n".utf8)
    try script.write(to: packaged)
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: packaged.path)
    try manager.createSymbolicLink(at: oldCommand, withDestinationURL: packaged)

    try AutomationSkillInstaller.syncExecutableExport(executableURL: packaged, in: bin)
    try manager.moveItem(at: oldBundle, to: root.appendingPathComponent("miuz.app"))

    #expect(try Data(contentsOf: oldCommand) == script)
    #expect(try Data(contentsOf: newCommand) == script)
    #expect(manager.isExecutableFile(atPath: oldCommand.path))
    #expect(manager.isExecutableFile(atPath: newCommand.path))
}

@Test func automationLaunchKeepsLegacyOverrideAndTestNamespace() {
    let support = URL(fileURLWithPath: "/tmp/application-support", isDirectory: true)
    let cli = support.appendingPathComponent("com.kains.miuz.test/Automation/bin/miuz-automation")
    let identifier = AutomationSkillInstaller.exportedBundleIdentifier(executableURL: cli, supportRoot: support)
    #expect(identifier == "com.kains.miuz.test")
    #expect(AutomationAppLauncher.arguments(for: nil, bundleIdentifier: identifier ?? "") == ["-b", "com.kains.miuz.test"])
    #expect(AutomationAppLauncher.arguments(for: "kmgccc_player", bundleIdentifier: "com.kains.miuz") == ["-b", "com.kains.miuz"])
    #expect(AutomationAppLauncher.arguments(for: "Other App", bundleIdentifier: "com.kains.miuz") == ["-a", "Other App"])
}
