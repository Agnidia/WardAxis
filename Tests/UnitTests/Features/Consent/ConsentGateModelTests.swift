//
//  ConsentGateModelTests.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

/// Trust boundary: the gate is the one place that decides whether a protection may be turned on.
/// These tests pin that the guarded action runs only with recorded consent: never after a decline,
/// never after a failed save, and never from a stale answer.
/// A consent double whose grant and check wait until the test releases them, to race the gate against them.
private actor HeldConsent: ConsentServiceProtocol {
    private(set) var grantAttempts = 0
    private(set) var checks = 0
    private(set) var grants: [ConsentComponent] = []
    private var stored: Set<ConsentComponent>
    private var holdsGrant = false
    private var holdsCheck = false
    private var releaseGrant: CheckedContinuation<Void, Never>?
    private var releaseCheck: CheckedContinuation<Bool, Never>?
    
    init(granted: Set<ConsentComponent> = []) {
        stored = granted
    }
    
    func holdNextGrant() {
        holdsGrant = true
    }
    
    func holdNextCheck() {
        holdsCheck = true
    }
    
    func finishGrant() {
        releaseGrant?.resume()
        releaseGrant = nil
    }
    
    /// Answers the held check with `answer`, whatever the store holds by then.
    func finishCheck(answer: Bool) {
        releaseCheck?.resume(returning: answer)
        releaseCheck = nil
    }
    
    func hasConsent(for component: ConsentComponent) async -> Bool {
        checks += 1
        if holdsCheck {
            holdsCheck = false
            return await withCheckedContinuation { releaseCheck = $0 }
        }
        return stored.contains(component)
    }
    
    func granted() async -> Set<ConsentComponent> {
        stored
    }
    
    func grant(_ component: ConsentComponent) async throws(ConsentError) {
        grantAttempts += 1
        if holdsGrant {
            holdsGrant = false
            await withCheckedContinuation { releaseGrant = $0 }
        }
        grants.append(component)
        stored.insert(component)
    }
    
    func withdraw(_ component: ConsentComponent) async throws(ConsentError) {
        stored.remove(component)
    }
    
    func changes() async -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
}

@Suite("ConsentGateModel")
@MainActor
struct ConsentGateModelTests {
    private static let component = ConsentComponent.networkFilter
    
    /// Counts how often the guarded action ran.
    private final class Runs {
        private(set) var count = 0
        
        func record() {
            count += 1
        }
    }
    
    private func makeModel(granted: Set<ConsentComponent> = [], error: ConsentError? = nil) -> (ConsentGateModel, MockConsentService) {
        let service = MockConsentService(granted: granted, error: error)
        return (ConsentGateModel(component: Self.component, consent: service), service)
    }
    
    // MARK: - Initial state
    
    @Test
    func `Nothing is asked, shown or recorded at construction`() {
        let (model, service) = makeModel()
        
        #expect(model.component == Self.component)
        #expect(!model.isPresented)
        #expect(model.hasConsent == nil)
        #expect(!model.recordFailed)
        #expect(!model.isRecording)
        #expect(service.events.isEmpty)
    }
    
    @Test
    func `Setting the sheet flag to true shows nothing`() {
        let (model, _) = makeModel()
        
        model.isPresented = true
        
        #expect(!model.isPresented)
    }
    
    // MARK: - Perform
    
    @Test
    func `Perform with consent runs the action once and shows nothing`() async {
        let (model, service) = makeModel(granted: [Self.component])
        let runs = Runs()
        
        await model.perform { runs.record() }
        
        #expect(runs.count == 1)
        #expect(!model.isPresented)
        #expect(model.hasConsent == true)
        #expect(service.events.isEmpty)
    }
    
    @Test
    func `Perform without consent shows the sheet and does not run the action`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        
        await model.perform { runs.record() }
        
