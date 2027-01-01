//
//  ActiveWorkoutViewModel.swift
//  RPT
//
//  State and persistence for a live workout session: exercise/set CRUD
//  with rollback on failed saves, RPT back-off weight suggestions, and
//  rest-timer state.
//

import Foundation
import SwiftUI
import SwiftData

@MainActor
class ActiveWorkoutViewModel: ObservableObject {
    enum WorkoutError: Error, Equatable {
        case saveFailure
        case completeFailure
        case nothingLogged
        case deleteFailure
        case exerciseNotFound
        case invalidExerciseData
        case invalidSetData
        case duplicateExercise
        case operationFailed

        var description: String {
            switch self {
            case .saveFailure: return "Couldn’t save this workout. Keep it open, then try again."
            case .completeFailure: return "Couldn’t complete this workout. Keep it open, then try again."
            case .nothingLogged: return "No sets are logged yet. Check off at least one set, or save this workout for later or discard it."
            case .deleteFailure: return "Couldn’t discard this workout. Keep it open, then try again."
            case .exerciseNotFound: return "Exercise not found in workout."
            case .invalidExerciseData: return "Invalid exercise data."
            case .invalidSetData: return "Invalid set data."
            case .duplicateExercise: return "This exercise is already in the workout."
            case .operationFailed: return "Something went wrong. Please try again."
            }
        }
    }

    @Published var workout: Workout
    @Published var workoutName: String
    /// Sets grouped by their exercise's persistent identifier. Keyed by ID
    /// rather than the model object so mutable models never act as hash keys.
    @Published var exerciseGroups: [PersistentIdentifier: [ExerciseSet]] = [:]
    @Published var exerciseOrder: [Exercise] = []
    @Published var showingRestTimer = false
    @Published var currentRestDuration: Int = 180
    /// Changes on every start so the docked timer view gets fresh identity
    /// (and a fresh countdown) even when it is already visible.
    @Published var restTimerStartedAt = Date()
    @Published var completedExercises: Set<PersistentIdentifier> = []
    @Published var expandedExercises: Set<PersistentIdentifier> = Set()
    @Published var errorMessage: String?
    @Published var errorAlertTitle: String = "Workout Action Failed"

    private let workoutManager: WorkoutManager
    private let exerciseManager: ExerciseManager
    private let settingsManager: SettingsManager

    var hasSets: Bool {
        !workout.sets.isEmpty
    }

    var allExercisesCompleted: Bool {
        guard !exerciseOrder.isEmpty else { return false }
        return exerciseOrder.allSatisfy { isExerciseCompleted($0) }
    }

    var remainingExercises: [Exercise] {
        exerciseOrder.filter { !isExerciseCompleted($0) }
    }

    var completedExercisesCount: Int {
        completedExercises.count
    }

    var totalExercisesCount: Int {
        exerciseOrder.count
    }

    var displayName: String {
        WorkoutNameFormatter.displayName(for: workout)
    }

    var autoStartRestTimerEnabled: Bool {
        settingsManager.settings.autoStartRestTimerEnabled
    }

    init(workout: Workout, workoutManager: WorkoutManager? = nil, exerciseManager: ExerciseManager? = nil, settingsManager: SettingsManager? = nil) {
        self.workout = workout
        self.workoutName = WorkoutNameFormatter.displayName(for: workout.name)
        self.workoutManager = workoutManager ?? WorkoutManager.shared
        self.exerciseManager = exerciseManager ?? ExerciseManager.shared
        self.settingsManager = settingsManager ?? SettingsManager.shared

        // Building this view model never changes the workout. It is rebuilt
        // every time the workout screen is presented (reopening a saved
        // draft, relaunching mid-session), so anything written here would be
        // rewriting what the lifter already entered. Template pre-fill
        // happens once, in `TemplateManager.createWorkoutFromTemplate`.
        updateExerciseGroupsAndOrder()

        for exercise in exerciseOrder {
            expandedExercises.insert(exercise.id)
        }

        currentRestDuration = self.settingsManager.settings.restTimerDuration
    }

