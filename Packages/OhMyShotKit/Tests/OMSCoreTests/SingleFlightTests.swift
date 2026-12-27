import Foundation
import Testing
@testable import OMSCore

/// A capture is saved once however many ways ask for it at the same time.
@MainActor
struct SingleFlightTests {
    @Test func aSecondRequestWhileTheWorkGoesWaitsForItAndHasItsAnswer() async throws {
        let flight = SingleFlight<String, Int>()
        let gate = TestGate()
        defer { gate.open() }
        let first = Task { await flight.run("card") { await gate.wait(); return 1 } }
        try await requireEventually { gate.arrivals == 1 }
        var followers = 0
        // Counting and joining the flight happen in the same step on the main actor.
        let second = Task { followers += 1; return await flight.run("card") { await gate.wait(); return 2 } }
        let third = Task { followers += 1; return await flight.run("card") { await gate.wait(); return 3 } }
        try await requireEventually { followers == 2 }
        #expect(flight.isRunning("card"))
        gate.open()
        let answers = await [first.value, second.value, third.value]
        #expect(answers == [1, 1, 1])
        #expect(gate.arrivals == 1)
        #expect(!flight.isRunning("card"))
    }

    @Test func workForOtherKeysGoesOnAlongside() async throws {
        let flight = SingleFlight<String, Int>()
        let gate = TestGate()
        defer { gate.open() }
        let one = Task { await flight.run("one") { await gate.wait(); return 1 } }
        try await requireEventually { gate.arrivals == 1 }
        // A serialized second key must fail the deadline and release the first.
        var other: Int?
        let two = Task { other = await flight.run("two") { 2 } }
        try await requireEventually { other != nil }
        #expect(other == 2 && flight.isRunning("one"))
        gate.open()
        await two.value
        #expect(await one.value == 1)
    }

    @Test func aRequestAfterTheWorkIsDoneRunsItAgain() async {
        let flight = SingleFlight<String, Int>()
        var runs = 0
        let first = await flight.run("card") { runs += 1; return runs }
        let second = await flight.run("card") { runs += 1; return runs }
        #expect(first == 1 && second == 2)
    }
}
