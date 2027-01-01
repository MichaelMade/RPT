//
//  WorkoutSessionTests.swift
//  RPTTests
//
//  A draft put aside with "Save Current & Start New" has to come back as
//  soon as the workout that replaced it is finished or discarded.
//

import XCTest
import SwiftData
@testable import RPT

@MainActor
final class WorkoutSessionTests: XCTestCase {
    private var dataManager: DataManager!
    private var workoutManager: WorkoutManager!
    private var session: WorkoutSession!

    override func setUp() {
        super.setUp()
        WorkoutStateManager.shared.clearDiscardedState()
        dataManager = DataManager(
            containerFactory: { schema, _ in
                let configuration = ModelConfiguration(
                    isStoredInMemoryOnly: true,
                    allowsSave: true
                )
                return try ModelContainer(for: schema, configurations: configuration)
            },
            seedDefaultData: false
        )
        workoutManager = WorkoutManager(dataManager: dataManager)
        session = WorkoutSession(workoutManager: workoutManager)
    }

    override func tearDown() {
        WorkoutStateManager.shared.clearDiscardedState()
        session = nil
        workoutManager = nil
        dataManager = nil
        super.tearDown()
    }

    private func startDraft(named name: String, minutesAgo: Double) throws -> Workout {
        let workout = try XCTUnwrap(workoutManager.createWorkoutSafely(name: name))
        workout.date = Date().addingTimeInterval(-minutesAgo * 60)
        try dataManager.saveChanges()
        session.start(workout)
        return workout
    }

    func testFinishingBringsBackTheDraftPutAside() throws {
        let earlier = try startDraft(named: "Earlier", minutesAgo: 60)
        XCTAssertTrue(session.saveCurrentForLater())
        let replacement = try startDraft(named: "Replacement", minutesAgo: 0)

        replacement.isCompleted = true
        try dataManager.saveChanges()
        session.finishSession()

        XCTAssertTrue(session.resumableWorkout === earlier)
        XCTAssertFalse(session.isPresentingWorkout, "The earlier draft is offered, not opened")

        session.openCurrent()
        XCTAssertTrue(session.isPresentingWorkout)
    }

    func testDiscardingInTheWorkoutScreenBringsBackTheDraftPutAside() throws {
        let earlier = try startDraft(named: "Earlier", minutesAgo: 60)
        XCTAssertTrue(session.saveCurrentForLater())
        let replacement = try startDraft(named: "Replacement", minutesAgo: 0)

        let viewModel = ActiveWorkoutViewModel(
            workout: replacement,
            workoutManager: workoutManager,
            exerciseManager: ExerciseManager(dataManager: dataManager)
        )
        XCTAssertTrue(viewModel.discardAndMarkDiscardedSafely())
        session.finishSession()

        XCTAssertTrue(session.resumableWorkout === earlier)
        XCTAssertFalse(session.isPresentingWorkout)
    }

    func testSeveralDraftsComeBackNewestFirst() throws {
        let oldest = try startDraft(named: "Oldest", minutesAgo: 120)
        XCTAssertTrue(session.saveCurrentForLater())
        let middle = try startDraft(named: "Middle", minutesAgo: 60)
        XCTAssertTrue(session.saveCurrentForLater())
        _ = try startDraft(named: "Newest", minutesAgo: 0)

        XCTAssertTrue(session.discardCurrent())
        XCTAssertTrue(session.resumableWorkout === middle)

        XCTAssertTrue(session.discardCurrent())
        XCTAssertTrue(session.resumableWorkout === oldest)

        XCTAssertTrue(session.discardCurrent())
        XCTAssertNil(session.activeWorkout)
    }

    func testFinishingTheOnlyDraftLeavesNothingToResume() throws {
        let only = try startDraft(named: "Only", minutesAgo: 0)

        only.isCompleted = true
        try dataManager.saveChanges()
        session.finishSession()

        XCTAssertNil(session.activeWorkout)
        XCTAssertFalse(session.isPresentingWorkout)
    }

    func testRestoreFindsADraftTheSessionHasNotSeen() throws {
        let draft = try XCTUnwrap(workoutManager.createWorkoutSafely(name: "Unseen"))
        XCTAssertNil(session.resumableWorkout)

        session.restoreResumableWorkout()

        XCTAssertTrue(session.resumableWorkout === draft)
    }
}
