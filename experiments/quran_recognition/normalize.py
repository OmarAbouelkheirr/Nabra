"""Deterministic, idempotent Arabic Quran text normalization.

Maintains two levels:
- Strict normalization: removes tashkeel, Quranic annotation marks, tatweel,
  punctuation, digits, and zero-width characters; folds orthographic variants
  to the 29-letter Uthmani alphabet emitted by quran-asr models.
- Relaxed skeleton: strips alif and hamza for secondary spelling-tolerant
  comparison (e.g. Uthmani vs Imla'i alif differences).
"""
from __future__ import annotations

import unicodedata

# Exact 29 Arabic letters used by Abdou/quran-asr-{small,tiny}
ALLOWED_LETTERS = frozenset("ءابتثجحخدذرزسشصضطظعغفقكلمنهوي")

_FOLD_MAP: dict[str, str] = {
    "أ": "ا",
    "إ": "ا",
    "آ": "ا",
    "ٱ": "ا",
    "ٲ": "ا",
    "ٳ": "ا",
    "ى": "ي",
    "ئ": "ي",
    "ے": "ي",
    "ی": "ي",
    "ؤ": "و",
    "ة": "ه",
    "ک": "ك",
    "گ": "ك",
    "پ": "ب",
    "چ": "ج",
    "ژ": "ز",
    "ڤ": "ف",
}


def _is_ignorable_mark(ch: str) -> bool:
    o = ord(ch)
    return (
        0x0610 <= o <= 0x061A
        or 0x064B <= o <= 0x065F
        or o == 0x0670
        or 0x06D6 <= o <= 0x06ED
        or 0x08D3 <= o <= 0x08FF
        or o in (0x0640, 0x06DE, 0x06E9, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0xFEFF)
        or 0x0660 <= o <= 0x0669
        or 0x06F0 <= o <= 0x06F9
        or ch.isdigit()
    )


def normalize_word(word: str) -> str:
    """Normalize a single Arabic word to the 29-letter alphabet."""
    text = unicodedata.normalize("NFC", word)
    out: list[str] = []
    for ch in text:
        if _is_ignorable_mark(ch):
            continue
        mapped = _FOLD_MAP.get(ch, ch)
        if mapped in ALLOWED_LETTERS:
            out.append(mapped)
    return "".join(out)


def normalize_strict(text: str) -> str:
    """Strict normalization matching the Quran ASR model's 29-letter vocabulary.

    Deterministic and idempotent: normalize_strict(normalize_strict(x)) == normalize_strict(x).
    """
    if not text:
        return ""
    cleaned = text.replace("▁", " ").replace("\u00a0", " ")
    words: list[str] = []
    for raw in cleaned.split():
        w = normalize_word(raw)
        if not w:
            continue
        # Uthmani source text occasionally splits a lone alif/ya after open tanween.
        if w in ("ا", "ي") and words:
            words[-1] += w
        else:
            words.append(w)
    return " ".join(words)


def normalize_tokens(text: str) -> list[str]:
    """Return strict-normalized word tokens."""
    norm = normalize_strict(text)
    return norm.split() if norm else []


def skeleton_word(word: str) -> str:
    """Relaxed orthographic skeleton (drops alif and hamza for Uthmani/Imla'i tolerance)."""
    return word.replace("ا", "").replace("ء", "")


def normalize_relaxed(text: str) -> str:
    """Relaxed normalization for fallback comparison."""
    return " ".join(skeleton_word(w) for w in normalize_tokens(text) if skeleton_word(w))
