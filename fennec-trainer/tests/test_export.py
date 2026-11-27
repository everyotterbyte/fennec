"""Reading a Fennec training export and selecting its takes (fennec_trainer/export.py)."""

import io
import json
import math

import numpy as np
import pytest
import soundfile as sf

from fennec_trainer import evaluate, export

from .conftest import distinct_texts, write_export


def test_takes_are_the_dictations_and_say_it_again_clips_with_their_corrected_text(tmp_path):
    root = write_export(tmp_path / "export", [
        {"text": "Corrected reference.", "respeaks": ["Replacement words", ""]},
        {"text": "Silent take.", "silent": True},
        {"text": "Never processed.", "processed": False},
    ])
    takes, skipped = export.read(root)
    assert [(t["id"], t["text"]) for t in takes] == [("d0", "Corrected reference."), ("d0-respeak-1", "Replacement words")]
    assert skipped == {"silent": 1, "no_processed_audio": 1}  # and the clip with nothing inserted is not a take at all
    info = sf.info(io.BytesIO(takes[0]["wav"]))
    assert (info.samplerate, info.channels, info.subtype) == (16000, 1, "PCM_16")
    assert export.fingerprint(root) == export.fingerprint(tmp_path / "export/.")


@pytest.mark.parametrize("problem", ["escape", "missing", "empty_reference", "duplicate", "format"])
def test_a_broken_export_is_refused_whole(tmp_path, problem):
    root = write_export(tmp_path / "export", [{"text": "First."}, {"text": "Second."}])
    manifest = json.loads((root / "manifest.json").read_text())
    entry = manifest["dictations"][1]
    if problem == "escape":
        entry["processed_audio"] = "audio/../../outside.wav"
    elif problem == "missing":
        entry["processed_audio"] = "audio/missing.wav"
    elif problem == "empty_reference":
        entry["final_text"] = " "
    elif problem == "duplicate":
        entry["id"] = "d0"
    else:
        manifest["format"] = 2
    (root / "manifest.json").write_text(json.dumps(manifest))
    with pytest.raises((OSError, ValueError, RuntimeError)):
        export.read(root)


def test_the_16_khz_conversion_band_limits_instead_of_aliasing():
    # A 10 kHz tone is above the new 8 kHz Nyquist frequency; a proper
    # resampler filters it away instead of folding it back down as false
    # sound. A 1 kHz tone keeps its level.
    t = np.arange(24000) / 48000
    for freq, rms in ((10000, 0.0), (1000, 0.5 / math.sqrt(2))):
        tone = (0.5 * np.sin(2 * np.pi * freq * t)).astype("float32")[:, None]
        out, sr = sf.read(io.BytesIO(export._to_16k(tone, 48000)), dtype="float64")
        assert sr == 16000
        assert np.sqrt(np.mean(out ** 2)) == pytest.approx(rms, abs=0.01)


def test_each_text_always_lands_in_the_same_slice():
    assert export._slice("Hello, world!") == export._slice("hello world")
    slices = [export._slice(t) for t in distinct_texts(400)]
    assert 20 < slices.count("dev") < 60 and 20 < slices.count("heldout") < 60


def test_prepare_splits_every_take_once_and_keeps_near_duplicates_out_of_training(monkeypatch):
    texts = ["Dev words here.", "Held-out words here.", "Held out words here!", "Dev word here", "Something else entirely."]
    slices = {"dev words here": "dev", "held-out words here": "heldout"}
    monkeypatch.setattr(export, "_slice", lambda text: slices.get(text.lower().rstrip(".!"), "train"))
    train, dev, heldout, near = export.prepare([{"id": i, "text": t} for i, t in enumerate(texts)])
    assert [t["id"] for t in dev] == [0] and [t["id"] for t in heldout] == [1]
    # "Held out words here!" and "Dev word here" closely resemble the held-out and dev texts.
    assert [t["id"] for t in train] == [4] and near == 2


def test_prepare_needs_takes_in_every_slice(monkeypatch):
    monkeypatch.setattr(export, "_slice", lambda text: "train")
    with pytest.raises(ValueError, match="Too few usable takes"):
        export.prepare([{"id": i, "text": t} for i, t in enumerate(distinct_texts(5))])


