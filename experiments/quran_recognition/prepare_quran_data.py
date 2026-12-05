"""Download, structure, and validate the verified Hafs Quran text dataset.

Uses Tanzil.net Uthmani Quran text (CC-BY 3.0) as primary source, with fallback
to the canonical Hafs Uthmani JSON mirror if Tanzil's download endpoint is unreachable.
Preserves authentic Quranic text verbatim and computes integrity checksums.
"""
from __future__ import annotations

import hashlib
import json
import sys
import urllib.request
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"

# Canonical 114 Surah names in Arabic (without "سورة " prefix) and expected Hafs ayah counts.
SURAH_META: list[tuple[int, str, int]] = [
    (1, "الفاتحة", 7), (2, "البقرة", 286), (3, "آل عمران", 200), (4, "النساء", 176),
    (5, "المائدة", 120), (6, "الأنعام", 165), (7, "الأعراف", 206), (8, "الأنفال", 75),
    (9, "التوبة", 129), (10, "يونس", 109), (11, "هود", 123), (12, "يوسف", 111),
    (13, "الرعد", 43), (14, "إبراهيم", 52), (15, "الحجر", 99), (16, "النحل", 128),
    (17, "الإسراء", 111), (18, "الكهف", 110), (19, "مريم", 98), (20, "طه", 135),
    (21, "الأنبياء", 112), (22, "الحج", 78), (23, "المؤمنون", 118), (24, "النور", 64),
    (25, "الفرقان", 77), (26, "الشعراء", 227), (27, "النمل", 93), (28, "القصص", 88),
    (29, "العنكبوت", 69), (30, "الروم", 60), (31, "لقمان", 34), (32, "السجدة", 30),
    (33, "الأحزاب", 73), (34, "سبأ", 54), (35, "فاطر", 45), (36, "يس", 83),
    (37, "الصافات", 182), (38, "ص", 88), (39, "الزمر", 75), (40, "غافر", 85),
    (41, "فصلت", 54), (42, "الشورى", 53), (43, "الزخرف", 89), (44, "الدخان", 59),
    (45, "الجاثية", 37), (46, "الأحقاف", 35), (47, "محمد", 38), (48, "الفتح", 29),
    (49, "الحجرات", 18), (50, "ق", 45), (51, "الذاريات", 60), (52, "الطور", 49),
    (53, "النجم", 62), (54, "القمر", 55), (55, "الرحمن", 78), (56, "الواقعة", 96),
    (57, "الحديد", 29), (58, "المجادلة", 22), (59, "الحشر", 24), (60, "الممتحنة", 13),
    (61, "الصف", 14), (62, "الجمعة", 11), (63, "المنافقون", 11), (64, "التغابن", 18),
    (65, "الطلاق", 12), (66, "التحريم", 12), (67, "الملك", 30), (68, "القلم", 52),
    (69, "الحاقة", 52), (70, "المعارج", 44), (71, "نوح", 28), (72, "الجن", 28),
    (73, "المزمل", 20), (74, "المدثر", 56), (75, "القيامة", 40), (76, "الإنسان", 31),
    (77, "المرسلات", 50), (78, "النبأ", 40), (79, "النازعات", 46), (80, "عبس", 42),
    (81, "التكوير", 29), (82, "الانفطار", 19), (83, "المطففين", 36), (84, "الانشقاق", 25),
    (85, "البروج", 22), (86, "الطارق", 17), (87, "الأعلى", 19), (88, "الغاشية", 26),
    (89, "الفجر", 30), (90, "البلد", 20), (91, "الشمس", 15), (92, "الليل", 21),
    (93, "الضحى", 11), (94, "الشرح", 8), (95, "التين", 8), (96, "العلق", 19),
    (97, "القدر", 5), (98, "البينة", 8), (99, "الزلزلة", 8), (100, "العاديات", 11),
    (101, "القارعة", 11), (102, "التكاثر", 8), (103, "العصر", 3), (104, "الهمزة", 9),
    (105, "الفيل", 5), (106, "قريش", 4), (107, "الماعون", 7), (108, "الكوثر", 3),
    (109, "الكافرون", 6), (110, "النصر", 3), (111, "المسد", 5), (112, "الإخلاص", 4),
    (113, "الفلق", 5), (114, "الناس", 6),
]

