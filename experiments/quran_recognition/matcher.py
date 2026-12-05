"""Sequence-aware offline Quran passage matching engine.

Architecture:
1. Flat ordered Quran token corpus with global token -> (surah, ayah, word_idx).
2. Lightweight inverted index (word unigrams + bigrams + IDF weights + char trigrams).
3. Mujawwad consecutive repetition collapsing & Isti'adha/Basmala handling.
4. Candidate window retrieval with anchor voting.
5. Local sequence alignment (Smith-Waterman at word level with char & skeleton similarity).
6. Ayah range mapping, partial-ayah detection, cross-surah splitting, ambiguity & rejection.
"""
from __future__ import annotations

import json
import math
import time
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path

from normalize import normalize_strict, normalize_tokens, normalize_word, skeleton_word

ISTIADHA_TOKENS = normalize_tokens("أعوذ بالله من الشيطان الرجيم")
BASMALA_TOKENS = normalize_tokens("بسم الله الرحمن الرحيم")


@dataclass(frozen=True)
class TokenEntry:
    global_idx: int
    surah: int
    ayah: int
    word_idx: int
    norm: str
    skel: str


@dataclass
class QuranPassage:
    surah_number: int
    surah_name: str
    start_ayah: int
    end_ayah: int
    starts_mid_ayah: bool
    ends_mid_ayah: bool
    canonical_ayahs: list[dict[str, object]]
    first_token_idx: int
    last_token_idx: int
    score: float


@dataclass
class MatchResult:
    status: str  # recognized | partial | ambiguous | not_recognized | insufficient_audio
    passages: list[QuranPassage] = field(default_factory=list)
    alternatives: list[QuranPassage] = field(default_factory=list)
    match_score: float = 0.0
    second_best_score: float = 0.0
    matched_words: int = 0
    query_words: int = 0
    char_similarity: float = 0.0
    matching_latency_ms: float = 0.0
    normalized_transcript: str = ""
    failure_reason: str | None = None


