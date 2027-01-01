//
//  Workout.swift
//  RPT
//
//  Created by Michael Moore on 4/27/25.
//

import Foundation
import SwiftData

@Model
final class Workout {
    var date: Date
    var name: String
    var notes: String
    var duration: TimeInterval
    var isCompleted: Bool
    var startedFromTemplate: String?
    var startedFromTemplateID: String?
    
    @Relationship(deleteRule: .cascade, inverse: \ExerciseSet.workout)
    var sets: [ExerciseSet]
    
    @Relationship(deleteRule: .nullify)
    var user: User?
    
    init(
        date: Date = Date(),
        name: String = "Workout",
        notes: String = "",
        duration: TimeInterval = 0,
        isCompleted: Bool = false,
        startedFromTemplate: String? = nil,
        startedFromTemplateID: String? = nil
    ) {
        self.date = date
        self.name = name
        self.notes = notes
        self.duration = duration
        self.isCompleted = isCompleted
        self.startedFromTemplate = startedFromTemplate
        self.startedFromTemplateID = startedFromTemplateID
        self.sets = []
    }
    
    // Calculate exercise count
    var exerciseCount: Int {
        Set(sets.compactMap { $0.exercise }).count
    }

    var visibleExerciseCount: Int {
        let completedWorkingExerciseCount = Set(
            sets
                .filter(\.isCompletedWorkingSet)
                .compactMap { $0.exercise }
        ).count

        if completedWorkingExerciseCount > 0 {
            return completedWorkingExerciseCount
        }

        if hasLoggedWarmupOnly {
            return Set(
                sets
                    .filter(\.isCompletedLoggedSet)
                    .compactMap { $0.exercise }
            ).count
        }

        if isCompleted {
            let nonWarmupLoggedExerciseCount = Set(
                sets
                    .filter { !$0.isWarmup && $0.isCompletedLoggedSet }
                    .compactMap { $0.exercise }
            ).count

            if nonWarmupLoggedExerciseCount > 0 {
                return nonWarmupLoggedExerciseCount
            }

            return Set(
                sets
                    .filter(\.isCompletedLoggedSet)
                    .compactMap { $0.exercise }
            ).count
        }

        return exerciseCount
    }
    
    /// Total volume from completed working sets, in pounds. Computed from
    /// each set's exact load, so it converts cleanly for a lifter who
    /// trains in kilograms.
    var totalVolume: Double {
        sets
            .filter(\.isCompletedWorkingSet)
            .reduce(0.0) { $0 + ($1.exactPounds * Double($1.reps)) }
    }

    // Calculate completed reps for bodyweight working sets. A logged set
    // with no weight counts even if its exercise has changed category.
    var totalBodyweightReps: Int {
        sets
            .filter { $0.isCompletedWorkingSet && ($0.weight == 0 || $0.exercise?.category == .bodyweight) }
            .reduce(0) { $0 + $1.reps }
    }

    var hasPreferredWorkMetric: Bool {
        totalVolume > 0 || totalBodyweightReps > 0
    }

    var preferredWorkMetricTitle: String {
        if totalVolume > 0 {
            return "Volume"
        }

        if totalBodyweightReps > 0 {
            return "Reps"
        }

        return "Volume"
    }

    var preferredWorkMetricValue: String {
        if totalVolume > 0 {
            return formattedTotalVolume()
        }

        if totalBodyweightReps > 0 {
            return formattedTotalBodyweightReps()
        }

        return formattedTotalVolume()
    }
    
    // Calculate total working sets (completed, non-warmup)
    var workingSetsCount: Int {
        sets.filter(\.isCompletedWorkingSet).count
    }

    var hasLoggedWarmupOnly: Bool {
        workingSetsCount == 0 && sets.contains { $0.isWarmup && $0.isCompletedLoggedSet }
    }