TANZIL_URL = "https://tanzil.net/pub/download/index.php?quranType=uthmani&outType=txt-2&agree=true"
FALLBACK_URL = "https://cdn.jsdelivr.net/gh/fawazahmed0/quran-api@1/editions/ara-quranuthmanihaf.json"


def fetch_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "Nabra-Quran-Dataset/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.read()


def parse_tanzil_txt(raw_text: str) -> dict[int, list[dict[str, object]]]:
    surahs: dict[int, list[dict[str, object]]] = {}
    for line in raw_text.splitlines():
        line = line.strip("\ufeff \r\n")
        if not line or line.startswith("#"):
            continue
        parts = line.split("|", 2)
        if len(parts) != 3:
            continue
        s_num = int(parts[0])
        a_num = int(parts[1])
        text = parts[2].strip()
        surahs.setdefault(s_num, []).append({"number": a_num, "text": text})
    return surahs


def strip_tanzil_prepended_basmala(surahs: dict[int, list[dict[str, object]]]) -> None:
    """Tanzil's txt-2 format prepends Basmala to ayah 1 of surahs 2..114 (except 9).

    Keep Surah 1 ayah 1 intact (Basmala IS ayah 1 of Al-Fatihah in Hafs).
    For Surahs 2..114 (excluding 9), strip the prepended Basmala prefix from ayah 1
    so that authentic ayah 1 text matches standard Hafs mushaf numbering.
    """
    basmala = surahs[1][0]["text"]
    for s_num in range(2, 115):
        if s_num == 9:
            continue
        first = surahs[s_num][0]
        text = str(first["text"])
        if text.startswith(basmala + " "):
            first["text"] = text[len(basmala) + 1 :].strip()
        elif text.startswith(basmala):
            first["text"] = text[len(basmala) :].strip()