# The slice of a text, pinned: Fennec mirrors `_slice` and `evaluate.normalize` (fennec-mac's
# TrainerSplit.swift) and pins the same vectors in TrainerSliceTests.swift, so changing the rule on
# either side breaks a test. Change both together.
SLICE_VECTORS = [
    ("Please book the physio for Thursday at 10 am.", "please book the physio for thursday at 10 am", "train"),
    ("  Can't   we MEET at   the café, Zoë?  ", "can not we meet at the cafe zoe", "train"),
    ("I'd been waiting since twenty twenty-one; it's twenty five dollars and fifty cents.", "i had been waiting since 2021 it is $25.50", "train"),
    ("Call me on one oh one double five, extension three hundred and twelve.", "call me on 10155 extension 312", "train"),
    ("The colour of the aeroplane was grey (mostly) [inaudible] um, really.", "the color of the airplane was gray mostly really", "train"),
    ("getUserById returns IDisposable; OOMKilled CPUs.", "get user by id returns i disposable oom killed cpus", "train"),
    ("Mr. Smith & Dr. Jones paid $1,250.75 — about 3.5% more.", "mister smith doctor jones paid $1250.75 about 3.5% more", "train"),
    ("It costs two and a half million pounds, or 2.5 million.", "it costs £2500000 or 2500000", "train"),
    ("the 1960s, the 21st, the twenty first and the seventy-fourth", "the 1960s the 21st the 21st and the 74th", "train"),
    ("Straße, Łódź, Æsir, œuvre and naïve façade", "strasse lodz aesir oeuvre and naive facade", "dev"),
    ("minus five degrees plus or minus ten per cent, one hundred percent", "-5 degrees plus or -10% 100%", "train"),
    ("We're gonna wanna see y'all at St. Mary's at a quarter past two.", "we are going to want to see you all at saint mary is at a quarter past 2", "train"),
    ("point five, three point one four, triple seven, zero zero seven", ".53.14777007", "train"),
    ("He ran ninety nine miles in the nineteen eighties, then the 80s.", "he ran 99 miles in the 1980s then the 80s", "train"),
    ("uh hmm mm the end. Fin...", "the end fin .", "train"),
    ("Ones and twos, sixes and sevens, the first, second and third.", "ones and 2s 6s and 7s the 1st 2nd and 3rd", "train"),
    ("a billion trillion quadrillion and three, one decillion two", "a 10000000031000000000000000000000000000000002", "train"),
    ("$0.07 and $2 and 7 cents and five pounds and three pence", "¢7 and $2.07 and £5 and 3 pence", "train"),
    ("nine hundred ninety nine thousand nine hundred ninety nine", "999999", "train"),
    ("twenty three hundred, eleven hundred, one hundred and fifth, two thousandths", "43105th 2 thousandths", "train"),
    ("seven point zero zero, 007 and 1.0 and 1.50 and 1.2.3", "7.00 7 and one and one.50 and one.2.3", "train"),
    ("Room ٣٤ at 5pm on the 3rd, it's 10:30 a.m. o'clock", "room 34 at 5 pm on the 3rd it is 10 30 a m 0 clock", "heldout"),
    ("", "", "train"),
    ("ﬁne ½ ² x² — “quoted” ‘text’ …", "fine one 2 2 x 2 quoted text ..", "train"),
    ("Note number 1: send the report to Ana.", "note number one send the report to ana", "heldout"),
    ("Η ΟΔΟΣ, ὈΔΥΣΣΕΎΣ ΣΑΣ", "η οδος οδυσσευς σας", "train"),
    ("seed 1 new\u00c9tat", "seed one newetat", "train"),
    ("seed 1 newE\u0301tat", "seed one new etat", "heldout"),
]


@pytest.mark.parametrize("text, normalized, slice_", SLICE_VECTORS)
def test_the_slice_of_a_text_is_pinned_for_fennec(text, normalized, slice_):
    assert evaluate.normalize(text) == normalized
    assert export._slice(text) == slice_