def levenshtein(a: str, b: str) -> int:
    if a == b:
        return 0
    la, lb = len(a), len(b)
    if la == 0:
        return lb
    if lb == 0:
        return la
    if la < lb:
        a, b = b, a
        la, lb = lb, la
    prev = list(range(lb + 1))
    for i, ca in enumerate(a, start=1):
        cur = [i] + [0] * lb
        for j, cb in enumerate(b, start=1):
            cost = 0 if ca == cb else 1
            cur[j] = min(cur[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost)
        prev = cur
    return prev[lb]


def char_sim(a: str, b: str) -> float:
    if a == b:
        return 1.0
    mx = max(len(a), len(b))
    if mx == 0:
        return 0.0
    return 1.0 - (levenshtein(a, b) / mx)


def word_sim(qw: str, q_skel: str, cw: str, c_skel: str) -> float:
    if qw == cw:
        return 1.0
    s = char_sim(qw, cw)
    if s >= 0.72:
        return s
    if q_skel and c_skel and q_skel == c_skel:
        return 0.90
    if q_skel and c_skel:
        ss = char_sim(q_skel, c_skel)
        if ss >= 0.80:
            return max(s, ss * 0.88)
    return s


def collapse_repetitions(tokens: list[str]) -> list[str]:
    """Collapse consecutive repeated phrases (1..6 words) common in Mujawwad recitation."""
    if len(tokens) < 2:
        return list(tokens)
    out = list(tokens)
    changed = True
    while changed:
        changed = False
        for n in range(6, 0, -1):
            i = 0
            nxt: list[str] = []
            while i < len(out):
                if i + 2 * n <= len(out):
                    a = out[i : i + n]
                    b = out[i + n : i + 2 * n]
                    matches = sum(1 for x, y in zip(a, b) if char_sim(x, y) >= 0.82)
                    if matches == n:
                        nxt.extend(a)
                        i += 2 * n
                        changed = True
                        continue
                nxt.append(out[i])
                i += 1
            out = nxt
    return out


def strip_leading_phrase(tokens: list[str], phrase: list[str], min_sim: float = 0.72) -> tuple[list[str], bool]:
    """Strip an introductory phrase (Isti'adha or Basmala) if present at the start."""
    n = len(phrase)
    if len(tokens) < n:
        return tokens, False
    head = " ".join(tokens[:n])
    target = " ".join(phrase)
    if char_sim(head, target) >= min_sim:
        return tokens[n:], True
    return tokens, False


class QuranMatcher:
    def __init__(self, dataset_path: Path | str) -> None:
        raw = json.loads(Path(dataset_path).read_text(encoding="utf-8"))
        self.metadata = raw.get("metadata", {})
        self.surah_names: dict[int, str] = {}
        self.ayah_texts: dict[tuple[int, int], str] = {}
        self.tokens: list[TokenEntry] = []
        self.ayah_first_token: dict[tuple[int, int], int] = {}
        self.ayah_last_token: dict[tuple[int, int], int] = {}

        for surah in raw["surahs"]:
            s_id = int(surah["id"])
            self.surah_names[s_id] = str(surah["name_ar"])
            for ayah in surah["ayahs"]:
                a_num = int(ayah["number"])
                text = str(ayah["text"])
                key = (s_id, a_num)
                self.ayah_texts[key] = text
                norm_words = normalize_tokens(text)
                first_idx = len(self.tokens)
                for w_idx, nw in enumerate(norm_words):
                    g_idx = len(self.tokens)
                    self.tokens.append(
                        TokenEntry(
                            global_idx=g_idx,
                            surah=s_id,
                            ayah=a_num,
                            word_idx=w_idx,
                            norm=nw,
                            skel=skeleton_word(nw),
                        )
                    )
                last_idx = len(self.tokens) - 1
                self.ayah_first_token[key] = first_idx
                self.ayah_last_token[key] = last_idx

        self.total_tokens = len(self.tokens)
        self.word_postings: dict[str, list[int]] = defaultdict(list)
        self.bigram_postings: dict[tuple[str, str], list[int]] = defaultdict(list)
        self.trigram_char_postings: dict[str, list[int]] = defaultdict(list)

        for i, tok in enumerate(self.tokens):
            self.word_postings[tok.norm].append(i)
            if i + 1 < self.total_tokens:
                self.bigram_postings[(tok.norm, self.tokens[i + 1].norm)].append(i)
            if len(tok.norm) >= 3:
                seen_tri: set[str] = set()
                for c_idx in range(len(tok.norm) - 2):
                    tri = tok.norm[c_idx : c_idx + 3]
                    if tri not in seen_tri:
                        seen_tri.add(tri)
                        self.trigram_char_postings[tri].append(i)

        self.word_idf: dict[str, float] = {
            w: math.log((self.total_tokens + 1.0) / (len(pos) + 1.0))
            for w, pos in self.word_postings.items()
        }

    def match(
        self,
        transcript: str,
        *,
        audio_duration_sec: float | None = None,
        min_score: float = 0.62,
        min_char_sim: float = 0.65,
        min_matched_words: int = 2,
        min_matched_chars: int = 8,
        ambiguity_margin: float = 0.045,
    ) -> MatchResult:
        t0 = time.perf_counter()
        norm_full = normalize_strict(transcript)
        raw_tokens = norm_full.split() if norm_full else []

        if not raw_tokens:
            status = "insufficient_audio" if (audio_duration_sec is not None and audio_duration_sec < 2.0) else "not_recognized"
            return MatchResult(
                status=status,
                matching_latency_ms=(time.perf_counter() - t0) * 1000.0,
                normalized_transcript=norm_full,
                failure_reason="empty_transcript",
            )

        # Strip Isti'adha if present at start
        tokens, _ = strip_leading_phrase(raw_tokens, ISTIADHA_TOKENS)
        tokens = collapse_repetitions(tokens)

        if len(tokens) < 2 and len("".join(tokens)) < min_matched_chars:
            status = "insufficient_audio" if (audio_duration_sec is not None and audio_duration_sec < 2.5) else "not_recognized"
            return MatchResult(
                status=status,
                query_words=len(tokens),
                matching_latency_ms=(time.perf_counter() - t0) * 1000.0,
                normalized_transcript=" ".join(tokens),
                failure_reason="too_short",
            )

        # Handle introductory Basmala: if followed by >= 3 words, evaluate both
        # with and without Basmala so Surah 2..114 recitations don't snap to Al-Fatihah 1:1.
        without_basmala, had_basmala = strip_leading_phrase(tokens, BASMALA_TOKENS)
        if had_basmala and len(without_basmala) >= 3:
            res_stripped = self._search_tokens(
                without_basmala,
                min_score=min_score,
                min_char_sim=min_char_sim,
                min_matched_words=min_matched_words,
                min_matched_chars=min_matched_chars,
                ambiguity_margin=ambiguity_margin,
            )
            if (
                res_stripped.status in ("recognized", "partial")
                and res_stripped.passages
                and not (res_stripped.passages[0].surah_number == 1 and res_stripped.passages[0].start_ayah == 2)
            ):
                res_stripped.matching_latency_ms = (time.perf_counter() - t0) * 1000.0
                return res_stripped

        res = self._search_tokens(
            tokens,
            min_score=min_score,
            min_char_sim=min_char_sim,
            min_matched_words=min_matched_words,
            min_matched_chars=min_matched_chars,
            ambiguity_margin=ambiguity_margin,
        )
        res.matching_latency_ms = (time.perf_counter() - t0) * 1000.0
        return res

    def _retrieve_candidates(self, q_tokens: list[str], top_k: int = 24) -> list[tuple[int, int]]:
        """Return non-overlapping (win_start, win_end) candidate windows in the corpus."""
        m = len(q_tokens)
        bin_size = 8
        votes: dict[int, float] = defaultdict(float)

        # 1. Word bigrams (highest precision anchors)
        for i in range(m - 1):
            bg = (q_tokens[i], q_tokens[i + 1])
            postings = self.bigram_postings.get(bg)
            if postings and len(postings) <= 300:
                w = 3.0 * (self.word_idf.get(bg[0], 2.0) + self.word_idf.get(bg[1], 2.0))
                for pos in postings:
                    anchor = (pos - i) // bin_size
                    votes[anchor] += w

        # 2. Word unigrams (skip ultra-frequent stopwords if bigrams already gave strong hits)
        max_df = 450 if votes else 2000
        for i, qw in enumerate(q_tokens):
            postings = self.word_postings.get(qw)
            if postings and len(postings) <= max_df:
                w = self.word_idf.get(qw, 1.0)
                for pos in postings:
                    anchor = (pos - i) // bin_size
                    votes[anchor] += w

        # 3. Fallback: character 3-gram voting when ASR typos prevented exact word hits
        if len(votes) < 5:
            for i, qw in enumerate(q_tokens):
                if len(qw) < 3:
                    continue
                for c_idx in range(len(qw) - 2):
                    tri = qw[c_idx : c_idx + 3]
                    postings = self.trigram_char_postings.get(tri)
                    if postings and len(postings) <= 400:
                        w = 0.35 * math.log((self.total_tokens + 1.0) / (len(postings) + 1.0))
                        for pos in postings:
                            anchor = (pos - i) // bin_size
                            votes[anchor] += w

        if not votes:
            return []

        ranked_bins = sorted(votes.items(), key=lambda kv: kv[1], reverse=True)
        pad = max(10, m // 2 + 6)
        windows: list[tuple[int, int]] = []
        selected_centers: list[int] = []
        min_sep = max(6, m // 2)

        for b_idx, _ in ranked_bins:
            center = b_idx * bin_size
            if any(abs(center - prev) < min_sep for prev in selected_centers):
                continue
            selected_centers.append(center)
            ws = max(0, center - pad)
            we = min(self.total_tokens, center + m + pad)
            windows.append((ws, we))
            if len(windows) >= top_k:
                break
        return windows

    def _align_window(
        self,
        q_tokens: list[str],
        q_skels: list[str],
        win_start: int,
        win_end: int,
    ) -> dict | None:
        """Smith-Waterman local word-level alignment with character & skeleton similarity."""
        m = len(q_tokens)
        n = win_end - win_start
        if m == 0 or n <= 0:
            return None

        # DP matrices (0=stop, 1=diag, 2=up/delete_q, 3=left/insert_c)
        dp = [[0.0] * (n + 1) for _ in range(m + 1)]
        bt = [[0] * (n + 1) for _ in range(m + 1)]

        best_score = 0.0
        best_i = 0
        best_j = 0
        gap_penalty = -1.05

        for i in range(1, m + 1):
            qw = q_tokens[i - 1]
            qs = q_skels[i - 1]
            row = dp[i]
            prev_row = dp[i - 1]
            bt_row = bt[i]
            for j in range(1, n + 1):
                ctok = self.tokens[win_start + j - 1]
                sim = word_sim(qw, qs, ctok.norm, ctok.skel)
                sub = (2.0 * sim) if sim >= 0.62 else (-1.25 * (1.0 - sim))
                d_val = prev_row[j - 1] + sub
                u_val = prev_row[j] + gap_penalty
                l_val = row[j - 1] + gap_penalty

                val = 0.0
                direction = 0
                if d_val > val:
                    val = d_val
                    direction = 1
                if u_val > val:
                    val = u_val
                    direction = 2
                if l_val > val:
                    val = l_val
                    direction = 3
                row[j] = val
                bt_row[j] = direction
                if val > best_score:
                    best_score = val
                    best_i = i
                    best_j = j

        if best_score <= 0.0:
            return None

        # Backtrack
        i, j = best_i, best_j
        matched_words = 0
        matched_chars = 0
        aligned_q_indices: list[int] = []
        aligned_c_indices: list[int] = []
        while i > 0 and j > 0 and bt[i][j] != 0:
            d = bt[i][j]
            if d == 1:
                qw = q_tokens[i - 1]
                ctok = self.tokens[win_start + j - 1]
                if word_sim(qw, q_skels[i - 1], ctok.norm, ctok.skel) >= 0.62:
                    matched_words += 1
                    matched_chars += len(qw)
                aligned_q_indices.append(i - 1)
                aligned_c_indices.append(win_start + j - 1)
                i -= 1
                j -= 1
            elif d == 2:
                aligned_q_indices.append(i - 1)
                i -= 1
            else:
                aligned_c_indices.append(win_start + j - 1)
                j -= 1

        if not aligned_c_indices or not aligned_q_indices:
            return None

        c_first = min(aligned_c_indices)
        c_last = max(aligned_c_indices)
        q_first = min(aligned_q_indices)
        q_last = max(aligned_q_indices)

        q_sub = " ".join(q_tokens[q_first : q_last + 1])
        c_sub = " ".join(self.tokens[idx].norm for idx in range(c_first, c_last + 1))
        c_sim = char_sim(q_sub, c_sub)

        # Coverage over full query (penalizes tiny spurious matches inside long unrelated speech)
        q_cov = matched_words / m
        # Normalized SW score relative to max possible score (2.0 * m)
        sw_norm = min(1.0, best_score / (2.0 * m))
        # Local density (quality of the aligned region itself)
        span_len = max(1, (q_last - q_first + 1))
        local_density = matched_words / span_len

        composite = 0.42 * c_sim + 0.33 * sw_norm + 0.15 * q_cov + 0.10 * local_density

        return {
            "c_first": c_first,
            "c_last": c_last,
            "q_first": q_first,
            "q_last": q_last,
            "matched_words": matched_words,
            "matched_chars": matched_chars,
            "char_sim": c_sim,
            "q_cov": q_cov,
            "sw_norm": sw_norm,
            "composite": composite,
        }

    def _build_passages(self, c_first: int, c_last: int, score: float) -> list[QuranPassage]:
        """Convert a corpus token range into one or more Surah-bounded QuranPassage objects."""
        by_surah: dict[int, list[int]] = defaultdict(list)
        for idx in range(c_first, c_last + 1):
            by_surah[self.tokens[idx].surah].append(idx)

        passages: list[QuranPassage] = []
        for s_num in sorted(by_surah.keys()):
            idxs = by_surah[s_num]
            # Avoid stray 1-word bleed across a Surah boundary when another Surah holds the match
            if len(by_surah) > 1 and len(idxs) < 2:
                continue
            s_first = idxs[0]
            s_last = idxs[-1]
            start_ayah = self.tokens[s_first].ayah
            end_ayah = self.tokens[s_last].ayah
            starts_mid = s_first > self.ayah_first_token[(s_num, start_ayah)]
            ends_mid = s_last < self.ayah_last_token[(s_num, end_ayah)]

            canonical = [
                {"number": a, "text": self.ayah_texts[(s_num, a)]}
                for a in range(start_ayah, end_ayah + 1)
            ]
            passages.append(
                QuranPassage(
                    surah_number=s_num,
                    surah_name=self.surah_names[s_num],
                    start_ayah=start_ayah,
                    end_ayah=end_ayah,
                    starts_mid_ayah=starts_mid,
                    ends_mid_ayah=ends_mid,
                    canonical_ayahs=canonical,
                    first_token_idx=s_first,
                    last_token_idx=s_last,
                    score=score,
                )
            )
        return passages

    def _search_tokens(
        self,
        q_tokens: list[str],
        *,
        min_score: float,
        min_char_sim: float,
        min_matched_words: int,
        min_matched_chars: int,
        ambiguity_margin: float,
    ) -> MatchResult:
        q_skels = [skeleton_word(w) for w in q_tokens]
        windows = self._retrieve_candidates(q_tokens)
        if not windows:
            return MatchResult(
                status="not_recognized",
                query_words=len(q_tokens),
                normalized_transcript=" ".join(q_tokens),
                failure_reason="no_candidates",
            )

        scored: list[dict] = []
        for ws, we in windows:
            res = self._align_window(q_tokens, q_skels, ws, we)
            if res is not None:
                scored.append(res)

        if not scored:
            return MatchResult(
                status="not_recognized",
                query_words=len(q_tokens),
                normalized_transcript=" ".join(q_tokens),
                failure_reason="no_alignment",
            )

        scored.sort(key=lambda r: r["composite"], reverse=True)

        # Deduplicate overlapping alignments (keep best per non-overlapping corpus region)
        unique: list[dict] = []
        for cand in scored:
            if any(not (cand["c_last"] < u["c_first"] or cand["c_first"] > u["c_last"]) for u in unique):
                continue
            unique.append(cand)

        best = unique[0]
        second = unique[1] if len(unique) > 1 else None
        second_score = second["composite"] if second else 0.0

        # Rejection checks
        if (
            best["matched_words"] < min_matched_words
            or best["matched_chars"] < min_matched_chars
            or best["char_sim"] < min_char_sim
            or best["composite"] < min_score
        ):
            return MatchResult(
                status="not_recognized",
                match_score=best["composite"],
                second_best_score=second_score,
                matched_words=best["matched_words"],
                query_words=len(q_tokens),
                char_similarity=best["char_sim"],
                normalized_transcript=" ".join(q_tokens),
                failure_reason="below_threshold",
            )

        passages = self._build_passages(best["c_first"], best["c_last"], best["composite"])
        if not passages:
            return MatchResult(
                status="not_recognized",
                query_words=len(q_tokens),
                normalized_transcript=" ".join(q_tokens),
                failure_reason="empty_passage",
            )

        # Ambiguity check: repeated Quranic phrases where multiple distinct locations score nearly identically
        if second is not None and (best["composite"] - second_score) < ambiguity_margin and second_score >= min_score:
            alts: list[QuranPassage] = []
            for alt_cand in unique[:3]:
                if (best["composite"] - alt_cand["composite"]) < ambiguity_margin + 0.02:
                    alt_p = self._build_passages(alt_cand["c_first"], alt_cand["c_last"], alt_cand["composite"])
                    if alt_p:
                        alts.append(alt_p[0])
            return MatchResult(
                status="ambiguous",
                passages=passages,
                alternatives=alts,
                match_score=best["composite"],
                second_best_score=second_score,
                matched_words=best["matched_words"],
                query_words=len(q_tokens),
                char_similarity=best["char_sim"],
                normalized_transcript=" ".join(q_tokens),
            )

        is_partial = any(p.starts_mid_ayah or p.ends_mid_ayah for p in passages)
        status = "partial" if is_partial else "recognized"
        return MatchResult(
            status=status,
            passages=passages,
            match_score=best["composite"],
            second_best_score=second_score,
            matched_words=best["matched_words"],
            query_words=len(q_tokens),
            char_similarity=best["char_sim"],
            normalized_transcript=" ".join(q_tokens),
        )