def validate_dataset(dataset: dict) -> list[str]:
    errors: list[str] = []
    surahs = dataset.get("surahs", [])
    if len(surahs) != 114:
        errors.append(f"Expected 114 surahs, got {len(surahs)}")
        return errors

    total_ayahs = 0
    seen_ids: set[tuple[int, int]] = set()
    for idx, (exp_id, exp_name, exp_count) in enumerate(SURAH_META):
        s = surahs[idx]
        if s["id"] != exp_id:
            errors.append(f"Surah index {idx}: expected id {exp_id}, got {s['id']}")
        if s["name_ar"] != exp_name:
            errors.append(f"Surah {exp_id}: expected name {exp_name}, got {s['name_ar']}")
        ayahs = s.get("ayahs", [])
        if len(ayahs) != exp_count:
            errors.append(f"Surah {exp_id} ({exp_name}): expected {exp_count} ayahs, got {len(ayahs)}")
        for a_idx, a in enumerate(ayahs, start=1):
            a_num = a["number"]
            a_text = a["text"]
            if a_num != a_idx:
                errors.append(f"Surah {exp_id}: expected ayah {a_idx}, got {a_num}")
            if not isinstance(a_text, str) or not a_text.strip():
                errors.append(f"Surah {exp_id}:{a_num} has empty text")
            key = (exp_id, a_num)
            if key in seen_ids:
                errors.append(f"Duplicate ayah key {key}")
            seen_ids.add(key)
            total_ayahs += 1

    if total_ayahs != 6236:
        errors.append(f"Expected 6236 total ayahs, got {total_ayahs}")

    # Verify Basmala handling: Surah 1:1 is Basmala, Surah 9:1 is Bara'ah, Surah 2:1 is Alif-Lam-Meem.
    s1a1 = surahs[0]["ayahs"][0]["text"]
    s2a1 = surahs[1]["ayahs"][0]["text"]
    s9a1 = surahs[8]["ayahs"][0]["text"]
    if "بِسْمِ" not in s1a1 and "بِسۡمِ" not in s1a1:
        errors.append(f"Surah 1:1 does not look like Basmala: {s1a1}")
    if "بِسْمِ" in s2a1 or "بِسۡمِ" in s2a1:
        errors.append(f"Surah 2:1 still has prepended Basmala: {s2a1}")
    if "بِسْمِ" in s9a1 or "بِسۡمِ" in s9a1:
        errors.append(f"Surah 9:1 unexpectedly has Basmala: {s9a1}")

    return errors


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    DATA_DIR.mkdir(parents=True, exist_ok=True)

    source_name = ""
    source_url = ""
    source_license = ""
    source_version = ""
    raw_bytes = b""
    surahs_map: dict[int, list[dict[str, object]]] = {}

    try:
        print(f"Downloading from Tanzil.net: {TANZIL_URL}")
        raw_bytes = fetch_bytes(TANZIL_URL)
        raw_text = raw_bytes.decode("utf-8")
        surahs_map = parse_tanzil_txt(raw_text)
        if len(surahs_map) != 114:
            raise ValueError(f"Tanzil returned {len(surahs_map)} surahs")
        strip_tanzil_prepended_basmala(surahs_map)
        source_name = "Tanzil.net Quran Text (Uthmani)"
        source_url = "https://tanzil.net/download/"
        source_license = "Creative Commons Attribution 3.0 Unported (CC BY 3.0)"
        source_version = "tanzil-uthmani-1.1"
    except Exception as e:
        print(f"Tanzil download failed ({e}); using fallback: {FALLBACK_URL}")
        raw_bytes = fetch_bytes(FALLBACK_URL)
        raw_json = json.loads(raw_bytes.decode("utf-8"))
        for v in raw_json["quran"]:
            s_num = int(v["chapter"])
            a_num = int(v["verse"])
            text = str(v["text"]).strip()
            surahs_map.setdefault(s_num, []).append({"number": a_num, "text": text})
        source_name = "Quran API (Hafs Uthmani - fawazahmed0/quran-api)"
        source_url = FALLBACK_URL
        source_license = "Unlicense / Public Domain (King Fahd Complex / Tanzil derived)"
        source_version = "ara-quranuthmanihaf-v1"

    source_sha256 = hashlib.sha256(raw_bytes).hexdigest()

    surahs_list = []
    for s_id, name_ar, _ in SURAH_META:
        surahs_list.append({
            "id": s_id,
            "name_ar": name_ar,
            "ayahs": surahs_map[s_id],
        })

    dataset = {
        "metadata": {
            "source": source_name,
            "source_url": source_url,
            "source_version": source_version,
            "license": source_license,
            "numbering_standard": "Hafs an Asim (Kufi / Medina Mushaf, 6236 ayahs)",
            "surah_count": 114,
            "ayah_count": 6236,
            "source_sha256": source_sha256,
        },
        "surahs": surahs_list,
    }

    errors = validate_dataset(dataset)
    if errors:
        print("VALIDATION FAILED:")
        for err in errors:
            print("  -", err)
        sys.exit(1)

    out_path = DATA_DIR / "quran.json"
    compact_json = json.dumps(dataset, ensure_ascii=False, separators=(",", ":"))
    out_path.write_text(compact_json, encoding="utf-8")

    out_sha256 = hashlib.sha256(out_path.read_bytes()).hexdigest()
    meta_out = dict(dataset["metadata"])
    meta_out["dataset_sha256"] = out_sha256
    meta_out["dataset_size_bytes"] = out_path.stat().st_size
    (DATA_DIR / "source_metadata.json").write_text(
        json.dumps(meta_out, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )

    print(f"SUCCESS: Validated 114 surahs, 6236 ayahs.")
    print(f"  Source: {source_name}")
    print(f"  Output: {out_path} ({out_path.stat().st_size / (1024 * 1024):.2f} MB)")
    print(f"  SHA-256: {out_sha256}")
    print(f"  Sample 1:1 = {surahs_list[0]['ayahs'][0]['text']}")
    print(f"  Sample 2:1 = {surahs_list[1]['ayahs'][0]['text']}")
    print(f"  Sample 9:1 = {surahs_list[8]['ayahs'][0]['text']}")


if __name__ == "__main__":
    main()
