import Foundation
import Testing
@testable import FennecKit

/// The trainer's slice of a text (fennec_trainer/export.py `_slice`) on texts the trainer computed: the same vectors are
/// pinned in fennec-trainer's tests/test_export.py, so a change to the rule on either side breaks a test.
let trainerSlices: [(text: String, normalized: String, slice: TrainerSlice)] = [
    ("Please book the physio for Thursday at 10 am.", "please book the physio for thursday at 10 am", .train),
    ("  Can't   we MEET at   the café, Zoë?  ", "can not we meet at the cafe zoe", .train),
    ("I'd been waiting since twenty twenty-one; it's twenty five dollars and fifty cents.", "i had been waiting since 2021 it is $25.50", .train),
    ("Call me on one oh one double five, extension three hundred and twelve.", "call me on 10155 extension 312", .train),
    ("The colour of the aeroplane was grey (mostly) [inaudible] um, really.", "the color of the airplane was gray mostly really", .train),
    ("getUserById returns IDisposable; OOMKilled CPUs.", "get user by id returns i disposable oom killed cpus", .train),
    ("Mr. Smith & Dr. Jones paid $1,250.75 — about 3.5% more.", "mister smith doctor jones paid $1250.75 about 3.5% more", .train),
    ("It costs two and a half million pounds, or 2.5 million.", "it costs £2500000 or 2500000", .train),
    ("the 1960s, the 21st, the twenty first and the seventy-fourth", "the 1960s the 21st the 21st and the 74th", .train),
    ("Straße, Łódź, Æsir, œuvre and naïve façade", "strasse lodz aesir oeuvre and naive facade", .dev),
    ("minus five degrees plus or minus ten per cent, one hundred percent", "-5 degrees plus or -10% 100%", .train),
    ("We're gonna wanna see y'all at St. Mary's at a quarter past two.", "we are going to want to see you all at saint mary is at a quarter past 2", .train),
    ("point five, three point one four, triple seven, zero zero seven", ".53.14777007", .train),
    ("He ran ninety nine miles in the nineteen eighties, then the 80s.", "he ran 99 miles in the 1980s then the 80s", .train),
    ("uh hmm mm the end. Fin...", "the end fin .", .train),
    ("Ones and twos, sixes and sevens, the first, second and third.", "ones and 2s 6s and 7s the 1st 2nd and 3rd", .train),
    ("a billion trillion quadrillion and three, one decillion two", "a 10000000031000000000000000000000000000000002", .train),
    ("$0.07 and $2 and 7 cents and five pounds and three pence", "¢7 and $2.07 and £5 and 3 pence", .train),
    ("nine hundred ninety nine thousand nine hundred ninety nine", "999999", .train),
    ("twenty three hundred, eleven hundred, one hundred and fifth, two thousandths", "43105th 2 thousandths", .train),
    ("seven point zero zero, 007 and 1.0 and 1.50 and 1.2.3", "7.00 7 and one and one.50 and one.2.3", .train),
    ("Room ٣٤ at 5pm on the 3rd, it's 10:30 a.m. o'clock", "room 34 at 5 pm on the 3rd it is 10 30 a m 0 clock", .heldout),
    ("", "", .train),
    ("ﬁne ½ ² x² — “quoted” ‘text’ …", "fine one 2 2 x 2 quoted text ..", .train),
    ("Note number 1: send the report to Ana.", "note number one send the report to ana", .heldout),
    ("Η ΟΔΟΣ, ὈΔΥΣΣΕΎΣ ΣΑΣ", "η οδος οδυσσευς σας", .train),
    ("seed 1 new\u{C9}tat", "seed one newetat", .train),
    ("seed 1 newE\u{301}tat", "seed one new etat", .heldout)
]

@Test func theTrainersSliceOfATextIsMirroredExactly() {
    for (text, normalized, slice) in trainerSlices {
        #expect(TrainerText.normalize(text) == normalized, "\(text)")
        #expect(TrainerSlice(text: text) == slice, "\(text)")
    }
}

@Test func theRuleIsTrustedOnlyOnTextsEveryUnicodeVersionAgreesOn() {
    // Python 3.12 keeps U+1FAE9 as a letter-like symbol where macOS removes it: such a text is never sliced.
    #expect(TrainerSlice.of("seed 0 \u{1FAE9}") == nil)
    #expect(TrainerSlice.of("Room \u{663}\u{664}") == nil && TrainerSlice.of("\u{3A3}") == nil)
    #expect(TrainerSlice.of("Note number 1: send the report to Ana.") == .heldout && TrainerSlice.of("Straße, naïve – “quoted” 5€") != nil)
    // NFC and NFD are one Swift String but two texts to the trainer.
    let nfc = "seed 1 new\u{C9}tat", nfd = "seed 1 newE\u{301}tat"
    #expect(nfc == nfd && Data(nfc.utf8) != Data(nfd.utf8))
    #expect(TrainerSlice.of(nfc) == .train && TrainerSlice.of(nfd) == .heldout)
}
