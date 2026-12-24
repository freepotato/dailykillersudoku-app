import Foundation

@main
struct InputTests {
    static func main() {
        let count = 9
        func fresh() -> Progress { Progress(count: count) }
        func bit(_ d: Int) -> UInt16 { UInt16(1) << UInt16(d - 1) }

        // First key overwrites an existing big value (no toggle / no demotion).
        var p = fresh()
        p.values[0] = 5
        precondition(DigitInput.apply(7, to: &p, editable: [0], autoNotes: false) == true)
        precondition(p.values[0] == 7 && p.notes[0] == 0, "First key must overwrite the big value")
        precondition(DigitInput.apply(7, to: &p, editable: [0], autoNotes: false) == false, "Re-pressing the same key is a no-op")

        // Next different key implicitly enters auto-notes: the big value is
        // demoted into notes and the new candidate is added.
        precondition(DigitInput.apply(3, to: &p, editable: [0], autoNotes: true) == true)
        precondition(p.values[0] == 0 && p.notes[0] == bit(3) | bit(7), "Expected candidates 3 and 7")
        // Candidates accumulate; pressing an existing candidate never removes it.
        precondition(DigitInput.apply(3, to: &p, editable: [0], autoNotes: true) == false)
        precondition(p.notes[0] == bit(3) | bit(7), "Notes must never toggle off")
        precondition(DigitInput.apply(8, to: &p, editable: [0], autoNotes: true) == true)
        precondition(p.values[0] == 0 && p.notes[0] == bit(3) | bit(7) | bit(8))

        // Entering a full-size value clears all notes on the cell.
        p = fresh()
        p.notes[0] = bit(2) | bit(6)
        precondition(DigitInput.apply(9, to: &p, editable: [0], autoNotes: false) == true)
        precondition(p.values[0] == 9 && p.notes[0] == 0)

        // Multi-cell selection follows the same rule: first key writes full-size
        // values to every cell, subsequent keys turn them into accumulated notes.
        p = fresh()
        p.values[0] = 3; p.notes[1] = bit(1)
        precondition(DigitInput.apply(4, to: &p, editable: [0, 1, 2], autoNotes: false) == true)
        precondition((0..<3).allSatisfy { p.values[$0] == 4 && p.notes[$0] == 0 },
                     "Multi-cell first key must not be small")
        precondition(DigitInput.apply(6, to: &p, editable: [0, 1, 2], autoNotes: true) == true)
        precondition((0..<3).allSatisfy { p.values[$0] == 0 && p.notes[$0] == bit(4) | bit(6) },
                     "Multi-cell auto-notes must accumulate")

        precondition(DigitInput.apply(1, to: &p, editable: [], autoNotes: false) == false)
        print("InputTests: 11 assertions passed")
    }
}
