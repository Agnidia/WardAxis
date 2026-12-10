//
//  AppCoordinatorTests.swift
//
//  Created on 15.10.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
@testable import WardAxis

@Suite("AppCoordinator tabs and paths")
@MainActor
struct AppCoordinatorTests {
    /// The scheme every link literal below uses.
    private static let scheme = "wardaxis"
    
    private static let logs = Route.logs
    
    @Test
    func `push lands on the selected tab's stack by default`() {
        let coordinator = AppCoordinator()
        coordinator.push(.help)
        #expect(coordinator.navigationPath.count == 1)
        
        coordinator.switchTab(to: .settings)
        coordinator.push(.help)
        #expect(coordinator.settingsNavigationPath.count == 1)
        #expect(coordinator.navigationPath.count == 1)
    }
    
    @Test
    func `push in .settings lands on the settings stack whatever tab is selected`() {
        let coordinator = AppCoordinator()
        
        coordinator.push(Self.logs, in: .settings)
        
        #expect(coordinator.settingsNavigationPath.count == 1)
        #expect(coordinator.navigationPath.isEmpty)
    }
    
    @Test
    func `The Decisions tab sits after Home and keeps its own stack`() {
        #expect(AppCoordinator.Tab.allCases.prefix(2) == [.home, .decisions])
        let coordinator = AppCoordinator()
        coordinator.switchTab(to: .decisions)
        coordinator.push(.help)
        #expect(coordinator.decisionsNavigationPath.count == 1)
        #expect(coordinator.navigationPath.isEmpty)
        coordinator.reset()
        #expect(coordinator.decisionsNavigationPath.isEmpty)
    }
    
    @Test
    func `The Network Filter tab sits after Decisions and keeps its own stack`() {
        #expect(AppCoordinator.Tab.allCases.prefix(3) == [.home, .decisions, .networkFilter])
        let coordinator = AppCoordinator()
        coordinator.push(.help, in: .networkFilter)
        #expect(coordinator.networkFilterNavigationPath.count == 1)
        #expect(coordinator.navigationPath.isEmpty)
        coordinator.reset()
        #expect(coordinator.networkFilterNavigationPath.isEmpty)
    }
    
    @Test
    func `The URL Filter tab follows DNS Protection and keeps its own stack`() {
        #expect(AppCoordinator.Tab.allCases.prefix(5) == [.home, .decisions, .networkFilter, .dnsProxy, .urlFilter])
        let coordinator = AppCoordinator()
        coordinator.push(.help, in: .urlFilter)
        #expect(coordinator.urlFilterNavigationPath.count == 1)
        #expect(coordinator.navigationPath.isEmpty)
        #expect(coordinator.dnsProxyNavigationPath.isEmpty)
        coordinator.reset()
        #expect(coordinator.urlFilterNavigationPath.isEmpty)
    }
    
    @Test
    func `The URL Filter tab is selectable on macOS and iOS, not on tvOS`() {
        let coordinator = AppCoordinator()
        
        coordinator.switchTab(to: .urlFilter)

#if os(macOS) || os(iOS)
        #expect(AppCoordinator.Tab.urlFilter.isAvailable)
        #expect(coordinator.selectedTab == .urlFilter)
#else
        #expect(!AppCoordinator.Tab.urlFilter.isAvailable)
        #expect(coordinator.selectedTab == .home)
#endif
    }
    
    @Test
    func `The Packet Tunnel tab follows URL Filter, comes before Settings and keeps its own stack`() {
        let tabs = AppCoordinator.Tab.allCases
        #expect(tabs.suffix(2) == [.packetTunnel, .settings])
        #expect(tabs.firstIndex(of: .packetTunnel) == tabs.firstIndex(of: .urlFilter).map { $0 + 1 })
        let coordinator = AppCoordinator()
        coordinator.push(.help, in: .packetTunnel)
        #expect(coordinator.packetTunnelNavigationPath.count == 1)
        #expect(coordinator.navigationPath.isEmpty)
        #expect(coordinator.urlFilterNavigationPath.isEmpty)
        #expect(coordinator.settingsNavigationPath.isEmpty)
        coordinator.reset()
        #expect(coordinator.packetTunnelNavigationPath.isEmpty)
    }
    
