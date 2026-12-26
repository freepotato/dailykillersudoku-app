import Foundation

@main
struct InputTests {
    static func main() {
        let count = 9
        func fresh() -> Progress { Progress(count: count) }
        func bit(_ d: Int) -> UInt16 { UInt16(1) << UInt16(d - 1) }

        // A lone candidate is stored as a full-size value and rendered big.
        var p = fresh()
        precondition(DigitInput.apply(5, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 5 && p.notes[0] == 0, "First key must be a big value")
        precondition(DigitInput.apply(5, to: &p, editable: [0]) == true, "Pressing the lone digit toggles it off")
        precondition(p.values[0] == 0 && p.notes[0] == 0, "Cell must clear when its only candidate is removed")

        // Adding another digit demotes the value into small candidate notes.
        precondition(DigitInput.apply(5, to: &p, editable: [0]) == true)
        precondition(DigitInput.apply(6, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 0 && p.notes[0] == bit(5) | bit(6), "Expected candidates 5 and 6")

        // Adding and removing candidates never overwrites the others.
        precondition(DigitInput.apply(7, to: &p, editable: [0]) == true)
        precondition(DigitInput.apply(8, to: &p, editable: [0]) == true)
        precondition(DigitInput.apply(9, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 0 && p.notes[0] == bit(5) | bit(6) | bit(7) | bit(8) | bit(9))
        precondition(DigitInput.apply(6, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 0 && p.notes[0] == bit(5) | bit(7) | bit(8) | bit(9),
                     "Removing a candidate must leave the rest intact")
        // Reducing back to one candidate promotes it back to a big value.
        precondition(DigitInput.apply(7, to: &p, editable: [0]) == true)
        precondition(DigitInput.apply(8, to: &p, editable: [0]) == true)
        precondition(DigitInput.apply(9, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 5 && p.notes[0] == 0, "Lone candidate must become a big value")

        // Toggling the big value's digit clears it instead of replacing it.
        precondition(DigitInput.apply(5, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 0 && p.notes[0] == 0)
        precondition(DigitInput.apply(3, to: &p, editable: [0]) == true)
        precondition(p.values[0] == 3 && p.notes[0] == 0, "Pressing a different digit adds it as a candidate")

        // Each cell in a multi-cell selection toggles independently.
        p = fresh()
        p.values[0] = 3; p.notes[1] = bit(1) | bit(2)
        precondition(DigitInput.apply(3, to: &p, editable: [0, 1, 2]) == true)
        precondition(p.values[0] == 0 && p.notes[0] == 0, "Cell holding only 3 clears")
        precondition(p.values[1] == 0 && p.notes[1] == bit(1) | bit(2) | bit(3))
        precondition(p.values[2] == 3 && p.notes[2] == 0, "Empty cell gets 3 as a big value")

        precondition(DigitInput.apply(1, to: &p, editable: []) == false)
        print("InputTests: 18 assertions passed")
    }
}