    var visibleSetCount: Int {
        if workingSetsCount > 0 {
            return workingSetsCount
        }

        if hasLoggedWarmupOnly {
            return sets.filter(\.isCompletedLoggedSet).count
        }

        if isCompleted {
            let nonWarmupLoggedSetCount = sets.filter { !$0.isWarmup && $0.isCompletedLoggedSet }.count
            if nonWarmupLoggedSetCount > 0 {
                return nonWarmupLoggedSetCount
            }

            return sets.filter(\.isCompletedLoggedSet).count
        }

        let nonWarmupSetCount = sets.filter { !$0.isWarmup }.count
        if nonWarmupSetCount > 0 {
            return nonWarmupSetCount
        }

        return sets.count
    }
    
    /// All sets in canonical logged order. SwiftData's to-many array is
    /// unordered, so this sorts by the persisted `orderIndex`, falling back
    /// to `completedAt` for legacy rows that predate the index.
    var setsInLoggedOrder: [ExerciseSet] {
        // Workouts saved before `orderIndex` existed have 0 on every row;
        // ordering them purely by timestamp preserves their original behavior.
        let allLegacy = sets.allSatisfy { $0.orderIndex == 0 }

        return sets.enumerated().sorted { lhs, rhs in
            if !allLegacy, lhs.element.orderIndex != rhs.element.orderIndex {
                return lhs.element.orderIndex < rhs.element.orderIndex
            }
            if lhs.element.completedAt != rhs.element.completedAt {
                return lhs.element.completedAt < rhs.element.completedAt
            }
            // Timestamp ties (several unlogged rows all at .distantPast)
            // keep their array position so the order stays deterministic.
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// The next free position for a newly added set.
    private var nextSetOrderIndex: Int {
        (sets.map(\.orderIndex).max() ?? -1) + 1
    }

    // Group sets by exercise (values in logged order)
    var exerciseGroups: [Exercise: [ExerciseSet]] {
        let setsWithExercise = setsInLoggedOrder.compactMap { set -> (Exercise, ExerciseSet)? in
            guard let exercise = set.exercise else { return nil }
            return (exercise, set)
        }
        return Dictionary(grouping: setsWithExercise, by: { $0.0 }).mapValues { $0.map { $0.1 } }
    }

    // Group sets by exercise while preserving canonical logged order.
    // - Exercise order: first appearance in logged order.
    // - Set order: logged order inside each exercise.
    var orderedExerciseGroups: [(exercise: Exercise, sets: [ExerciseSet])] {
        var grouped: [Exercise: [ExerciseSet]] = [:]
        var exerciseOrder: [Exercise] = []

        for set in setsInLoggedOrder {
            guard let exercise = set.exercise else { continue }

            if grouped[exercise] == nil {
                grouped[exercise] = []
                exerciseOrder.append(exercise)
            }

            grouped[exercise]?.append(set)
        }

        return exerciseOrder.compactMap { exercise in
            guard let sets = grouped[exercise], !sets.isEmpty else { return nil }
            return (exercise: exercise, sets: sets)
        }
    }

    func orderedSets(for exercise: Exercise) -> [ExerciseSet] {
        orderedExerciseGroups.first(where: { $0.exercise.id == exercise.id })?.sets ?? []
    }

    /// Working sets of `exercise` from the most recent completed workout in
    /// `workouts` that logged any, in logged order. Empty when the exercise
    /// has never been logged. This is what a new template workout is
    /// pre-filled from.
    static func lastCompletedWorkingSets(of exercise: Exercise, in workouts: [Workout]) -> [ExerciseSet] {
        let newestFirst = workouts
            .filter(\.isCompleted)
            .sorted { $0.date > $1.date }

        for workout in newestFirst {
            let workingSets = workout.orderedSets(for: exercise).filter(\.isCompletedWorkingSet)
            if !workingSets.isEmpty {
                return workingSets
            }
        }

        return []
    }
    
    // Calculate best set for each exercise
    var bestSets: [Exercise: ExerciseSet] {
        var result: [Exercise: ExerciseSet] = [:]
        
        for (exercise, sets) in exerciseGroups {
            let completedWorkingSets = sets.filter(\.isCompletedWorkingSet)

            if let bestSet = completedWorkingSets.max(by: { lhs, rhs in
                rhs.isBetterPerformance(than: lhs)
            }) {
                result[exercise] = bestSet
            }
        }
        
        return result
    }
    
    /// A draft counts as parked, rather than in progress, once this long has
    /// passed between creating it and logging its first set.
    static let parkedDraftGap: TimeInterval = 4 * 60 * 60

    /// Moves a parked draft onto the day it was actually trained.
    ///
    /// `date` is stamped when the workout is created. A draft saved for
    /// later and trained days afterwards would otherwise be filed under its
    /// creation day in history, the weekly goal, the heatmap, and the
    /// streak. Call this before `complete()`.
    ///
    /// A normal session is left alone — including one that starts late and
    /// runs past midnight, which keeps the day it began.
    func alignDateWithFirstLoggedSet(now: Date = Date(), calendar: Calendar = .current) {
        guard !isCompleted else { return }

        let firstLoggedAt = sets
            .filter(\.isCompletedLoggedSet)
            .map(\.completedAt)
            .filter { $0 > .distantPast }
            .min()

        guard let firstLoggedAt,
              firstLoggedAt <= now,
              firstLoggedAt.timeIntervalSince(date) >= Self.parkedDraftGap,
              !calendar.isDate(firstLoggedAt, inSameDayAs: date) else {
            return
        }

        date = firstLoggedAt
    }

    // Mark workout as completed
    func complete(now: Date = Date()) {
        isCompleted = true

        let rawElapsedDuration = now.timeIntervalSince(date)

        // Drafts can sit for days before being completed; wall-clock elapsed
        // time would poison duration stats. Past a plausibility threshold,
        // fall back to the actual span of logged sets.
        let maxPlausibleSessionDuration: TimeInterval = 12 * 60 * 60
        if rawElapsedDuration > maxPlausibleSessionDuration {
            let loggedTimestamps = sets
                .filter(\.isCompletedLoggedSet)
                .map(\.completedAt)
                .filter { $0 > .distantPast }

            if let first = loggedTimestamps.min(), let last = loggedTimestamps.max(), last > first {
                duration = last.timeIntervalSince(first)
                return
            }
        }

        if rawElapsedDuration.isFinite, rawElapsedDuration > 0 {
            duration = rawElapsedDuration
            return
        }

        let safeDuration = duration.isFinite ? max(0, duration) : 0
        duration = safeDuration
    }
    
    // Add a new set to the workout
    /// Low-level set factory. Complete values are stamped with a
    /// completion timestamp so performed/historical workouts (imports,
    /// tests, follow-up math inputs) can be built directly.
    ///
    /// Live-workout paths must reset `completedAt = .distantPast` after
    /// calling — logging is an explicit user action there, never a side
    /// effect of entering values. Every current production caller does.
    func addSet(exercise: Exercise, weight: Int, reps: Int, isWarmup: Bool = false, rpe: Int? = nil) -> ExerciseSet {
        let isComplete = ExerciseSet.hasCompletedValues(
            weight: weight,
            reps: reps,
            exerciseCategory: exercise.category
        )

        let newSet = ExerciseSet(
            weight: weight,
            reps: reps,
            exercise: exercise,
            workout: self,
            completedAt: isComplete ? Date() : .distantPast,
            isWarmup: isWarmup,
            rpe: rpe,
            orderIndex: nextSetOrderIndex
        )

        if !sets.contains(where: { $0.id == newSet.id }) {
            sets.append(newSet)
        }
        return newSet
    }

    /// Creates a follow-up workout with the same exercises and a heavier
    /// top set. Targets are worked out and rounded in `unit`, so they are
    /// loads the lifter can actually put on the bar.
    func createFollowUpWorkout(percentageIncrease: Double = 0.025, unit: WeightUnit = .current) -> Workout {
        let followUp = Workout(
            name: "Follow-up: \(name)",
            startedFromTemplate: startedFromTemplate,
            startedFromTemplateID: startedFromTemplateID
        )

        let safePercentageIncrease = percentageIncrease.isFinite ? max(0, percentageIncrease) : 0

        for (exercise, exerciseSets) in orderedExerciseGroups {
            let workingSets = exerciseSets.filter(\.isCompletedWorkingSet)
            guard !workingSets.isEmpty else { continue }

            guard let firstSet = workingSets.first else { continue }
            let originalFirstLoad = firstSet.load(in: unit)

            // Only a set logged at bodyweight can be here with no weight.
            let shouldPreserveBodyweightLoads = firstSet.weight == 0
            guard shouldPreserveBodyweightLoads || firstSet.weight > 0 else { continue }

            var newFirstSetLoad = 0.0

            for (index, previousSet) in workingSets.enumerated() {
                let previousLoad = previousSet.load(in: unit)
                let targetLoad: Double

                if shouldPreserveBodyweightLoads {
                    targetLoad = previousLoad
                } else if index == 0 {
                    targetLoad = unit.roundedToIncrement(previousLoad * (1.0 + safePercentageIncrease))
                    newFirstSetLoad = targetLoad
                } else {
                    let rawDropPercentage = 1.0 - (previousLoad / originalFirstLoad)
                    let safeDropPercentage = min(max(rawDropPercentage, 0), 1)
                    targetLoad = unit.roundedToIncrement(newFirstSetLoad * (1.0 - safeDropPercentage))
                }

                let safeReps = max(0, previousSet.reps)
                let safeRPE = previousSet.rpe.flatMap { (1...10).contains($0) ? $0 : nil }

                let followUpSet = followUp.addSet(
                    exercise: exercise,
                    weight: 0,
                    reps: safeReps,
                    isWarmup: false,
                    rpe: safeRPE
                )
                if shouldPreserveBodyweightLoads {
                    // Carried over untouched, whatever unit it was logged in.
                    followUpSet.restoreLoad(previousSet.storedLoad)
                } else {
                    followUpSet.setLoad(targetLoad, in: unit)
                }
                followUpSet.completedAt = .distantPast
            }
        }

        return followUp
    }
    
    /// Total volume written in the lifter's unit.
    func formattedTotalVolume(in unit: WeightUnit = .current) -> String {
        let pounds = totalVolume.isFinite ? max(0, totalVolume) : 0
        // To the tenth, which also removes the float noise a conversion
        // leaves behind (500 kg must not read as 499.9).
        let value = (unit.converting(pounds, from: .pounds) * 10).rounded() / 10
        let isWholeNumber = value.truncatingRemainder(dividingBy: 1) == 0
        return isWholeNumber ? "\(Int(value)) \(unit.short)" : String(format: "%.1f", value) + " \(unit.short)"
    }

    func formattedTotalBodyweightReps() -> String {
        let reps = max(0, totalBodyweightReps)
        return "\(reps) \(reps == 1 ? "rep" : "reps")"
    }

    func formattedDurationForSummary() -> String {
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        let totalSeconds = Int(floor(safeDuration))

        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            if seconds > 0 {
                return "\(hours)h \(minutes)m \(seconds)s"
            }

            return "\(hours)h \(minutes)m"
        }

        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }

        return "\(seconds)s"
    }