    @Test
    func `The Packet Tunnel tab is selectable on iOS and tvOS, not on macOS`() {
        let coordinator = AppCoordinator()
        
        coordinator.switchTab(to: .packetTunnel)

#if os(iOS) || os(tvOS)
        #expect(AppCoordinator.Tab.packetTunnel.isAvailable)
        #expect(coordinator.selectedTab == .packetTunnel)
#else
        #expect(!AppCoordinator.Tab.packetTunnel.isAvailable)
        #expect(coordinator.selectedTab == .home)
        #expect(coordinator.blockedTabSwitch == nil)
#endif
    }
    
    @Test
    func `Exactly one DNS protection tab shows on each platform`() {
        let shown = AppCoordinator.Tab.allCases.filter { $0 == .dnsProxy || $0 == .packetTunnel }.filter(\.isAvailable)

#if os(macOS)
        #expect(shown == [.dnsProxy])
#else
        #expect(shown == [.packetTunnel])
#endif
    }
    
    @Test
    func `The Network Filter tab is selectable only where system extensions exist`() {
        let coordinator = AppCoordinator()
        
        coordinator.switchTab(to: .networkFilter)

#if os(macOS)
        #expect(AppCoordinator.Tab.networkFilter.isAvailable)
        #expect(coordinator.selectedTab == .networkFilter)
#else
        #expect(!AppCoordinator.Tab.networkFilter.isAvailable)
        #expect(coordinator.selectedTab == .home)
        #expect(coordinator.blockedTabSwitch == nil)
#endif
    }
    
    @Test
    func `pop and popToRoot act on the named tab`() {
        let coordinator = AppCoordinator()
        coordinator.push(.help, in: .home)
        coordinator.push(Self.logs, in: .settings)
        coordinator.push(.help, in: .settings)
        
        coordinator.pop(in: .settings)
        #expect(coordinator.settingsNavigationPath.count == 1)
        coordinator.popToRoot(in: .settings)
        #expect(coordinator.settingsNavigationPath.isEmpty)
        #expect(coordinator.navigationPath.count == 1)
    }
    
    @Test
    func `AC-6: a dirty tab holds a tab switch until it confirms`() {
        let coordinator = AppCoordinator()
        coordinator.switchTab(to: .settings)
        coordinator.setUnsavedChanges(true, in: .settings)
        
        coordinator.switchTab(to: .home)
        
        #expect(coordinator.selectedTab == .settings)
        #expect(coordinator.blockedTabSwitch == .home)
        
        coordinator.completeBlockedTabSwitch()
        #expect(coordinator.selectedTab == .home)
        #expect(coordinator.blockedTabSwitch == nil)
        #expect(coordinator.tabsWithUnsavedChanges.isEmpty)
    }
    
    @Test
    func `AC-6: Keep editing cancels the held switch`() {
        let coordinator = AppCoordinator()
        coordinator.switchTab(to: .settings)
        coordinator.setUnsavedChanges(true, in: .settings)
        coordinator.switchTab(to: .home)
        
        coordinator.cancelBlockedTabSwitch()
        
        #expect(coordinator.selectedTab == .settings)
        #expect(coordinator.blockedTabSwitch == nil)
    }
    
    @Test
    func `A clean tab switches at once; a deep link to the same tab is no switch`() {
        let coordinator = AppCoordinator()
        coordinator.setUnsavedChanges(true, in: .settings)
        
        coordinator.switchTab(to: .settings)
        #expect(coordinator.selectedTab == .settings)
        
        coordinator.setUnsavedChanges(false, in: .settings)
        coordinator.switchTab(to: .home)
        #expect(coordinator.selectedTab == .home)
    }
    
    @Test
    func `reset clears both paths and the guard`() {
        let coordinator = AppCoordinator()
        coordinator.switchTab(to: .settings)
        coordinator.push(Self.logs, in: .settings)
        coordinator.setUnsavedChanges(true, in: .settings)
        coordinator.switchTab(to: .home)
        
        coordinator.reset()
        
        #expect(coordinator.settingsNavigationPath.isEmpty)
        #expect(coordinator.tabsWithUnsavedChanges.isEmpty)
        #expect(coordinator.blockedTabSwitch == nil)
        #expect(coordinator.selectedTab == .home)
    }
    
    @Test
    func `Route.settings is presented as a sheet`() {
        let coordinator = AppCoordinator()
        
        coordinator.navigate(to: .settings)
        
        #expect(coordinator.presentedSheet == .settings)
    }
    