    // MARK: - Workout Lifecycle

    func updateWorkoutName() throws {
        let originalWorkoutName = workout.name
        let sanitizedName = workoutManager.sanitizedWorkoutName(workoutName)
        workoutName = sanitizedName
        workout.name = sanitizedName

        do {
            try workoutManager.saveWorkout(workout)
        } catch {
            workout.name = originalWorkoutName
            workoutName = WorkoutNameFormatter.displayName(for: originalWorkoutName)
            throw error
        }
    }

    func updateWorkoutNameSafely() -> Bool {
        do {
            try updateWorkoutName()
            return true
        } catch {
            setError(title: "Couldn’t Rename Workout", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    func updateNotesSafely(_ notes: String) -> Bool {
        let originalNotes = workout.notes
        workout.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            try saveWorkout()
            return true
        } catch {
            workout.notes = originalNotes
            setError(title: "Couldn’t Save Notes", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    func saveWorkout() throws {
        do {
            try workoutManager.saveWorkout(workout)
        } catch {
            throw WorkoutError.saveFailure
        }
    }

    func saveWorkoutSafely() -> Bool {
        do {
            try saveWorkout()
            return true
        } catch {
            setError(title: "Couldn’t Save Workout", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    func saveWorkoutForLaterSafely() -> Bool {
        guard saveWorkoutSafely() else {
            return false
        }

        WorkoutStateManager.shared.markWorkoutAsSaved(workout.id)
        return true
    }

    func completeWorkout() throws {
        do {
            try workoutManager.completeWorkout(workout)
        } catch WorkoutManager.CompletionError.noLoggedSets {
            throw WorkoutError.nothingLogged
        } catch {
            throw WorkoutError.completeFailure
        }
    }

    func completeWorkoutSafely() -> Bool {
        do {
            try completeWorkout()
            return true
        } catch WorkoutError.nothingLogged {
            setError(title: "Nothing Logged Yet", message: WorkoutError.nothingLogged.description)
            return false
        } catch {
            setError(title: "Couldn’t Complete Workout", message: WorkoutError.completeFailure.description)
            return false
        }
    }

    func completeAndMarkSavedSafely() -> Bool {
        guard completeWorkoutSafely() else {
            return false
        }

        WorkoutStateManager.shared.markWorkoutAsSaved(workout.id)
        return true
    }

    func discardWorkout() throws {
        do {
            try workoutManager.deleteWorkout(workout)
        } catch {
            throw WorkoutError.deleteFailure
        }
    }

    func discardWorkoutSafely() -> Bool {
        do {
            try discardWorkout()
            return true
        } catch {
            setError(title: "Couldn’t Discard Workout", message: WorkoutError.deleteFailure.description)
            return false
        }
    }

    func discardAndMarkDiscardedSafely() -> Bool {
        guard discardWorkoutSafely() else {
            return false
        }

        WorkoutStateManager.shared.markWorkoutAsDiscarded(workout.id)
        return true
    }

    // MARK: - Exercise Management

    func addExerciseToWorkout(_ exercise: Exercise) throws {
        guard !exerciseOrder.contains(where: { $0.id == exercise.id }) else {
            throw WorkoutError.duplicateExercise
        }

        let newSet = workout.addSet(exercise: exercise, weight: 0, reps: 8)
        newSet.completedAt = .distantPast

        if exerciseGroups[exercise.id] != nil {
            exerciseGroups[exercise.id]?.append(newSet)
        } else {
            exerciseGroups[exercise.id] = [newSet]
            exerciseOrder.append(exercise)
        }

        expandedExercises.insert(exercise.id)

        do {
            try saveWorkout()
        } catch {
            rollbackInsertedSet(newSet, for: exercise)
            throw error
        }
    }

    func addExerciseToWorkoutSafely(_ exercise: Exercise) -> Bool {
        do {
            try addExerciseToWorkout(exercise)
            return true
        } catch let error as WorkoutError {
            setError(title: "Couldn’t Add \(exercise.displayName)", message: error.description)
            return false
        } catch {
            setError(title: "Couldn’t Add \(exercise.displayName)", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    func deleteExerciseFromWorkout(_ exercise: Exercise) throws {
        guard exerciseGroups[exercise.id] != nil else {
            throw WorkoutError.exerciseNotFound
        }

        // Delete through manager so backing ExerciseSet records are removed,
        // not just detached from this workout.
        try workoutManager.removeExercise(exercise, from: workout)
        updateExerciseGroupsAndOrder(maintainOrder: true)

        expandedExercises.remove(exercise.id)
        completedExercises.remove(exercise.id)
    }

    func deleteExerciseFromWorkoutSafely(_ exercise: Exercise) -> Bool {
        do {
            try deleteExerciseFromWorkout(exercise)
            return true
        } catch {
            setError(title: "Couldn’t Delete \(exercise.displayName)", message: WorkoutError.deleteFailure.description)
            return false
        }
    }

    // MARK: - Set Management

    /// Adds the next RPT back-off set. The suggested weight always drops
    /// from the exercise's top (first completed working) set, so back-off
    /// percentages never compound on each other.
    ///
    /// The suggestion is worked out and rounded in `unit`, the unit the
    /// lifter trains in.
    func addSetToExercise(_ exercise: Exercise, unit: WeightUnit = .current) throws {
        let existingSets = workout.sets.filter { $0.exercise?.id == exercise.id }
        let orderedExistingSets = orderSetsForDisplay(existingSets)
        let completedWorkingSets = orderedExistingSets.filter(\.isCompletedWorkingSet)

        var newLoad = 0.0
        var mirroredSet: ExerciseSet?
        var newReps = 8

        if let topSet = completedWorkingSets.first {
            // The new set's place in the ladder, not how many sets happen to
            // be logged: with planned back-offs already present, counting
            // logged sets suggested a load heavier than the set before it.
            let ladderPosition = orderedExistingSets.filter { !$0.isWarmup }.count
            let reductionPercentage = min(max(reductionPercentage(forSetIndex: ladderPosition), 0), 1)
            newLoad = unit.roundedToIncrement(topSet.load(in: unit) * (1.0 - reductionPercentage))

            let safeLastReps = max(0, completedWorkingSets.last?.reps ?? 0)
            if safeLastReps > 0 {
                newReps = min(safeLastReps + 2, 15)
            }
        } else if let lastSet = orderedExistingSets.last {
            // Nothing logged yet — mirror the most recent placeholder.
            mirroredSet = lastSet
            let safeLastReps = max(0, lastSet.reps)
            if safeLastReps > 0 {
                newReps = safeLastReps
            }
        }

        let newSet = workout.addSet(exercise: exercise, weight: 0, reps: newReps)
        if let mirroredSet {
            // An exact copy, whatever unit the placeholder was planned in.
            newSet.restoreLoad(mirroredSet.storedLoad)
        } else {
            newSet.setLoad(newLoad, in: unit)
        }
        newSet.completedAt = .distantPast

        if exerciseGroups[exercise.id] != nil {
            exerciseGroups[exercise.id]?.append(newSet)
        } else {
            exerciseGroups[exercise.id] = [newSet]
            if !exerciseOrder.contains(where: { $0.id == exercise.id }) {
                exerciseOrder.append(exercise)
            }
        }

        do {
            try saveWorkout()
        } catch {
            rollbackInsertedSet(newSet, for: exercise)
            throw error
        }
    }

    func addSetToExerciseSafely(_ exercise: Exercise) -> Bool {
        do {
            try addSetToExercise(exercise)
            return true
        } catch {
            setError(title: "Couldn’t Add Set", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    /// Adds a warm-up set ahead of the working sets.
    func addWarmupSet(to exercise: Exercise, weight: Int, reps: Int) throws {
        try addWarmupSet(to: exercise, load: Double(max(0, weight)), unit: .pounds, reps: reps)
    }

    /// Adds a warm-up set whose load is given in `unit`.
    func addWarmupSet(to exercise: Exercise, load: Double, unit: WeightUnit, reps: Int) throws {
        let sanitized = workoutManager.sanitizedSetInput(weight: 0, reps: reps, rpe: nil)
        let newSet = workout.addSet(
            exercise: exercise,
            weight: 0,
            reps: sanitized.reps,
            isWarmup: true
        )
        newSet.setLoad(load, in: unit)
        newSet.completedAt = .distantPast

        if exerciseGroups[exercise.id] != nil {
            exerciseGroups[exercise.id]?.append(newSet)
        } else {
            exerciseGroups[exercise.id] = [newSet]
            if !exerciseOrder.contains(where: { $0.id == exercise.id }) {
                exerciseOrder.append(exercise)
            }
        }

        do {
            try saveWorkout()
        } catch {
            rollbackInsertedSet(newSet, for: exercise)
            throw error
        }
    }

    func addWarmupSetSafely(to exercise: Exercise, weight: Int, reps: Int) -> Bool {
        addWarmupSetSafely(to: exercise, load: Double(max(0, weight)), unit: .pounds, reps: reps)
    }

    func addWarmupSetSafely(to exercise: Exercise, load: Double, unit: WeightUnit, reps: Int) -> Bool {
        do {
            try addWarmupSet(to: exercise, load: load, unit: unit, reps: reps)
            return true
        } catch {
            setError(title: "Couldn’t Add Warm-up Set", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    func updateSet(_ set: ExerciseSet, weight: Int, reps: Int, rpe: Int?) throws {
        guard weight >= 0 else {
            throw WorkoutError.invalidSetData
        }
        try updateSet(set, load: Double(weight), unit: .pounds, reps: reps, rpe: rpe)
    }

    /// Saves a set's values, with the load given in `unit`.
    func updateSet(_ set: ExerciseSet, load: Double, unit: WeightUnit, reps: Int, rpe: Int?) throws {
        guard load.isFinite, load >= 0, reps >= 0 else {
            throw WorkoutError.invalidSetData
        }
        if let rpeValue = rpe, !(1...10).contains(rpeValue) {
            throw WorkoutError.invalidSetData
        }

        let originalLoad = set.storedLoad
        let originalReps = set.reps
        let originalRPE = set.rpe
        let originalLogState = set.logState
        // A set logged at bodyweight before its exercise changed category
        // stays logged through an edit that leaves it unloaded.
        let keepsUnloadedLog = set.weight == 0 && set.isCompletedLoggedSet && !set.hasCompletedValues
        set.setLoad(load, in: unit)
        set.reps = reps
        set.rpe = rpe

        // Logging is an explicit action (`toggleSetLogged`); editing values
        // never logs a set. It can only UN-log one whose values are no
        // longer complete, since a logged set must stay valid.
        let isComplete = ExerciseSet.hasCompletedValues(
            weight: set.weight,
            reps: reps,
            exerciseCategory: set.exercise?.category
        )
        if !isComplete, !(keepsUnloadedLog && set.weight == 0 && reps > 0) {
            set.completedAt = .distantPast
            set.keepsUnloadedLog = false
        }

        do {
            try saveWorkout()
        } catch {
            set.restoreLoad(originalLoad)
            set.reps = originalReps
            set.rpe = originalRPE
            set.restoreLogState(originalLogState)
            throw error
        }

        updateExerciseGroupsAndOrder(maintainOrder: true)
    }

    func updateSetSafely(_ set: ExerciseSet, weight: Int, reps: Int, rpe: Int?) -> Bool {
        do {
            try updateSet(set, weight: weight, reps: reps, rpe: rpe)
            return true
        } catch {
            setError(title: "Couldn’t Update Set", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    func updateSetSafely(_ set: ExerciseSet, load: Double, unit: WeightUnit, reps: Int, rpe: Int?) -> Bool {
        do {
            try updateSet(set, load: load, unit: unit, reps: reps, rpe: rpe)
            return true
        } catch {
            setError(title: "Couldn’t Update Set", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    /// Changes only a set's RPE. The load is not touched at all, so a set
    /// logged in another unit keeps exactly what was lifted.
    func updateRPESafely(_ set: ExerciseSet, rpe: Int?) -> Bool {
        if let rpe, !(1...10).contains(rpe) {
            setError(title: "Couldn’t Update Set", message: WorkoutError.saveFailure.description)
            return false
        }

        let originalRPE = set.rpe
        set.rpe = rpe

        do {
            try saveWorkout()
        } catch {
            set.rpe = originalRPE
            setError(title: "Couldn’t Update Set", message: WorkoutError.saveFailure.description)
            return false
        }

        updateExerciseGroupsAndOrder(maintainOrder: true)
        return true
    }

    func deleteSet(_ set: ExerciseSet) throws {
        guard let exercise = set.exercise else {
            throw WorkoutError.invalidSetData
        }

        // Delete through manager so SwiftData does not keep orphaned sets
        // linked to exercises after workout-only removal.
        try workoutManager.deleteSet(set)
        updateExerciseGroupsAndOrder(maintainOrder: true)

        if exerciseGroups[exercise.id] == nil {
            expandedExercises.remove(exercise.id)
            completedExercises.remove(exercise.id)
        }
    }

    func deleteSetSafely(_ set: ExerciseSet) -> Bool {
        do {
            try deleteSet(set)
            return true
        } catch {
            setError(title: "Couldn’t Delete Set", message: WorkoutError.deleteFailure.description)
            return false
        }
    }

    enum SetLogResult: Equatable {
        /// The set is now logged (counts toward volume, PRs, and back-off math).
        case logged
        /// The set is now unlogged; its values are preserved.
        case unlogged
        /// The set can't be logged yet because weight/reps are incomplete.
        case needsValues
        case failed
    }

    /// Explicitly logs or unlogs a set — the tap target on every set row.
    /// Logging stamps the completion time without touching the set's values,
    /// so template-pre-filled sets can be checked off as planned. `unit` is
    /// the unit the lifter is training in, recorded with the log.
    func toggleSetLogged(_ set: ExerciseSet, unit: WeightUnit = .current) throws -> SetLogResult {
        let originalLogState = set.logState

        if set.isCompletedLoggedSet {
            set.markUnlogged()
        } else {
            guard set.hasCompletedValues else {
                return .needsValues
            }
            set.markLogged(at: Date(), unit: unit)
        }

        do {
            try saveWorkout()
        } catch {
            set.restoreLogState(originalLogState)
            throw error
        }

        updateExerciseGroupsAndOrder(maintainOrder: true)
        return set.isCompletedLoggedSet ? .logged : .unlogged
    }

    func toggleSetLoggedSafely(_ set: ExerciseSet, unit: WeightUnit = .current) -> SetLogResult {
        do {
            return try toggleSetLogged(set, unit: unit)
        } catch {
            setError(title: "Couldn’t Update Set", message: WorkoutError.saveFailure.description)
            return .failed
        }
    }

    /// Recalculates back-off set weights from a new top-set weight using the
    /// configured RPT percentage drops.
    ///
    /// - Parameter onlyEmptySets: when true, only back-offs that still have
    ///   no load are filled, leaving every load the lifter already has
    ///   planned as it is.
    func updateDropSetSuggestions(for exercise: Exercise, firstSetWeight: Int, onlyEmptySets: Bool = false) throws {
        try updateDropSetSuggestions(
            for: exercise,
            firstSetLoad: Double(max(0, firstSetWeight)),
            unit: .pounds,
            onlyEmptySets: onlyEmptySets
        )
    }

    /// The same recalculation with the top set's load given in `unit`.
    /// Back-offs are rounded to that unit's loadable step.
    func updateDropSetSuggestions(
        for exercise: Exercise,
        firstSetLoad: Double,
        unit: WeightUnit,
        onlyEmptySets: Bool = false
    ) throws {
        let sets = orderedSetsForDisplay(in: exercise).filter { !$0.isWarmup }
        guard sets.count > 1 else { return }

        // Every back-off follows the top set. Sets past the configured
        // drops reuse the deepest one, matching how "Add set" plans them, so
        // a fourth set can never be left heavier than a lowered top set.
        let affectedSetCount = sets.count

        struct SetSnapshot {
            let set: ExerciseSet
            let load: ExerciseSet.StoredLoad
            let completedAt: Date
        }

        let snapshots = (1..<affectedSetCount).map { index in
            SetSnapshot(set: sets[index], load: sets[index].storedLoad, completedAt: sets[index].completedAt)
        }

        // When only filling gaps, a new load must not break the ladder: it
        // is capped at the lightest load already sitting above it.
        var lightestLoadAbove = firstSetLoad
        // Whether that load is one the lifter can put on the bar in this
        // unit. A set planned in the other unit reads as a converted figure
        // (180 lb is 81.65 kg), which is no use as a suggestion.
        var lightestIsLoadable = sets[0].weight == 0 || sets[0].loadUnit == unit

        for index in 1..<affectedSetCount {
            let set = sets[index]

            // A logged set records what was actually lifted. Only planned
            // back-offs follow the top set; rewriting a logged one would
            // put a load in history that was never performed.
            let keepsItsLoad = set.isCompletedLoggedSet || (onlyEmptySets && set.weight > 0)
            if keepsItsLoad {
                if set.weight > 0 {
                    let load = set.load(in: unit)
                    if load < lightestLoadAbove {
                        lightestLoadAbove = load
                        lightestIsLoadable = set.loadUnit == unit
                    }
                }
                continue
            }

            let dropPercentage = min(max(reductionPercentage(forSetIndex: index), 0), 1)
            var roundedLoad = unit.roundedToIncrement(firstSetLoad * (1.0 - dropPercentage))
            if onlyEmptySets {
                if roundedLoad > lightestLoadAbove {
                    // Capped by a load above: match it when it can be
                    // loaded as it is, otherwise step down to one that can.
                    roundedLoad = lightestIsLoadable
                        ? lightestLoadAbove
                        : unit.flooredToIncrement(lightestLoadAbove)
                }
                lightestLoadAbove = roundedLoad
                lightestIsLoadable = true
            }

            set.setLoad(roundedLoad, in: unit)

            // Suggestions only adjust the planned load — they must never log
            // a set the user hasn't performed. Logging happens via the
            // explicit check-off or the user's own value edits. A set whose
            // values become incomplete does get unlogged.
            let isComplete = ExerciseSet.hasCompletedValues(
                weight: set.weight,
                reps: set.reps,
                exerciseCategory: set.exercise?.category
            )
            if !isComplete {
                set.completedAt = .distantPast
            }
        }

        do {
            try saveWorkout()
        } catch {
            for snapshot in snapshots {
                snapshot.set.restoreLoad(snapshot.load)
                snapshot.set.completedAt = snapshot.completedAt
            }
            throw error
        }

        updateExerciseGroupsAndOrder(maintainOrder: true)
    }

    func updateDropSetSuggestionsSafely(for exercise: Exercise, firstSetWeight: Int, onlyEmptySets: Bool = false) -> Bool {
        updateDropSetSuggestionsSafely(
            for: exercise,
            firstSetLoad: Double(max(0, firstSetWeight)),
            unit: .pounds,
            onlyEmptySets: onlyEmptySets
        )
    }

    func updateDropSetSuggestionsSafely(
        for exercise: Exercise,
        firstSetLoad: Double,
        unit: WeightUnit,
        onlyEmptySets: Bool = false
    ) -> Bool {
        do {
            try updateDropSetSuggestions(
                for: exercise,
                firstSetLoad: firstSetLoad,
                unit: unit,
                onlyEmptySets: onlyEmptySets
            )
            return true
        } catch {
            setError(title: "Couldn’t Update Back-off Sets", message: WorkoutError.saveFailure.description)
            return false
        }
    }

    /// Keeps the planned back-offs in step after the top working set was
    /// saved from the editor. Call it once the new values are stored.
    ///
    /// - A new top-set weight recalculates every back-off that is still
    ///   planned. Logged back-offs are never rewritten.
    /// - Saving the top set without changing its weight (a reps-only edit)
    ///   leaves planned loads alone and only fills back-offs that have no
    ///   load yet, so the lifter is not left working out the drops by hand.
    /// - Zero is a real load only for bodyweight movements. There it also
    ///   cannot tell "empty" from "bodyweight", so only a weight change
    ///   moves the ladder, and changing the top set to bodyweight takes the
    ///   planned back-offs with it.
    ///
    /// - Returns: `false` only when a needed update could not be saved; the
    ///   error alert is already set in that case.
    @discardableResult
    func syncBackoffsAfterTopSetSave(_ set: ExerciseSet, in exercise: Exercise, previousWeight: Int) -> Bool {
        syncBackoffsAfterTopSetSave(set, in: exercise, previousLoad: Double(max(0, previousWeight)), unit: .pounds)
    }

    /// The same rules with loads in `unit`. `previousLoad` is what the top
    /// set held, in that unit, before the save.
    @discardableResult
    func syncBackoffsAfterTopSetSave(
        _ set: ExerciseSet,
        in exercise: Exercise,
        previousLoad: Double,
        unit: WeightUnit
    ) -> Bool {
        let topWorkingSet = orderedSetsForDisplay(in: exercise).first { !$0.isWarmup }
        guard !set.isWarmup, set.id == topWorkingSet?.id else { return true }

        let newLoad = set.load(in: unit)
        let hasLoad = set.weight > 0
        let zeroIsARealLoad = exercise.category == .bodyweight

        // Compared as loads, not as text. A save that did not really change
        // the load (the same figure typed back in the other unit) leaves
        // the stored load untouched, so the two are identical here.
        if abs(newLoad - previousLoad) >= 0.001 {
            guard hasLoad || zeroIsARealLoad else { return true }
            return updateDropSetSuggestionsSafely(for: exercise, firstSetLoad: newLoad, unit: unit)
        }

        guard hasLoad, !zeroIsARealLoad else { return true }
        return updateDropSetSuggestionsSafely(for: exercise, firstSetLoad: newLoad, unit: unit, onlyEmptySets: true)
    }

    // MARK: - Completion & Expansion

    func toggleExerciseCompletion(_ exercise: Exercise) {
        if completedExercises.contains(exercise.id) {
            completedExercises.remove(exercise.id)
        } else {
            completedExercises.insert(exercise.id)
        }
    }

    func isExerciseCompleted(_ exercise: Exercise) -> Bool {
        completedExercises.contains(exercise.id)
    }

    func toggleExerciseExpansion(_ exercise: Exercise) {
        if expandedExercises.contains(exercise.id) {
            expandedExercises.remove(exercise.id)
        } else {
            expandedExercises.insert(exercise.id)
        }
    }

    // MARK: - Rest Timer

    func startRestTimer() {
        currentRestDuration = settingsManager.settings.restTimerDuration
        restTimerStartedAt = Date()
        showingRestTimer = true
    }

    func cancelRestTimer() {
        showingRestTimer = false
    }

    // MARK: - Errors

    func clearError() {
        errorAlertTitle = "Workout Action Failed"
        errorMessage = nil
    }

    private func setError(title: String, message: String) {
        errorAlertTitle = title
        errorMessage = message
    }

    // MARK: - Ordering Helpers

    func orderedSetsForDisplay(in exercise: Exercise) -> [ExerciseSet] {
        orderSetsForDisplay(exerciseGroups[exercise.id] ?? [])
    }

    private func orderSetsForDisplay(_ sets: [ExerciseSet]) -> [ExerciseSet] {
        sets.sorted { lhs, rhs in
            // Warm-ups always lead into the working sets.
            if lhs.isWarmup != rhs.isWarmup {
                return lhs.isWarmup
            }

            // Persisted logged position first — the relationship array
            // itself is unordered across saves.
            if lhs.orderIndex != rhs.orderIndex {
                return lhs.orderIndex < rhs.orderIndex
            }

            if lhs.completedAt != rhs.completedAt {
                return lhs.completedAt < rhs.completedAt
            }

            // Legacy data (all orderIndex == 0, same timestamps): fall back
            // to current array position.
            return setArrayIndex(lhs) < setArrayIndex(rhs)
        }
    }

    private func setArrayIndex(_ set: ExerciseSet) -> Int {
        set.workout?.sets.firstIndex(where: { $0.id == set.id }) ?? Int.max
    }

    private func updateExerciseGroupsAndOrder(maintainOrder: Bool = false) {
        // Walk the persisted canonical order — the raw relationship array is
        // unordered across saves, and first-appearance order derived from it
        // would shuffle exercise sections when a draft is reopened.
        let setsWithExercise = workout.setsInLoggedOrder.compactMap { set -> (Exercise, ExerciseSet)? in
            guard let exercise = set.exercise else { return nil }
            return (exercise, set)
        }
        exerciseGroups = Dictionary(grouping: setsWithExercise, by: { $0.0.id }).mapValues { $0.map { $0.1 } }

        // Exercises present in the workout, deduplicated in first-appearance order.
        var groupedExercises: [Exercise] = []
        for (exercise, _) in setsWithExercise where !groupedExercises.contains(where: { $0.id == exercise.id }) {
            groupedExercises.append(exercise)
        }

        if maintainOrder {
            let groupKeyIds = Set(exerciseGroups.keys)
            exerciseOrder.removeAll(where: { !groupKeyIds.contains($0.id) })

            for exercise in groupedExercises where !exerciseOrder.contains(where: { $0.id == exercise.id }) {
                exerciseOrder.append(exercise)
            }
        } else {
            // Canonical insertion order avoids unstable ordering when several
            // sets share `.distantPast` completion timestamps.
            exerciseOrder = groupedExercises
        }
    }

    private func rollbackInsertedSet(_ set: ExerciseSet, for exercise: Exercise) {
        exerciseGroups[exercise.id]?.removeAll { $0.id == set.id }

        if exerciseGroups[exercise.id]?.isEmpty == true {
            exerciseGroups.removeValue(forKey: exercise.id)
            exerciseOrder.removeAll { $0.id == exercise.id }
            expandedExercises.remove(exercise.id)
            completedExercises.remove(exercise.id)
        }

        // Linking the set to a persisted workout auto-inserted it into the
        // context, so it must also be deleted there — detaching alone would
        // let the next successful save persist an orphaned row.
        let context = set.modelContext
        workout.sets.removeAll { $0.id == set.id }
        exercise.sets.removeAll { $0.id == set.id }
        set.workout = nil
        set.exercise = nil
        context?.delete(set)
    }

    private func reductionPercentage(forSetIndex setIndex: Int) -> Double {
        let settingsDrops = settingsManager.settings.defaultRPTPercentageDrops

        if setIndex < settingsDrops.count {
            return settingsDrops[setIndex]
        }

        // Past the configured drops, keep the deepest configured drop.
        return settingsDrops.last ?? 0.1
    }
}