    /// Backward-compatible summary API used by existing tests/callers.
    /// Returns the same output as `generateFormattedSummary()`.
    func generateSummary() -> String {
        generateFormattedSummary()
    }
    
    private func normalizedSummaryExerciseName(_ rawName: String) -> (display: String, key: String)? {
        let collapsedName = rawName
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsedName.isEmpty else {
            return nil
        }

        let normalizedKey = collapsedName.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )

        return (display: collapsedName, key: normalizedKey)
    }

    private func normalizedSummaryWorkoutName() -> String {
        let collapsedName = name
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsedName.isEmpty else {
            return "Workout"
        }

        let normalizedName = String(collapsedName.prefix(80))
        let placeholderKey = collapsedName.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )

        switch placeholderKey {
        case "current workout", "current draft":
            return "Workout"
        default:
            return normalizedName
        }
    }

    private func normalizedSummaryNotes() -> String? {
        let collapsedNotes = notes
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsedNotes.isEmpty else {
            return nil
        }

        return collapsedNotes
    }

    private func normalizedSummaryTemplateName() -> String? {
        let collapsedTemplateName = (startedFromTemplate ?? "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsedTemplateName.isEmpty else {
            return nil
        }

        return String(collapsedTemplateName.prefix(80))
    }

    private func formattedSummaryTemplateOriginLine() -> String? {
        guard let templateName = normalizedSummaryTemplateName() else {
            return nil
        }

        return templateName == "Template"
            ? "Template: Saved template"
            : "Template: “\(templateName)”"
    }

    private func summaryExerciseNamesInOrder() -> [String] {
        var seenExerciseNames: Set<String> = []
        let orderedSets = setsInLoggedOrder

        let completedExerciseNamesInOrder = orderedSets.compactMap { set -> String? in
            guard set.isCompletedWorkingSet,
                  let exerciseName = set.exercise?.name,
                  let normalizedName = normalizedSummaryExerciseName(exerciseName)
            else {
                return nil
            }

            return seenExerciseNames.insert(normalizedName.key).inserted
                ? normalizedName.display
                : nil
        }

        if !completedExerciseNamesInOrder.isEmpty {
            return completedExerciseNamesInOrder
        }

        let loggedExerciseNamesInOrder = orderedSets.compactMap { set -> String? in
            guard set.isCompletedLoggedSet,
                  let exerciseName = set.exercise?.name,
                  let normalizedName = normalizedSummaryExerciseName(exerciseName)
            else {
                return nil
            }

            return seenExerciseNames.insert(normalizedName.key).inserted
                ? normalizedName.display
                : nil
        }

        if !loggedExerciseNamesInOrder.isEmpty {
            return loggedExerciseNamesInOrder
        }

        let fallbackSets: [ExerciseSet]
        if isCompleted {
            fallbackSets = orderedSets.filter { !$0.isWarmup }
        } else {
            let plannedNonWarmupSets = orderedSets.filter { !$0.isWarmup }
            fallbackSets = plannedNonWarmupSets.isEmpty ? orderedSets : plannedNonWarmupSets
        }

        return fallbackSets.compactMap { set -> String? in
            guard let exerciseName = set.exercise?.name,
                  let normalizedName = normalizedSummaryExerciseName(exerciseName)
            else {
                return nil
            }

            return seenExerciseNames.insert(normalizedName.key).inserted
                ? normalizedName.display
                : nil
        }
    }

    private func summarySetCount() -> Int {
        visibleSetCount
    }

    private func summaryWorkFallbackLine() -> String {
        if hasLoggedWarmupOnly {
            return "Work: Warm-up sets only"
        }

        if isCompleted {
            return "Work: No sets logged"
        }

        if sets.isEmpty {
            return "Work: Not started"
        }

        return "Work: Not logged yet"
    }

    // Generate workout summary
    func generateFormattedSummary() -> String {
        let summaryExerciseNames = summaryExerciseNamesInOrder()
        let exerciseList = summaryExerciseNames.isEmpty
            ? "None"
            : summaryExerciseNames.joined(separator: ", ")
        
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short
        let dateString = dateFormatter.string(from: date)
        
        let summaryWorkoutName = normalizedSummaryWorkoutName()

        var summary = "\(summaryWorkoutName) - \(dateString)\n"

        if let templateOriginLine = formattedSummaryTemplateOriginLine() {
            summary += "\(templateOriginLine)\n"
        }

        summary += "Exercises: \(exerciseList)\n"
        summary += "Sets: \(summarySetCount())\n"

        let safeDuration = duration.isFinite ? max(0, duration) : 0
        if isCompleted, safeDuration > 0 {
            summary += "Duration: \(formattedDurationForSummary())\n"
        }

        if totalVolume > 0 {
            summary += "Total Volume: \(formattedTotalVolume())\n"

            if totalBodyweightReps > 0 {
                summary += "Bodyweight Reps: \(formattedTotalBodyweightReps())\n"
            }
        } else if totalBodyweightReps > 0 {
            summary += "Total Reps: \(formattedTotalBodyweightReps())\n"
        } else {
            summary += "\(summaryWorkFallbackLine())\n"
        }
        
        if let normalizedNotes = normalizedSummaryNotes() {
            summary += "Notes: \(normalizedNotes)"
        }
        
        return summary
    }
}