    @Test
    func `The settings deep link opens the Settings sheet and keeps the selected tab`() throws {
        let coordinator = AppCoordinator()
        
        #expect(try coordinator.handleDeepLink(#require(URL(string: "wardaxis://settings"))))
        #expect(coordinator.presentedSheet == .settings)
        #expect(coordinator.selectedTab == .home)
    }
    
    @Test(arguments: ["wardaxis://profile", "wardaxis://permissions", "wardaxis://", "wardaxis://evil.example"])
    func `A deep link to an unknown host changes nothing`(link: String) throws {
        let coordinator = AppCoordinator()
        
        #expect(try !coordinator.handleDeepLink(#require(URL(string: link))))
        #expect(coordinator.selectedTab == .home)
        #expect(coordinator.presentedSheet == nil)
    }
    
    @Test(arguments: ["https://settings", "other://settings", "wardaxis://user@settings", "wardaxis://settings:42", "wardaxis://settings/path", "wardaxis://settings?token=secret", "wardaxis://settings#fragment"])
    func `A link outside the registered grammar changes no navigation state`(link: String) throws {
        let coordinator = AppCoordinator(deepLinkScheme: Self.scheme)
        #expect(try !coordinator.handleDeepLink(#require(URL(string: link))))
        #expect(coordinator.navigationPath.isEmpty)
        #expect(coordinator.presentedSheet == nil)
    }
    
    @Test
    func `A settings link received during splash survives the phase transition`() throws {
        let coordinator = AppCoordinator(deepLinkScheme: Self.scheme)
        #expect(try coordinator.handleDeepLink(#require(URL(string: "wardaxis://settings"))))
        coordinator.completeSplash()
        #expect(coordinator.presentedSheet == .settings)
    }
    
    @Test
    func `Missing scheme and oversize links fail closed`() throws {
        let coordinator = AppCoordinator(deepLinkScheme: nil)
        #expect(try !coordinator.handleDeepLink(#require(URL(string: "wardaxis://settings"))))
        let configured = AppCoordinator(deepLinkScheme: Self.scheme)
        #expect(try !configured.handleDeepLink(#require(URL(string: "wardaxis://settings/" + String(repeating: "x", count: AppCoordinator.maximumDeepLinkLength)))))
    }
    
    @Test
    func `Repeated external help links keep one destination in the navigation stack`() throws {
        let coordinator = AppCoordinator(deepLinkScheme: Self.scheme)
        let link = try #require(URL(string: "wardaxis://help"))
        for _ in 0..<100 {
            #expect(coordinator.handleDeepLink(link))
        }
        #expect(coordinator.navigationPath.count == 1)
    }
}

#if DEBUG
@Suite("Initial tab launch argument")
struct InitialTabLaunchArgumentTests {
    private static let name = InitialTabLaunchArgument.name
    
    @Test
    func `The value after the argument names the tab`() {
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, "settings"]) == .settings)
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", DemoFilterPolicy.launchArgument, Self.name, "decisions"]) == .decisions)
    }
    
    @Test
    func `Without the argument the app keeps its usual tab`() {
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis"]) == nil)
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name + "X", "settings"]) == nil)
    }
    
    @Test
    func `A missing, unknown or differently cased value is ignored`() {
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name]) == nil)
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, "admin"]) == nil)
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, "Settings"]) == nil)
        #expect(InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, String(repeating: "x", count: 10_000)]) == nil)
    }
    
    @Test
    func `A tab this platform does not show is ignored`() {
        let dnsProxy = InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, "dnsProxy"])
#if os(macOS)
        #expect(dnsProxy == .dnsProxy)
#else
        #expect(dnsProxy == nil)
#endif
    }
    
    @Test
    func `The Packet Tunnel tab opens from the launch argument on iOS and tvOS`() {
        let packetTunnel = InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, "packetTunnel"])
#if os(iOS) || os(tvOS)
        #expect(packetTunnel == .packetTunnel)
#else
        #expect(packetTunnel == nil)
#endif
    }
    
    @Test
    func `The URL Filter tab opens from the launch argument where it exists`() {
        let urlFilter = InitialTabLaunchArgument.tab(arguments: ["WardAxis", Self.name, "urlFilter"])
#if os(macOS) || os(iOS)
        #expect(urlFilter == .urlFilter)
#else
        #expect(urlFilter == nil)
#endif
    }
}
#endif
