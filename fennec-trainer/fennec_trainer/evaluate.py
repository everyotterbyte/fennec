"""Text normalization for scoring dev and held-out takes."""

from __future__ import annotations

import re
import warnings

# The package's compiled regex emits a one-time SyntaxWarning (invalid `\X`
# escape in a docstring/comment, not our code) -- harmless, so it's silenced
# at the import site rather than worked around.
with warnings.catch_warnings():
    warnings.simplefilter("ignore", SyntaxWarning)
    from whisper_normalizer.english import EnglishTextNormalizer

# camelCase/PascalCase word boundaries: "getUserById" -> "get User By Id",
# "IDisposable" -> "I Disposable", "OOMKilled" -> "OOM Killed" ("CPUs" stays whole).
_CAMEL_BOUNDARY_RE = re.compile(r"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z]{2,})")

_english_normalizer = EnglishTextNormalizer()


def normalize(text: str) -> str:
    """Whisper's English text normalizer, plus splitting camelCase identifiers
    into words.

    `EnglishTextNormalizer` (the `whisper-normalizer` package, same one the
    Open ASR Leaderboard uses) lowercases, strips punctuation, joins spelled-
    out number runs into digits ("eighty eighty" -> "8080", "five twelve" ->
    "512", "forty two" -> "42"), and standardizes spelling/fillers along the
    way.
    """
    # Whisper's normalizer deletes anything in parentheses (meant for "(laughs)"
    # annotations), which would drop real words like "(a) roll back".
    text = _CAMEL_BOUNDARY_RE.sub(" ", text.replace("(", " ").replace(")", " "))
    return " ".join(_english_normalizer(text).split())
