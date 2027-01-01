//
//  WorkoutTemplate.swift
//  RPT
//
//  Created by Michael Moore on 4/28/25.
//

import Foundation
import SwiftData

private enum TemplateTextFormatter {
    static func collapsed(_ raw: String) -> String? {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsed.isEmpty else {
            return nil
        }

        return collapsed
    }
}

@Model
final class WorkoutTemplate: Identifiable {
    @Attribute(.unique) var id: String
    var name: String
    var exercises: [TemplateExercise]
    var notes: String

    static func normalizedDisplayName(_ raw: String) -> String {
        let collapsedName = TemplateTextFormatter.collapsed(raw) ?? "Template"
        return String(collapsedName.prefix(80))
    }

    static func normalizedDisplayNotes(_ raw: String) -> String? {
        TemplateTextFormatter.collapsed(raw)
    }
    
    init(id: String = UUID().uuidString, name: String, exercises: [TemplateExercise] = [], notes: String = "") {
        self.id = id
        self.name = Self.normalizedDisplayName(name)
        self.exercises = exercises
        self.notes = Self.normalizedDisplayNotes(notes) ?? ""
    }
}

// These are not SwiftData models but structs that will be encoded/decoded
struct TemplateExercise: Codable, Hashable, Identifiable {
    var id = UUID()
    var exerciseName: String
    var suggestedSets: Int
    var repRanges: [TemplateRepRange]
    var notes: String

    static func normalizedDisplayName(_ raw: String) -> String {
        let collapsedName = TemplateTextFormatter.collapsed(raw) ?? "Exercise"
        return String(collapsedName.prefix(80))
    }

    static func normalizedDisplayNotes(_ raw: String) -> String? {
        TemplateTextFormatter.collapsed(raw)
    }

    static func normalizedRepRanges(for suggestedSets: Int, from repRanges: [TemplateRepRange]) -> [TemplateRepRange] {
        let normalizedSets = max(0, suggestedSets)

        guard normalizedSets > 0 else {
            return []
        }

        var filteredRanges = repRanges.filter { $0.setNumber <= normalizedSets }

        for setNum in 1...normalizedSets where !filteredRanges.contains(where: { $0.setNumber == setNum }) {
            let percentageOfFirstSet = setNum == 1 ? 1.0 : max(1.0 - (Double(setNum - 1) * 0.1), 0.5)
            let baseMinReps = 6 + ((setNum - 1) * 2)
            let baseMaxReps = 8 + ((setNum - 1) * 2)

            filteredRanges.append(TemplateRepRange(
                setNumber: setNum,
                minReps: min(baseMinReps, 15),
                maxReps: min(baseMaxReps, 20),
                percentageOfFirstSet: percentageOfFirstSet
            ))
        }

        return filteredRanges.sorted(by: { $0.setNumber < $1.setNumber })
    }

    // Custom initializer to ensure suggestedSets and repRanges are in sync
    init(id: UUID = UUID(), exerciseName: String, suggestedSets: Int = 3, repRanges: [TemplateRepRange] = [], notes: String = "") {
        let normalizedSets = max(0, suggestedSets)
        self.id = id
        self.exerciseName = Self.normalizedDisplayName(exerciseName)
        self.suggestedSets = normalizedSets
        self.notes = Self.normalizedDisplayNotes(notes) ?? ""

        self.repRanges = Self.normalizedRepRanges(for: normalizedSets, from: repRanges)
    }
    
    static func == (lhs: TemplateExercise, rhs: TemplateExercise) -> Bool {
        lhs.id == rhs.id
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct TemplateRepRange: Codable, Hashable {
    var setNumber: Int
    var minReps: Int
    var maxReps: Int
    var percentageOfFirstSet: Double? // For RPT calculations
}

extension TemplateRepRange {
    /// The most reps the template editor offers for an ordinary range.
    static let standardEditableRepLimit = 30

    /// The most reps the editor should offer for `ranges`. A template saved
    /// from a workout keeps whatever was logged, which can be well above
    /// the standard limit, so the limit stretches to hold those values.
    /// Work it out once when editing starts, so that stepping a value down
    /// does not lower the ceiling with it.
    static func editableRepLimit(for ranges: [TemplateRepRange]) -> Int {
        ranges.reduce(standardEditableRepLimit) { limit, range in
            max(limit, range.minReps, range.maxReps)
        }
    }

    /// Bounds for editing `minReps`. Always a valid range.
    static func editableMinReps(limit: Int) -> ClosedRange<Int> {
        1...max(1, limit)
    }

    /// Bounds for editing `maxReps`. Always a valid range, whatever
    /// `minReps` holds: building an inverted `ClosedRange` traps.
    func editableMaxReps(limit: Int) -> ClosedRange<Int> {
        let lowerBound = max(1, minReps)
        return lowerBound...max(lowerBound, limit)
    }
}