        #expect(runs.count == 0)
        #expect(model.isPresented)
        #expect(model.hasConsent == false)
        #expect(service.events.isEmpty)
    }
    
    @Test
    func `Consent for another component does not open the gate`() async {
        let (model, _) = makeModel(granted: [.dnsProxy, .urlFilter, .packetTunnel])
        let runs = Runs()
        
        await model.perform { runs.record() }
        
        #expect(runs.count == 0)
        #expect(model.isPresented)
    }
    
    @Test
    func `Perform asks the store each time, so a withdrawal takes effect`() async throws {
        let (model, service) = makeModel(granted: [Self.component])
        let runs = Runs()
        await model.perform { runs.record() }
        #expect(runs.count == 1)
        
        try await service.withdraw(Self.component)
        await model.perform { runs.record() }
        
        #expect(runs.count == 1)
        #expect(model.isPresented)
        #expect(model.hasConsent == false)
    }
    
    // MARK: - Accept
    
    @Test
    func `Accept records the consent, runs the pending action once and closes the sheet`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        await model.perform { runs.record() }
        
        await model.accept()
        
        #expect(service.events == [.grant(Self.component)])
        #expect(service.current == [Self.component])
        #expect(runs.count == 1)
        #expect(!model.isPresented)
        #expect(model.hasConsent == true)
        #expect(!model.recordFailed)
        #expect(!model.isRecording)
    }
    
    @Test
    func `A second accept after the first does nothing`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        await model.perform { runs.record() }
        await model.accept()
        
        await model.accept()
        
        #expect(runs.count == 1)
        #expect(service.events == [.grant(Self.component)])
    }
    
    @Test
    func `Accept without a shown sheet records nothing`() async {
        let (model, service) = makeModel()
        
        await model.accept()
        
        #expect(service.events.isEmpty)
        #expect(service.current.isEmpty)
        #expect(model.hasConsent == nil)
    }
    
    // MARK: - Decline
    
    @Test
    func `Decline runs nothing, records nothing and closes the sheet`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        await model.perform { runs.record() }
        
        model.decline()
        
        #expect(runs.count == 0)
        #expect(!model.isPresented)
        #expect(service.events.isEmpty)
    }
    
    @Test
    func `A later accept after a decline does nothing`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        await model.perform { runs.record() }
        model.decline()
        
        await model.accept()
        
        #expect(runs.count == 0)
        #expect(service.events.isEmpty)
        #expect(service.current.isEmpty)
    }
    
    @Test
    func `Dismissing the sheet is a decline`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        await model.perform { runs.record() }
        
        model.isPresented = false
        await model.accept()
        
        #expect(!model.isPresented)
        #expect(runs.count == 0)
        #expect(service.events.isEmpty)
    }
    
    @Test
    func `A decline drops the old action, so the next accept runs only the new one`() async {
        let (model, _) = makeModel()
        let old = Runs()
        let new = Runs()
        await model.perform { old.record() }
        model.decline()
        
        await model.perform { new.record() }
        await model.accept()
        
        #expect(old.count == 0)
        #expect(new.count == 1)
    }
    
    // MARK: - Failed save
    
    @Test
    func `A failed save runs nothing, flags the failure and keeps the sheet open`() async {
        let (model, service) = makeModel(error: .writeFailed)
        let runs = Runs()
        await model.perform { runs.record() }
        
        await model.accept()
        
        #expect(runs.count == 0)
        #expect(model.recordFailed)
        #expect(model.isPresented)
        #expect(model.hasConsent == false)
        #expect(!model.isRecording)
        #expect(service.current.isEmpty)
    }
    
    @Test
    func `An unavailable store fails the same way`() async {
        let (model, _) = makeModel(error: .storageUnavailable)
        let runs = Runs()
        await model.perform { runs.record() }
        
        await model.accept()
        
        #expect(runs.count == 0)
        #expect(model.recordFailed)
        #expect(model.isPresented)
    }
    
    @Test
    func `A retry after a failed save runs the action once`() async {
        let (model, service) = makeModel(error: .writeFailed)
        let runs = Runs()
        await model.perform { runs.record() }
        await model.accept()
        service.error = nil
        
        await model.accept()
        
        #expect(runs.count == 1)
        #expect(!model.recordFailed)
        #expect(!model.isPresented)
        #expect(model.hasConsent == true)
    }
    
    @Test
    func `A decline after a failed save clears the failure and runs nothing`() async {
        let (model, _) = makeModel(error: .writeFailed)
        let runs = Runs()
        await model.perform { runs.record() }
        await model.accept()
        
        model.decline()
        
        #expect(!model.recordFailed)
        #expect(!model.isPresented)
        #expect(runs.count == 0)
    }
    
    @Test
    func `Showing the sheet again clears an earlier failure`() async {
        let (model, _) = makeModel(error: .writeFailed)
        await model.perform {}
        await model.accept()
        #expect(model.recordFailed)
        
        model.review()
        
        #expect(!model.recordFailed)
        #expect(model.isPresented)
    }
    
    // MARK: - Review
    
    @Test
    func `Review shows the sheet and accept only records the consent`() async {
        let (model, service) = makeModel()
        
        model.review()
        #expect(model.isPresented)
        await model.accept()
        
        #expect(service.events == [.grant(Self.component)])
        #expect(!model.isPresented)
        #expect(model.hasConsent == true)
    }
    
    @Test
    func `Review drops a pending action, so accept does not run it`() async {
        let (model, service) = makeModel()
        let runs = Runs()
        await model.perform { runs.record() }
        
        model.review()
        await model.accept()
        
        #expect(runs.count == 0)
        #expect(service.events == [.grant(Self.component)])
    }
    
    // MARK: - Refresh
    
    @Test
    func `Refresh reports consent that exists`() async {
        let (model, _) = makeModel(granted: [Self.component])
        
        await model.refresh()
        
        #expect(model.hasConsent == true)
        #expect(!model.isPresented)
    }
    
    @Test
    func `Refresh reports consent that is missing and shows nothing`() async {
        let (model, _) = makeModel()
        
        await model.refresh()
        
        #expect(model.hasConsent == false)
        #expect(!model.isPresented)
    }
    
    // MARK: - Races
    
    @Test(.timeLimit(.minutes(1)))
    func `Two accepts while a save is in flight record once and run the action once`() async {
        let service = HeldConsent()
        let model = ConsentGateModel(component: Self.component, consent: service)
        let runs = Runs()
        await model.perform { runs.record() }
        await service.holdNextGrant()
        
        let first = Task { await model.accept() }
        while await service.grantAttempts == 0 {
            await Task.yield()
        }
        await model.accept()
        await service.finishGrant()
        await first.value
        
        #expect(await service.grants == [Self.component])
        #expect(runs.count == 1)
        #expect(!model.isPresented)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `Not Now during a save is ignored, and the action runs once after the save`() async {
        let service = HeldConsent()
        let model = ConsentGateModel(component: Self.component, consent: service)
        let runs = Runs()
        await model.perform { runs.record() }
        await service.holdNextGrant()
        
        let first = Task { await model.accept() }
        while await service.grantAttempts == 0 {
            await Task.yield()
        }
        model.decline()
        #expect(model.isPresented)
        #expect(model.isRecording)
        #expect(runs.count == 0)
        
        await service.finishGrant()
        await first.value
        
        // Allow wins once saving started: the action runs after the record, and the sheet closes.
        #expect(runs.count == 1)
        #expect(!model.isPresented)
        #expect(!model.isRecording)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A perform that read consent before a withdrawal runs once, and the next perform asks again`() async throws {
        let service = HeldConsent(granted: [Self.component])
        let model = ConsentGateModel(component: Self.component, consent: service)
        let runs = Runs()
        await service.holdNextCheck()
        
        let performing = Task { await model.perform { runs.record() } }
        while await service.checks == 0 {
            await Task.yield()
        }
        try await service.withdraw(Self.component)
        await service.finishCheck(answer: true)
        await performing.value
        #expect(runs.count == 1)
        
        await model.perform { runs.record() }
        
        #expect(runs.count == 1)
        #expect(model.isPresented)
    }
    
    // MARK: - Review state
    
    @Test
    func `A protection that is on without recorded consent needs review, one that is off does not`() async {
        let (model, _) = makeModel()
        await model.refresh()
        
        #expect(model.needsReview(whileOn: true))
        #expect(!model.needsReview(whileOn: false))
        
        let (granted, _) = makeModel(granted: [Self.component])
        await granted.refresh()
        #expect(!granted.needsReview(whileOn: true))
    }
    
    @Test
    func `Refresh follows a withdrawal`() async throws {
        let (model, service) = makeModel(granted: [Self.component])
        await model.refresh()
        #expect(model.hasConsent == true)
        
        try await service.withdraw(Self.component)
        await model.refresh()
        
        #expect(model.hasConsent == false)
    }
}
