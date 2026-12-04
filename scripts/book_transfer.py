#!/usr/bin/env python3
"""
Deterministic, zero-compression book-to-course transfer utility for B2Course.

Primary mode (`--mode xml`): parses exact typography, indentation, GFM tables,
code fences, inline code/italic spans, NOTE/WARNING callouts, headings, and
bullet lists directly from the source PDF via `pdftohtml -xml`, keeping 100%
of the author's verbatim prose and layering existing + checkpoint interactive
directives (`:::diagram`, `:::check`, `:::plugin:...`, `:::exercise`).

Fallback mode (`--mode text`): merges extracted `pdftotext` slice files when no
PDF is provided.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import math
import pathlib
import re
import subprocess
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field


@dataclass
class InteractiveBlock:
    kind: str  # "diagram" | "check" | "plugin" | "exercise"
    key: str   # id or caption key for anchoring
    raw: str


@dataclass
class PdfFont:
    fid: str
    size: int
    family: str
    is_mono: bool
    is_heavy: bool
    is_medium: bool
    is_italic: bool
    is_sans: bool
    is_serif: bool


@dataclass
class XmlSpan:
    top: int
    left: int
    width: int
    text: str
    font: PdfFont
    has_italic: bool = False


DEFAULT_PDF_REL = pathlib.Path("docs/sample_book/Professional C++ (Marc Gregoire).pdf")

DEFAULT_PDF_RANGES = {
    "01-crash-course": (56, 138),
    "02-strings-and-string-views": (140, 170),
    "03-coding-with-style": (171, 196),
    "04-designing-professional-cpp-programs": (198, 228),
    "05-designing-with-classes": (230, 248),
    "06-designing-for-reuse": (250, 272),
    "07-memory-management": (274, 310),
    "08-gaining-proficiency-with-classes": (312, 346),
    "09-mastering-classes-and-objects": (348, 408),
    "10-discovering-inheritance-techniques": (410, 472),
    "11-modules-header-files-and-misc": (473, 502),
    "12-writing-generic-code-with-templates": (504, 552),
    "13-demystifying-cpp-io": (553, 584),
    "14-handling-errors": (585, 628),
    "15-overloading-cpp-operators": (629, 670),
    "16-overview-of-the-cpp-standard-library": (671, 704),
    "17-understanding-iterators-and-ranges": (705, 734),
    "18-standard-library-containers": (735, 812),
    "19-function-pointers-function-objects-and-lambdas": (813, 842),
    "20-mastering-standard-library-algorithms": (843, 882),
    "21-string-localization-and-regular-expressions": (883, 912),
    "22-date-and-time-utilities": (913, 930),
}

DIAGRAM_UPGRADES = {
    "01-crash-course": {
        "C++23 3-Phase Build & Module Pipeline": "\n".join([
            ':::diagram{type="mermaid" caption="C++23 3-Phase Build & Module Pipeline" reason="Shows how C++23 compiles module interfaces once into a BMI, preprocesses/imports into translation units, compiles object files, and links the final executable."}',
            "flowchart TD",
            '  M["module.cppm"] -->|"1. Compile Interface Once"| BMI["BMI + module.o"]',
            '  S["main.cpp"] -->|"2. Preprocess / import"| TU["Translation Unit"]',
            '  BMI -->|"imports symbols"| TU',
            '  TU -->|"3. Compiler"| OBJ["main.o"]',
            "  BMI --> LNK[\"4. Linker\"]",
            "  OBJ --> LNK",
            '  LNK --> EXE["Executable Binary"]',
            ":::",
        ]),
    },
    "04-designing-professional-cpp-programs": {
        "Figs 4.4 & 4.5 Concept: Chess MVC Feedback Loop & Subsystem Interactions": "\n".join([
            ':::diagram{type="mermaid" caption="Figs 4.4 & 4.5 Concept: Chess MVC Feedback Loop & Subsystem Interactions" reason="Illustrates how GamePlay orchestrates Players (Controller), ChessBoard/ChessPiece (Model), Views, and ErrorLogger without tight coupling."}',
            "flowchart TD",
            '  GP["GamePlay (1)"] -->|"TakeTurn"| PL["Player (2, Controller)"]',
            '  GP -->|"Draw"| CBV["ChessBoardView (1, View)"]',
            '  CBV -->|"Draw"| CPV["ChessPieceView (32, View)"]',
            '  PL -->|"getPieceAt / move"| CB["ChessBoard (1, Model)"]',
            '  PL -->|"checkMove / move"| CP["ChessPiece (32, Model)"]',
            '  CP -->|"query / update"| CB',
            '  CB -->|"gameOver"| GP',
            '  PL -.->|"logError"| ERR["ErrorLogger (1)"]',
            ":::",
        ]),
    },
}

EXTRA_STEP_CHECKS = {
    "01-crash-course": {
        "s02-namespaces-literals-and-variables": InteractiveBlock(
            kind="check",
            key="c01b-namespaces-and-byte",
            raw="\n".join([
                ':::check{id="c01b-namespaces-and-byte" kind="concept-mcq"}',
                json.dumps({
                    "prompt": "Why should you avoid writing `using namespace std;` in a module interface or header file?",
                    "options": [
                        "Because `std::byte` fails to compile whenever a namespace directive exists",
                        "It pollutes the global namespace for every file that imports/includes it, risking subtle name collisions",
                        "Because namespaces only exist at runtime and slow down function lookup",
                        "Digit separators like `1'000'000` only parse inside qualified `std::` calls",
                    ],
                    "correct_index": 1,
                    "explanation": "A `using` directive in a header or module interface forces that entire namespace into scope for all consumers, which can silently shadow or conflict with user identifiers.",
                }),
                ":::",
            ]),
        ),
        "s05-functions-and-attributes": InteractiveBlock(
            kind="check",
            key="c03b-attributes-nodiscard",
            raw="\n".join([
                ':::check{id="c03b-attributes-nodiscard" kind="concept-mcq"}',
                json.dumps({
                    "prompt": "What does marking a function with `[[nodiscard]]` accomplish in C++?",
                    "options": [
                        "Prevents the linker from stripping the function during optimization",
                        "Allows callers to omit return values when using `auto` return type deduction",
                        "Instructs the compiler to warn if a caller invokes the function without using its return value",
                        "Guarantees the function executes in constant time at compile time",
                    ],
                    "correct_index": 2,
                    "explanation": "`[[nodiscard]]` catches bugs where an important status code, error indicator, or newly allocated handle returned by a function is accidentally ignored.",
                }),
                ":::",
            ]),
        ),
        "s08-stack-free-store-and-pointers": InteractiveBlock(
            kind="check",
            key="c04b-stack-vs-free-store",
            raw="\n".join([
                ':::check{id="c04b-stack-vs-free-store" kind="concept-mcq"}',
                json.dumps({
                    "prompt": "What happens if you allocate an array with `new int[10]` on the free store and forget to release it with `delete[]` (and do not wrap it in a smart pointer/container)?",
                    "options": [
                        "The stack frame automatically frees it as soon as the function returns",
                        "A memory leak occurs because the free store block remains allocated until program exit",
                        "C++ converts it into a fixed-size `std::array<int, 10>` at link time",
                        "Setting the pointer to `nullptr` automatically returns the memory to the OS",
                    ],
                    "correct_index": 1,
                    "explanation": "Stack variables are freed automatically when their scope exits, whereas free-store allocations outlive scopes and leak unless explicitly deallocated (`delete[]`) or managed by RAII/smart pointers.",
                }),
                ":::",
            ]),
        ),
    },
    "02-strings-and-string-views": {
        "s01-dynamic-c-strings": InteractiveBlock(
            kind="check",
            key="c00-cstr-null-terminator",
            raw="\n".join([
                ':::check{id="c00-cstr-null-terminator" kind="concept-mcq"}',
                json.dumps({
                    "prompt": "When allocating a buffer to copy a C-style string `src` via `strlen(src)`, how many `char`s must you allocate?",
                    "options": [
                        "`strlen(src)` because `strlen()` already counts the trailing `'\\0'` byte",
                        "`strlen(src) + 1` to leave room for the trailing NUL (`'\\0'`) terminator byte",
                        "`sizeof(src)` because pointers know the length of the heap string",
                        "`strlen(src) * 2` to avoid UTF-8 overflow in ASCII buffers",
                    ],
                    "correct_index": 1,
                    "explanation": "`strlen()` returns the character count excluding `'\\0'`, so forgetting `+ 1` causes an out-of-bounds buffer overflow on copy!",
                }),
                ":::",
            ]),
        ),
        "s03-cpp-std-string-and-literals": InteractiveBlock(
            kind="check",
            key="c01b-std-string-literals",
            raw="\n".join([
                ':::check{id="c01b-std-string-literals" kind="concept-mcq"}',
                json.dumps({
                    "prompt": "What type is deduced for `auto msg = \"hello\"s;` (from `std::string_literals`) compared to `auto raw = \"hello\";`?",
                    "options": [
                        "Both deduce `const char*` at compile time",
                        "`msg` deduces `std::string`, whereas `raw` deduces `const char*`",
                        "`msg` deduces `std::string_view`, whereas `raw` deduces `std::string`",
                        "`\"hello\"s` triggers a compile error unless `std::println` is imported",
                    ],
                    "correct_index": 1,
                    "explanation": "Plain `\"hello\"` is a `const char[6]` literal (decaying to `const char*` with `auto`), whereas the `s` UDL creates a true owning `std::string`.",
                }),
                ":::",
            ]),
        ),
    },
    "06-designing-for-reuse": {
        "s04-usable-and-general-interfaces": InteractiveBlock(
            kind="check",
            key="c02b-hyrum-and-isp",
            raw="\n".join([
                ':::check{id="c02b-hyrum-and-isp" kind="concept-mcq"}',
                json.dumps({
                    "prompt": "According to Hyrum's Law, what happens once an API or class gains a sufficient number of users?",
                    "options": [
                        "Only documented public method signatures need backward compatibility",
                        "All observable behaviors of the implementation—even undocumented quirks or data layouts—end up depended upon by someone",
                        "Exposing public data members simplifies refactoring later",
                        "Fat interfaces become easier to mock than narrow interfaces",
                    ],
                    "correct_index": 1,
                    "explanation": "Because callers will inevitably rely on every observable behavior (Hyrum's Law), keeping implementations hidden (`private`/Pimpl) and interfaces minimal (KISS + ISP) is essential for long-term evolvability.",
                }),
                ":::",
            ]),
        ),
    },
}


# ---------------------------------------------------------------------------
def fix_pdf_hyphen_spaces(text: str) -> str:
    text = re.sub(r"\b(IS|HAS|NOT|BIG|C|RANGE|Is|Has|Not)-\s+(A|O|Style|TYPE|a)\b", r"\1-\2", text)
    return re.sub(
        r"(\b[A-Za-z][A-Za-z0-9]*-) +(?!(?:and|or|to|the|a|an|in|of|for|with|on|by)\b)([A-Za-z0-9]+)",
        r"\1\2",
        text,
    )
# ---------------------------------------------------------------------------

def normalize_pdf_text(text: str) -> str:
    text = text.replace("\xa0", " ").replace("\u2002", " ").replace("\u2003", " ").replace("\u2009", " ")
    text = text.replace("\xad", "")
    text = text.replace("\u02dc", "~")
    text = text.replace("\ufb01", "fi").replace("\ufb02", "fl").replace("\ufb00", "ff")
    text = text.replace("\ufb03", "ffi").replace("\ufb04", "ffl")
    text = text.replace("\u27aa", "->").replace("\uf0e8", "->")
    return text


def normalize_code_text(text: str) -> str:
    # Fix en-dash / minus sign glyphs that pdftohtml outputs in arithmetic expressions inside code
    text = normalize_pdf_text(text)
    text = re.sub(r"(?<=[0-9A-Za-z_\)\]\s])\s*[\u2013\u2212]\s*(?=[0-9A-Za-z_\(\[])", " - ", text)
    text = text.replace("\u2013", "-").replace("\u2212", "-")
    # Collapse single-space kerning artifact after unary minus inside braces like `{- 7}`
    text = re.sub(r"(\{|\(|return\s|,\s|:\s)-\s+(\d)", r"\1-\2", text)
    return text


def make_font(fid: str, size_str: str, family: str) -> PdfFont:
    sz = int(float(size_str or 0))
    low = family.lower()
    is_mono = ("courier" in low) or ("mono" in low)
    is_heavy = ("heavy" in low) or ("black" in low)
    is_medium = "medium" in low
    is_italic = ("italic" in low) or ("oblique" in low)
    is_sans = "avenir" in low
    is_serif = "sabon" in low
    return PdfFont(
        fid=fid,
        size=sz,
        family=family,
        is_mono=is_mono,
        is_heavy=is_heavy,
        is_medium=is_medium,
        is_italic=is_italic,
        is_sans=is_sans,
        is_serif=is_serif,
    )


def extract_elem_text_and_italic(elem: ET.Element) -> tuple[str, bool]:
    parts: list[str] = []
    italics_chars = 0
    total_chars = 0

    def walk(node: ET.Element, in_ital: bool) -> None:
        nonlocal italics_chars, total_chars
        cur_ital = in_ital or (node.tag == "i")
        if node.text:
            parts.append(node.text)
            n = len(node.text.strip())
            total_chars += n
            if cur_ital:
                italics_chars += n
        for child in node:
            walk(child, cur_ital)
            if child.tail:
                parts.append(child.tail)
                n = len(child.tail.strip())
                total_chars += n
                if in_ital:
                    italics_chars += n

    walk(elem, False)
    txt = normalize_pdf_text("".join(parts))
    return txt, (total_chars > 0 and italics_chars == total_chars)


def group_spans_into_rows(spans: list[XmlSpan], y_tol: int = 5) -> list[list[XmlSpan]]:
    if not spans:
        return []
    ordered = sorted(spans, key=lambda s: (s.top, s.left))
    rows: list[list[XmlSpan]] = [[ordered[0]]]
    anchor_top = ordered[0].top
    for sp in ordered[1:]:
        if abs(sp.top - anchor_top) <= y_tol:
            rows[-1].append(sp)
        else:
            rows.append([sp])
            anchor_top = sp.top
    for row in rows:
        row.sort(key=lambda s: s.left)
    return rows


def render_inline_row(row: list[XmlSpan], code_backticks: bool = True) -> str:
    """Reconstructs a visual line with inline `Courier` code spans and italic emphasis cleanly."""
    if not row:
        return ""
    out: list[str] = []
    i = 0
    n = len(row)

    while i < n:
        sp = row[i]
        raw = sp.text
        if not raw.strip():
            i += 1
            continue

        # Handle small superscripts (exponents vs footnotes)
        if sp.font.size <= 9 and raw.strip() in {"1", "2", "3", "4", "n", "k", "x"}:
            prev_out = "".join(out)
            if sp.font.is_sans or prev_out.endswith(("O(n", "O(2", "n", "2", "10")):
                out.append(f"^{raw.strip()}")
            # Skip standalone superscript footnote numbers so they don't fuse into words
            i += 1
            continue

        # Determine spacing relative to previous emitted segment
        if out:
            prev_sp = row[i - 1]
            prev_right = prev_sp.left + prev_sp.width
            gap = sp.left - prev_right
            prev_char = out[-1][-1] if out[-1] else ""
            curr_first = raw.lstrip()[0]
            if prev_char not in (" ", "(", "[") and curr_first not in (".", ",", ";", ":", ")", "]", "?", "!"):
                if gap >= 2 or raw.startswith(" ") or prev_sp.text.endswith(" "):
                    out.append(" ")
                elif not sp.font.is_mono and not prev_sp.font.is_mono and sp.font.fid != prev_sp.font.fid and curr_first.isalnum() and prev_char.isalnum():
                    out.append(" ")
                elif prev_char == "`" and curr_first.isalnum():
                    out.append(" ")

        if sp.font.is_mono and code_backticks:
            mono_parts = [normalize_code_text(raw.strip())]
            last_right = sp.left + sp.width
            while i + 1 < n and row[i + 1].font.is_mono and row[i + 1].left - last_right <= 18:
                nxt = row[i + 1]
                nxt_txt = normalize_code_text(nxt.text.strip())
                if nxt_txt:
                    sep = " " if (nxt.left - last_right >= 4 or mono_parts[-1].endswith(",")) else ""
                    mono_parts.append(sep + nxt_txt)
                last_right = nxt.left + nxt.width
                i += 1
            code_seg = "".join(mono_parts).strip()
            if code_seg:
                tick = "``" if "`" in code_seg else "`"
                pad = " " if (tick == "``" and (code_seg.startswith("`") or code_seg.endswith("`"))) else ""
                out.append(f"{tick}{pad}{code_seg}{pad}{tick}")
        else:
            piece = fix_pdf_hyphen_spaces(raw.strip())
            is_ital = sp.has_italic or (sp.font.is_serif and sp.font.is_italic)
            if is_ital and len(piece) > 1 and piece not in {",", ".", ";", ":"} and not piece.endswith(("-", "–")):
                # Keep trailing punctuation outside *italics*
                m_trail = re.match(r"^(.*?)([,.;:!?]+)$", piece)
                if m_trail and m_trail.group(1):
                    out.append(f"*{m_trail.group(1)}*{m_trail.group(2)}")
                else:
                    out.append(f"*{piece}*")
            else:
                out.append(piece)
        i += 1

    text = "".join(out).strip()
    text = re.sub(r" {2,}", " ", text)
    return text


def is_bullet_row(row: list[XmlSpan]) -> bool:
    for sp in row[:2]:
        t = sp.text.strip()
        if t in {"➤", "•", "●", "◦", "■"} or "ZapfDingbats" in sp.font.family or "STIXGeneral" in sp.font.family and t in {"➤", "•"}:
            return True
    return False


def strip_bullet_spans(row: list[XmlSpan]) -> list[XmlSpan]:
    res = []
    for sp in row:
        t = sp.text.strip()
        if t in {"➤", "•", "●", "◦", "■"}:
            continue
        if ("ZapfDingbats" in sp.font.family or "STIXGeneral" in sp.font.family) and len(t) <= 2 and not t.isalnum():
            continue
        res.append(sp)
    return res


def is_pure_code_row(row: list[XmlSpan]) -> bool:
    non_empty = [sp for sp in row if sp.text.strip()]
    if not non_empty:
        # Blank line in Courier
        return any(sp.font.is_mono for sp in row)
    if not all(sp.font.is_mono or sp.text.strip() in {"|", "❘"} for sp in non_empty):
        return False
    # Exclude single inline monospace punctuation or single short word inside a prose zone unless indented at code block left (>=104)
    min_left = min(sp.left for sp in non_empty)
    joined = "".join(sp.text for sp in non_empty).strip()
    if len(non_empty) == 1 and min_left < 95 and len(joined) < 12:
        return False
    return True


def format_code_row(row: list[XmlSpan], base_left: int) -> str:
    non_empty = [sp for sp in row if sp.text.strip()]
    if not non_empty:
        return ""
    first = non_empty[0]
    raw_first = normalize_code_text(first.text)
    stripped_first = raw_first.lstrip(" ")
    literal_lead = len(raw_first) - len(stripped_first)
    # Approximate Courier char width ~7.2px in this PDF
    geom_lead = max(0, round((first.left - base_left) / 7.2))
    lead_spaces = max(literal_lead, geom_lead)
    # Snap noisy PDF offsets like 3/5 -> 4
    if lead_spaces > 0:
        snapped = round(lead_spaces / 4) * 4
        if abs(snapped - lead_spaces) <= 1:
            lead_spaces = snapped

    pieces = [" " * lead_spaces + stripped_first.rstrip()]
    cur_right = first.left + first.width
    for sp in non_empty[1:]:
        seg = normalize_code_text(sp.text).rstrip()
        if not seg:
            continue
        gap = sp.left - cur_right
        spaces = max(0, round(gap / 7.2)) if gap > 6 else (1 if sp.text.startswith(" ") and not pieces[-1].endswith(" ") else 0)
        pieces.append((" " * spaces) + seg.lstrip())
        cur_right = sp.left + sp.width
    return "".join(pieces).rstrip()


def detect_table_header(rows: list[list[XmlSpan]], idx: int) -> tuple[list[tuple[int, str]], int] | None:
    """Detects a 2+ column heavy-sans table header (plus optional wrapped 2nd header line)."""
    row = rows[idx]
    heavy_spans = [
        sp for sp in row
        if sp.text.strip()
        and sp.font.is_heavy
        and 9 <= sp.font.size <= 13
        and sp.text.strip() not in {"NOTE", "WARNING", "TIP", "CAUTION"}
        and re.match(r"^[A-Z0-9\s/\-\(\),\.]+$", sp.text.strip())
    ]
    if len(heavy_spans) < 2:
        return None
    # Verify all non-empty spans on this row are heavy column headers (no serif body text!)
    if any(sp.font.is_serif or sp.font.is_mono for sp in row if sp.text.strip()):
        return None

    cols: list[tuple[int, str]] = []
    for sp in heavy_spans:
        txt = fix_pdf_hyphen_spaces(sp.text.strip())
        if cols and abs(sp.left - cols[-1][0]) < 15:
            cols[-1] = (cols[-1][0], f"{cols[-1][1]} {txt}")
        else:
            cols.append((sp.left, txt))
    if len(cols) < 2:
        return None

    consumed = 1
    # Check optional 2nd wrapped header line within 20px (e.g., MANTISSA / BITS, INTERFACES / EXPORTED)
    if idx + 1 < len(rows):
        nxt = rows[idx + 1]
        gap = nxt[0].top - row[-1].top
        nxt_heavy = [
            sp for sp in nxt
            if sp.text.strip()
            and sp.font.is_heavy
            and 9 <= sp.font.size <= 13
            and not any(x.font.is_serif or x.font.is_mono for x in nxt if x.text.strip())
            and re.match(r"^[A-Z0-9\s/\-\(\),\.]+$", sp.text.strip())
        ]
        if 0 < gap <= 20 and len(nxt_heavy) >= 1 and len(nxt_heavy) == len([s for s in nxt if s.text.strip()]):
            for sp in nxt_heavy:
                txt = fix_pdf_hyphen_spaces(sp.text.strip())
                nearest_i = min(range(len(cols)), key=lambda k: abs(cols[k][0] - sp.left))
                cols[nearest_i] = (cols[nearest_i][0], f"{cols[nearest_i][1]} {txt}")
            consumed = 2

    return cols, consumed


def is_table_body_row(row: list[XmlSpan], row_top: int) -> bool:
    non_empty = [sp for sp in row if sp.text.strip()]
    if not non_empty:
        return False
    # Callouts, chapter headings, or serif prose terminate a table immediately
    for sp in non_empty:
        t = sp.text.strip()
        if sp.font.is_heavy and (
            t in {"NOTE", "WARNING"}
            or sp.font.size >= 16
            or (sp.font.size >= 14 and sp.left < 75 and len(non_empty) == 1)
        ):
            return False
        if sp.font.is_medium and sp.font.size >= 16:
            return False
        if sp.font.is_serif and sp.font.size >= 12:
            return False
    # Page 241 etc. uses AvenirLTStd sans + CourierStd (+ tiny size-8 exponent letters)
    return all(
        sp.font.is_sans or sp.font.is_mono or sp.font.size <= 9 or sp.text.strip() in {"✓", "✗", "–", "-", "*"}
        for sp in non_empty
    )


def format_gfm_table(headers: list[str], body_rows: list[list[str]]) -> list[str]:
    ncols = len(headers)
    if ncols < 2 or not body_rows:
        return []
    clean_hdrs = [h.replace("|", "\\|").strip() or "Category" for h in headers]
    out = [
        "| " + " | ".join(clean_hdrs) + " |",
        "| " + " | ".join("---" for _ in clean_hdrs) + " |",
    ]
    for r in body_rows:
        padded = [(r[c] if c < len(r) else "").replace("|", "\\|").strip() for c in range(ncols)]
        if any(padded):
            out.append("| " + " | ".join(padded) + " |")
    return out


def join_wrapped_prose(segments: list[str]) -> str:
    """Joins wrapped PDF lines cleanly, de-hyphenating soft line breaks without dropping compound hyphens."""
    result = ""
    for seg in segments:
        s = seg.strip()
        if not s:
            continue
        if not result:
            result = s
            continue
        # Handle italic soft hyphen at end of wrapped line: `*auto-*` + `*matically*` or `auto-*` + `matically`
        if result.endswith("-*") and not result.endswith("--*"):
            s_unital = s[1:] if s.startswith("*") else s
            result = result[:-2] + s_unital
            continue
        if result.endswith("-") and not result.endswith(("--", "->")):
            prev_word = result.rsplit(None, 1)[-1].lstrip("*").lower()
            keep_prefixes = (
                "c-", "c++-", "object-", "zero-", "range-", "built-", "single-", "double-",
                "floating-", "user-", "high-", "low-", "open-", "well-", "long-", "short-",
                "self-", "multi-", "cross-", "read-", "write-", "run-", "compile-",
                "type-", "string-", "half-", "fixed-", "strong-", "pass-", "value-",
                "pre-", "post-", "non-", "sub-", "over-", "under-", "re-", "co-",
            )
            if prev_word.endswith(keep_prefixes):
                result = result + s
            else:
                result = result[:-1] + s
        else:
            result = result + " " + s
    # Merge adjacent italic spans like `*Keep in mind* *that*` -> `*Keep in mind that*`
    result = re.sub(r"\* \*", " ", result)
    return result


def append_fragment_to_cell(existing: str, fragment: str, is_mono: bool) -> str:
    frag = fragment.strip()
    if not frag:
        return existing
    if not existing:
        return frag
    # Keep multiple monospace examples inside one table cell separated cleanly
    if is_mono and existing.endswith("`") and frag.startswith("`"):
        return existing + "; " + frag
    return join_wrapped_prose([existing, frag])


def extract_chapter_xml_blocks(pdf_path: pathlib.Path, start_page: int, end_page: int) -> list[dict]:
    """
    Parses pages start_page..end_page with pdftohtml -xml and emits structured items:
      {"kind": "heading"|"code"|"table"|"callout"|"bullet"|"para", ...}
    """
    cmd = ["pdftohtml", "-xml", "-i", "-stdout", "-f", str(start_page), "-l", str(end_page), str(pdf_path)]
    res = subprocess.run(cmd, capture_output=True, check=True)
    raw = res.stdout.decode("utf-8", errors="replace")
    raw = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", raw)
    xml_start = raw.find("<pdf2xml")
    if xml_start == -1:
        raise RuntimeError(f"pdftohtml produced no <pdf2xml> root for pages {start_page}-{end_page}")
    root = ET.fromstring(raw[xml_start:])

    items: list[dict] = []
    fonts: dict[str, PdfFont] = {}
    seen_exercises_heading = False
    stop_chapter = False

    for page in root.findall("page"):
        if stop_chapter:
            break
        for fs in page.findall("fontspec"):
            fobj = make_font(fs.attrib["id"], fs.attrib.get("size", "12"), fs.attrib.get("family", ""))
            fonts[fobj.fid] = fobj

        page_spans: list[XmlSpan] = []
        footnote_spans: list[XmlSpan] = []
        for t in page.findall("text"):
            top = int(t.attrib.get("top", "0"))
            left = int(t.attrib.get("left", "0"))
            width = int(t.attrib.get("width", "0"))
            fid = t.attrib.get("font", "")
            font = fonts.get(fid, make_font(fid, "14", "SabonLTStd"))

            # Running page headers & oversized decorative chapter number
            if top < 58 or font.size >= 60:
                continue

            txt, has_ital = extract_elem_text_and_italic(t)
            if not txt:
                continue
            if not txt.strip() and not font.is_mono:
                continue

            # Bottom-of-page footnote area (sz 12 Sabon below top >= 880)
            sp = XmlSpan(top=top, left=left, width=width, text=txt, font=font, has_italic=has_ital)
            if top >= 895 and font.is_serif and font.size <= 12 and not font.is_mono:
                footnote_spans.append(sp)
            else:
                page_spans.append(sp)

        rows = group_spans_into_rows(page_spans, y_tol=5)
        r_idx = 0
        nr = len(rows)

        while r_idx < nr:
            row = rows[r_idx]
            non_empty = [sp for sp in row if sp.text.strip()]
            if not non_empty:
                r_idx += 1
                continue

            row_top = min(sp.top for sp in non_empty)
            row_max_top = max(sp.top for sp in non_empty)
            first_sp = non_empty[0]
            plain_joined = re.sub(r"\s+", " ", "".join(sp.text for sp in non_empty)).strip()

            # Stop after EXERCISES if next PART divider appears
            if plain_joined == "EXERCISES":
                seen_exercises_heading = True
            if seen_exercises_heading and (plain_joined.startswith("PART ") or plain_joined in {"Software Design", "C++ CODING THE PROFESSIONAL WAY"}):
                stop_chapter = True
                break

            # Skip standalone FIGURE X.Y labels (replaced/accompanied by clear text or Mermaid diagrams)
            if re.fullmatch(r"FIGURE\s+\d+\.\d+(?:\s*\([A-Za-z]\))?", plain_joined):
                r_idx += 1
                continue

            # Skip stray single page/footnote digits
            if re.fullmatch(r"\d{1,3}", plain_joined) and first_sp.font.size <= 11:
                r_idx += 1
                continue

            # 1. Table block (2+ heavy column headers)
            hdr_res = detect_table_header(rows, r_idx)
            if hdr_res is not None:
                cols, consumed_hdr = hdr_res
                r_idx += consumed_hdr

                # Scan body rows for this table
                raw_table_rows: list[list[XmlSpan]] = []
                while r_idx < nr:
                    cand = rows[r_idx]
                    c_ne = [s for s in cand if s.text.strip()]
                    if not c_ne:
                        r_idx += 1
                        continue
                    c_top = min(s.top for s in c_ne)
                    if not is_table_body_row(cand, c_top):
                        break
                    # Check if another table starts right underneath without prose between (e.g. Ch 5 mini-tables)
                    if detect_table_header(rows, r_idx) is not None:
                        break
                    raw_table_rows.append(c_ne)
                    r_idx += 1

                if raw_table_rows:
                    # Check if there is an unnamed leading left column (like "Reasons For" at left < cols[0][0] - 40)
                    min_body_left = min(s.left for row_s in raw_table_rows for s in row_s)
                    col_anchors = list(cols)
                    if min_body_left < col_anchors[0][0] - 35:
                        col_anchors.insert(0, (min_body_left, ""))

                    col_xs = [cx for cx, _ in col_anchors]
                    col_titles = [ct for _, ct in col_anchors]

                    # Group raw visual lines into logical table rows (gap >= 22px starts new logical row)
                    logical_rows: list[list[str]] = []
                    cur_cells = [""] * len(col_xs)
                    cur_has_content = False
                    last_line_top = -100

                    for line_spans in raw_table_rows:
                        l_top = min(s.top for s in line_spans)
                        if cur_has_content and (l_top - last_line_top) >= 22:
                            logical_rows.append(cur_cells)
                            cur_cells = [""] * len(col_xs)
                            cur_has_content = False

                        # Cluster spans on this visual line into columns by nearest anchor <= or nearest x
                        by_col: dict[int, list[XmlSpan]] = {}
                        for sp in line_spans:
                            # Assign to column whose anchor is closest (preferring left <= sp.left + 12 when clear)
                            best_k = min(range(len(col_xs)), key=lambda k: abs(col_xs[k] - sp.left))
                            by_col.setdefault(best_k, []).append(sp)

                        for k, c_spans in by_col.items():
                            frag = render_inline_row(c_spans, code_backticks=True)
                            is_cell_mono = all(s.font.is_mono for s in c_spans)
                            cur_cells[k] = append_fragment_to_cell(cur_cells[k], frag, is_cell_mono)
                            if frag:
                                cur_has_content = True
                        last_line_top = max(s.top for s in line_spans)

                    if cur_has_content:
                        logical_rows.append(cur_cells)

                    # Merge with immediately preceding table if headers match (multi-page table continuation)
                    norm_titles = [re.sub(r"\s+", " ", h).strip().upper() for h in col_titles]
                    if items and items[-1]["kind"] == "table" and items[-1]["norm_headers"] == norm_titles:
                        items[-1]["rows"].extend(logical_rows)
                    else:
                        items.append({
                            "kind": "table",
                            "headers": col_titles,
                            "norm_headers": norm_titles,
                            "rows": logical_rows,
                        })
                continue

            # 2. NOTE / WARNING callout
            if first_sp.font.is_heavy and first_sp.text.strip() in {"NOTE", "WARNING"}:
                kind_label = first_sp.text.strip()
                c_left_min = first_sp.left - 8
                callout_lines: list[str] = []
                # Collect remainder of first row + wrapped indented callout rows
                first_rest = render_inline_row(non_empty[1:], code_backticks=True)
                if first_rest:
                    callout_lines.append(first_rest)
                prev_c_top = row_max_top
                r_idx += 1
                while r_idx < nr:
                    cand = rows[r_idx]
                    c_ne = [s for s in cand if s.text.strip()]
                    if not c_ne:
                        r_idx += 1
                        continue
                    c_top = min(s.top for s in c_ne)
                    c_left = min(s.left for s in c_ne)
                    if c_top - prev_c_top >= 28 or c_left < c_left_min - 12 or c_ne[0].font.size >= 16 or (c_ne[0].font.is_heavy and c_ne[0].text.strip() in {"NOTE", "WARNING"}):
                        break
                    callout_lines.append(render_inline_row(c_ne, code_backticks=True))
                    prev_c_top = max(s.top for s in c_ne)
                    r_idx += 1
                items.append({
                    "kind": "callout",
                    "alert": kind_label,
                    "text": join_wrapped_prose(callout_lines),
                })
                continue

            # 3. Section Headings
            is_h2 = first_sp.font.is_heavy and first_sp.font.size >= 20
            is_h3 = (first_sp.font.is_medium and first_sp.font.size >= 17) or (first_sp.font.is_heavy and 14 <= first_sp.font.size <= 19)
            is_h4 = (first_sp.font.is_sans and not first_sp.font.is_heavy and not first_sp.font.is_medium and first_sp.font.size >= 16)
            is_big_ch_title = first_sp.font.is_medium and first_sp.font.size >= 28
            if is_big_ch_title or is_h2 or is_h3 or is_h4:
                h_level = 2 if (is_h2 or is_big_ch_title) else (3 if is_h3 else 4)
                h_segs = [render_inline_row(non_empty, code_backticks=False)]
                prev_h_top = row_max_top
                prev_h_font = (first_sp.font.size, first_sp.font.family)
                r_idx += 1
                # Wrapped 2-line headings
                while r_idx < nr:
                    cand = rows[r_idx]
                    c_ne = [s for s in cand if s.text.strip()]
                    if not c_ne:
                        r_idx += 1
                        continue
                    if (c_ne[0].font.size, c_ne[0].font.family) == prev_h_font and min(s.top for s in c_ne) - prev_h_top <= 28:
                        h_segs.append(render_inline_row(c_ne, code_backticks=False))
                        prev_h_top = max(s.top for s in c_ne)
                        r_idx += 1
                    else:
                        break
                h_text = join_wrapped_prose(h_segs)
                h_text = re.sub(r"\s+", " ", h_text).strip()
                if h_text:
                    items.append({"kind": "heading", "level": h_level, "text": h_text})
                continue

            # 4. Code block (all Courier rows grouped cleanly)
            if is_pure_code_row(row):
                code_raw_rows: list[list[XmlSpan]] = [row]
                prev_code_top = row_max_top
                r_idx += 1
                while r_idx < nr:
                    cand = rows[r_idx]
                    c_ne = [s for s in cand if s.text.strip()]
                    if not c_ne:
                        # Spacer line inside code listing (`\xa0` in Courier)
                        if any(s.font.is_mono for s in cand):
                            code_raw_rows.append(cand)
                            prev_code_top = max(s.top for s in cand)
                        r_idx += 1
                        continue
                    c_top = min(s.top for s in c_ne)
                    if is_pure_code_row(cand) and (c_top - prev_code_top) <= 38:
                        code_raw_rows.append(cand)
                        prev_code_top = max(s.top for s in c_ne)
                        r_idx += 1
                    else:
                        break
                non_blank_code = [s for cr in code_raw_rows for s in cr if s.text.strip()]
                if non_blank_code:
                    base_left = min(min(s.left for s in cr if s.text.strip()) for cr in code_raw_rows if any(s.text.strip() for s in cr))
                    # Snap base_left toward typical PDF code left margin (108 or 149) if block is entirely indented
                    if 135 <= base_left <= 165 and any(";" in "".join(s.text for s in cr) for cr in code_raw_rows):
                        # Only keep relative indentation inside block itself
                        pass
                    formatted_lines = [format_code_row(cr, base_left) for cr in code_raw_rows]
                    while formatted_lines and not formatted_lines[0]:
                        formatted_lines.pop(0)
                    while formatted_lines and not formatted_lines[-1]:
                        formatted_lines.pop()
                    if formatted_lines:
                        # Merge with preceding code block if separated only by page break (<= 1 block boundary)
                        if items and items[-1]["kind"] == "code" and items[-1].get("at_page_end"):
                            items[-1]["lines"].extend(formatted_lines)
                            items[-1]["at_page_end"] = False
                        else:
                            items.append({"kind": "code", "lines": formatted_lines, "at_page_end": False})
                continue

            # 5. Bullet list item
            if is_bullet_row(row):
                clean_first = strip_bullet_spans(row)
                b_segs = [render_inline_row(clean_first, code_backticks=True)]
                prev_b_top = row_max_top
                r_idx += 1
                while r_idx < nr:
                    cand = rows[r_idx]
                    c_ne = [s for s in cand if s.text.strip()]
                    if not c_ne:
                        r_idx += 1
                        continue
                    c_top = min(s.top for s in c_ne)
                    c_left = min(s.left for s in c_ne)
                    if is_bullet_row(cand) or is_pure_code_row(cand) or detect_table_header(rows, r_idx) is not None:
                        break
                    if c_top - prev_b_top >= 23 or c_left < 105 or c_ne[0].font.size >= 16:
                        break
                    b_segs.append(render_inline_row(c_ne, code_backticks=True))
                    prev_b_top = max(s.top for s in c_ne)
                    r_idx += 1
                b_txt = join_wrapped_prose(b_segs)
                if b_txt:
                    items.append({"kind": "bullet", "text": b_txt})
                continue

            # 6. Normal prose paragraph (respecting vertical gap >= 23px as paragraph break!)
            p_segs = [render_inline_row(non_empty, code_backticks=True)]
            prev_p_top = row_max_top
            r_idx += 1
            while r_idx < nr:
                cand = rows[r_idx]
                c_ne = [s for s in cand if s.text.strip()]
                if not c_ne:
                    r_idx += 1
                    continue
                c_top = min(s.top for s in c_ne)
                if (
                    is_bullet_row(cand)
                    or is_pure_code_row(cand)
                    or detect_table_header(rows, r_idx) is not None
                    or (c_ne[0].font.is_heavy and (c_ne[0].text.strip() in {"NOTE", "WARNING"} or c_ne[0].font.size >= 14))
                    or (c_ne[0].font.is_medium and c_ne[0].font.size >= 17)
                    or (c_ne[0].font.is_sans and not c_ne[0].font.is_heavy and c_ne[0].font.size >= 16)
                    or re.fullmatch(r"FIGURE\s+\d+\.\d+(?:\s*\([A-Za-z]\))?", "".join(s.text for s in c_ne).strip())
                ):
                    break
                if c_top - prev_p_top >= 23:
                    break
                p_segs.append(render_inline_row(c_ne, code_backticks=True))
                prev_p_top = max(s.top for s in c_ne)
                r_idx += 1
            p_txt = join_wrapped_prose(p_segs)
            if p_txt:
                # Rejoin broken Exercise heading/paragraph cleanly
                items.append({"kind": "para", "text": p_txt})

        # Mark if page ended on a code block so continuation on top of next page merges seamlessly
        if items and items[-1]["kind"] == "code":
            items[-1]["at_page_end"] = True

        # Append any clean bottom-of-page footnotes cleanly as notes after page paragraphs
        if footnote_spans:
            f_rows = group_spans_into_rows(footnote_spans, y_tol=4)
            fn_segs = [render_inline_row(fr, code_backticks=True) for fr in f_rows]
            fn_txt = join_wrapped_prose([s for s in fn_segs if s])
            if fn_txt:
                items.append({"kind": "callout", "alert": "NOTE", "text": fn_txt})

    # Convert structured items into clean Markdown lines
    md_lines: list[str] = []
    for item in items:
        k = item["kind"]
        if k == "heading":
            lvl = item["level"]
            prefix = "#" * lvl
            if md_lines and md_lines[-1] != "":
                md_lines.append("")
            md_lines.append(f"{prefix} {item['text']}")
            md_lines.append("")
        elif k == "table":
            t_lines = format_gfm_table(item["headers"], item["rows"])
            if t_lines:
                if md_lines and md_lines[-1] != "":
                    md_lines.append("")
                md_lines.extend(t_lines)
                md_lines.append("")
        elif k == "code":
            if md_lines and md_lines[-1] != "":
                md_lines.append("")
            md_lines.append("```cpp")
            md_lines.extend(item["lines"])
            md_lines.append("```")
            md_lines.append("")
        elif k == "callout":
            if md_lines and md_lines[-1] != "":
                md_lines.append("")
            md_lines.append(f"> [!{item['alert']}]")
            md_lines.append(f"> {item['text']}")
            md_lines.append("")
        elif k == "bullet":
            md_lines.append(f"- {item['text']}")
        elif k == "para":
            if md_lines and md_lines[-1].startswith("- "):
                md_lines.append("")
            md_lines.append(item["text"])
            md_lines.append("")

    while md_lines and not md_lines[-1].strip():
        md_lines.pop()
    return md_lines


# ---------------------------------------------------------------------------
# Slice-text fallback utilities (retained for text-slice-only courses)
# ---------------------------------------------------------------------------

def clean_pdf_typography(text: str) -> str:
    text = text.replace("-\xad", "-")
    text = text.replace("\xad", "")
    text = text.replace("\u02dc", "~")
    text = text.replace("\u2002", " ").replace("\u2003", " ").replace("\u2009", " ").replace("\xa0", " ")
    text = text.replace("\u27aa", "->").replace("\uf0e8", "->")
    return text


def merge_and_dedupe_slices(slice_paths: list[pathlib.Path]) -> str:
    raw_texts = [clean_pdf_typography(p.read_text(encoding="utf-8", errors="replace")) for p in slice_paths]
    kept_blocks: list[list[str]] = []

    for idx, txt in enumerate(raw_texts):
        lines = txt.split("\n")
        non_empty = [l.strip() for l in lines if l.strip()]

        if idx + 1 < len(raw_texts):
            next_non_empty = [l.strip() for l in raw_texts[idx + 1].split("\n") if l.strip()]
            probe_len = min(15, len(non_empty), len(next_non_empty))
            if probe_len >= 5 and non_empty[:probe_len] == next_non_empty[:probe_len]:
                continue

        if kept_blocks:
            prev = kept_blocks[-1]
            prev_ne = [l.strip() for l in prev if l.strip()]
            max_k = min(20, len(prev_ne), len(non_empty))
            overlap_k = 0
            for k in range(max_k, 2, -1):
                if prev_ne[-k:] == non_empty[:k]:
                    overlap_k = k
                    break
            if overlap_k > 0:
                dropped = 0
                cut_idx = 0
                for j, l in enumerate(lines):
                    if l.strip():
                        dropped += 1
                        if dropped == overlap_k:
                            cut_idx = j + 1
                            break
                lines = lines[cut_idx:]

        kept_blocks.append(lines)

    merged: list[str] = []
    for blk in kept_blocks:
        merged.extend(blk)
    return "\n".join(merged)


def count_source_words_from_slices(slice_dir: pathlib.Path) -> int:
    slice_paths = sorted(slice_dir.glob("*.txt"))
    merged = merge_and_dedupe_slices(slice_paths)
    # Strip running headers/page numbers minimally for fair baseline word comparison
    cleaned_words = 0
    for line in merged.splitlines():
        s = line.strip()
        if not s:
            continue
        if s.startswith("CHAPTER ") or re.fullmatch(r"\d+\s*\|\s*CHAPTER\s+\d+.*", s):
            continue
        if re.fullmatch(r".*\|\s*\d+", s) and len(s) < 60:
            continue
        cleaned_words += len(s.split())
    return cleaned_words


# ---------------------------------------------------------------------------
# Interactive block extraction & recovery
# ---------------------------------------------------------------------------

def extract_interactive_blocks(chapter_dir: pathlib.Path, chapter_id: str) -> list[InteractiveBlock]:
    lesson_md_path = chapter_dir / "lesson.md"
    lines = lesson_md_path.read_text(encoding="utf-8").splitlines() if lesson_md_path.is_file() else []
    blocks: list[InteractiveBlock] = []
    seen_ids: set[str] = set()

    cur_kind: str | None = None
    cur_attrs: str = ""
    cur_lines: list[str] = []

    upgrades = DIAGRAM_UPGRADES.get(chapter_id, {})

    for ln in lines:
        s = ln.strip()
        if cur_kind is None:
            m = re.match(r"^:::(diagram|check|plugin:[^\n{]+|exercise)\{([^\n}]+)\}$", s)
            if m:
                cur_kind = "plugin" if m.group(1).startswith("plugin:") else m.group(1)
                cur_attrs = m.group(2)
                cur_lines = [ln]
        else:
            cur_lines.append(ln)
            if s == ":::":
                id_m = re.search(r'(?:id|caption)="([^"]+)"', cur_attrs)
                key = id_m.group(1) if id_m else cur_attrs
                seen_ids.add(key)
                raw = upgrades.get(key, "\n".join(cur_lines))
                blocks.append(InteractiveBlock(kind=cur_kind, key=key, raw=raw))
                cur_kind = None
                cur_attrs = ""
                cur_lines = []

    # Recover any exercise directory missing from lesson.md
    ex_dir = chapter_dir / "exercises"
    if ex_dir.is_dir():
        for ex_sub in sorted(ex_dir.iterdir()):
            ex_json = ex_sub / "exercise.json"
            if not ex_json.is_file():
                continue
            meta = json.loads(ex_json.read_text(encoding="utf-8"))
            ex_id = meta.get("id", ex_sub.name)
            diff = meta.get("difficulty", "medium")
            if ex_id not in seen_ids:
                raw = f':::exercise{{id="{ex_id}" difficulty="{diff}" path="exercises/{ex_sub.name}"}}\n:::'
                blocks.append(InteractiveBlock(kind="exercise", key=ex_id, raw=raw))
                seen_ids.add(ex_id)

    return blocks


CHAPTER_CONFIGS = {
    "01-crash-course": {
        "slice_dir": "chapter-1-a-crash-course-in-c-and-the-stan",
        "steps": [
            ("s01-hello-modules-and-pipeline", "C++ Crash Course: Hello World, Modules, I/O Streams, and the Build Pipeline", r"^C\+\+\s+CRASH\s+COURSE$"),
            ("s02-namespaces-literals-and-variables", "Namespaces, Literals, Variables, Built-In Types, and std::byte", r"^Namespaces$"),
            ("s03-limits-floats-and-operators", "Numerical Limits, Zero Initialization, Casts, Floats, and Operators", r"^Numerical Limits$"),
            ("s04-enums-structs-and-conditionals", "Enumerations, First Custom Module Struct, Conditionals, and <=>", r"^Enumerations$"),
            ("s05-functions-and-attributes", "Functions, Return Type Deduction, Overloading, __func__, and Attributes", r"^Functions$"),
            ("s06-containers-optional-bindings-and-loops", "C Arrays, std::array, vector, pair, optional, Bindings, Loops, and Strings", r"^C-Style Arrays$"),
            ("s07-oop-classes-scope-and-initialization", "Object-Oriented Classes, Scope Resolution, Uniform & Designated Initializers", r"^C\+\+\s+as\s+an\s+Object-Oriented\s+Language$"),
            ("s08-stack-free-store-and-pointers", "Stack vs. Free Store, Pointers, Dynamic Arrays, and nullptr", r"^Pointers\s+and\s+Dynamic\s+Memory$"),
            ("s09-const-correctness-and-casts", "The Use of const, Pointer Indirection Rules, Inspectors, and const_cast", r"^The Use of const$"),
            ("s10-references-and-zero-copy-returns", "References, Lifetime Extension, Reference Params, NRVO, and Zero-Copy Returns", r"^References$"),
            ("s11-type-aliases-auto-decltype-and-exceptions", "Exceptions, Type Aliases vs typedef, auto/decltype, and the Standard Library", r"^Exceptions$"),
            ("s12-employee-records-capstone", "Your First Bigger C++ Program: Employee Records System, Summary, and Exercises", r"^YOUR\s+FIRST\s+BIGGER\s+C\+\+\s+PROGRAM$"),
        ],
        "anchors": {
            "C++23 3-Phase Build & Module Pipeline": ("s01-hello-modules-and-pipeline", "Preprocessor Directives"),
            "c01-modules-vs-headers": ("s01-hello-modules-and-pipeline", "Returning from a Function"),
            "c01b-namespaces-and-byte": ("s02-namespaces-literals-and-variables", None),
            "c02-limits-predict": ("s03-limits-floats-and-operators", "Zero Initialization"),
            "c03-spaceship-ordering": ("s04-enums-structs-and-conditionals", None),
            "c03b-attributes-nodiscard": ("s05-functions-and-attributes", None),
            "c04-optional-spot-bug": ("s06-containers-optional-bindings-and-loops", "Structured Bindings"),
            "ex1-employee-struct": ("s07-oop-classes-scope-and-initialization", None),
            "Stack vs Free Store & const Pointer Rules": ("s08-stack-free-store-and-pointers", "Working with Pointers"),
            "c04b-stack-vs-free-store": ("s08-stack-free-store-and-pointers", None),
            "c05-const-pointer-quiz": ("s09-const-correctness-and-casts", None),
            "iv1-const-ptr-vs-ref": ("s10-references-and-zero-copy-returns", None),
            "iv2-nrvo-and-dangling-ref": ("s10-references-and-zero-copy-returns", None),
            "ex2-airline-ticket": ("s10-references-and-zero-copy-returns", None),
            "iv3-auto-type-deduction-traps": ("s11-type-aliases-auto-decltype-and-exceptions", None),
            "ex3-employee-records": ("s12-employee-records-capstone", None),
        },
    },
    "02-strings-and-string-views": {
        "slice_dir": "chapter-2-working-with-strings-and-string",
        "steps": [
            ("s01-dynamic-c-strings", "Dynamic C-Style Strings, Allocation Math, and Pitfalls", r"^DYNAMIC\s+STRINGS$"),
            ("s02-string-literals-pooling-and-raw", "String Literals, Literal Pooling, and Raw String Literals", r"^String Literals$"),
            ("s03-cpp-std-string-and-literals", "The C++ std::string Class, Operations, s Literals, and CTAD", r"^The C\+\+ std::string Class$"),
            ("s04-numeric-conversions", "High-Level vs. Low-Level (<charconv>) Numeric Conversions", r"^Numeric Conversions$"),
            ("s05-std-string-view-and-nonstandard", "Non-Owning std::string_view Semantics, Temporary Traps, and Nonstandard Strings", r"^The std::string_view Class$"),
            ("s06-formatting-and-specifiers", "Formatting and Printing Strings (std::format, std::println, Specifiers)", r"^FORMATTING\s+AND\s+PRINTING\s+STRINGS$"),
            ("s07-escaped-ranges-and-custom-formatter", "C++23 Escaped Formatting, Ranges, Custom std::formatter, and Exercises", r"^Formatting Escaped Characters and Strings$"),
        ],
        "anchors": {
            "c00-cstr-null-terminator": ("s01-dynamic-c-strings", None),
            "c01-raw-string-sizeof": ("s02-string-literals-pooling-and-raw", None),
            "c01b-std-string-literals": ("s03-cpp-std-string-and-literals", None),
            "ex1-string-basics": ("s04-numeric-conversions", None),
            "std::string (Owning) vs std::string_view (Non-Owning Window & Dangling Trap)": ("s05-std-string-view-and-nonstandard", "Nonstandard Strings"),
            "c02-string-view-bug": ("s05-std-string-view-and-nonstandard", None),
            "ex2-string-view-parser": ("s05-std-string-view-and-nonstandard", None),
            "c03-format-predict": ("s06-formatting-and-specifiers", None),
            "iv1-string-view-vs-const-ref": ("s07-escaped-ranges-and-custom-formatter", None),
            "iv2-charconv-vs-stoi-and-format-consteval": ("s07-escaped-ranges-and-custom-formatter", None),
            "ex3-format-and-from-chars": ("s07-escaped-ranges-and-custom-formatter", None),
        },
    },
    "03-coding-with-style": {
        "slice_dir": "chapter-3-coding-with-style",
        "steps": [
            ("s01-importance-of-look-and-feel", "The Importance of Looking Good & Commenting to Explain Usage", r"^THE IMPORTANCE OF LOOKING GOOD$"),
            ("s02-comment-meta-styles-and-self-doc", "Commenting Meta-Information, Comment Styles, Doxygen, and Self-Documenting Code", r"^Commenting to Convey Meta-[Ii]nformation$"),
            ("s03-decomposition-and-refactoring", "Decomposition, Cruft, Refactoring, and Decomposition by Design", r"^DECOMPOSITION$"),
            ("s04-naming-rules-and-conventions", "C++ Identifier Rules, Good vs. Bad Names, Prefixes, and Hungarian Notation", r"^NAMING$"),
            ("s05-using-language-features-with-style", "Using Language Features with Style (<numbers>, References, Exceptions)", r"^USING LANGUAGE FEATURES WITH STYLE$"),
            ("s06-formatting-and-team-challenges", "Formatting Debates, Tabs vs. Spaces, Stylistic Challenges, and Exercises", r"^FORMATTING$"),
        ],
        "anchors": {
            "c01-comment-quality": ("s01-importance-of-look-and-feel", None),
            "c03-display-current-comments": ("s02-comment-meta-styles-and-self-doc", None),
            "Functional Decomposition: Monolith vs Cohesive Helpers": ("s03-decomposition-and-refactoring", "Decomposition through"),
            "ex2-decompose-report": ("s03-decomposition-and-refactoring", None),
            "c02-reserved-names": ("s04-naming-rules-and-conventions", None),
            "ex1-naming-and-consts": ("s04-naming-rules-and-conventions", None),
            "iv1-evaluation-order-and-ub": ("s05-using-language-features-with-style", None),
            "iv2-const-cast-boundary-vs-unwinding": ("s06-formatting-and-team-challenges", None),
            "ex3-defensive-refactor": ("s06-formatting-and-team-challenges", None),
        },
    },
    "04-designing-professional-cpp-programs": {
        "slice_dir": "chapter-4-designing-professional-c-program",
        "steps": [
            ("s01-importance-of-design", "What Is Programming Design & The Importance of Designing Before Coding", r"^WHAT IS PROGRAMMING DESIGN\?$"),
            ("s02-abstraction-and-reuse", "Designing for C++ and Two Fundamental Design Rules: Abstraction & Reuse", r"^DESIGNING FOR C\+\+$"),
            ("s03-reusing-code-bigo-and-ecosystems", "Reusing Code, Big-O Complexity, Licensing, and Vetting Quality", r"^REUSING EXISTING CODE$"),
            ("s04-open-source-and-chess-mvc-architecture", "Open Source, The C++ Standard Library, Requirements, and Chess MVC Subsystems", r"^The Open-Source Movements$"),
            ("s05-chess-hierarchies-data-structures-and-sequence", "Chess Threading, Class Hierarchies, Patterns Table, and Sequence Diagram", r"^Choose Threading Models$"),
            ("s06-error-handling-architecture-and-drills", "Subsystem Error Handling, Strategy ErrorLogger, Summary, and Exercises", r"^Specify Error Handling for Each Subsystem$"),
        ],
        "anchors": {
            "Figs 4.1–4.2: Coding Classes in Isolation Before Designing": ("s01-importance-of-design", None),
            "c01-design-vs-coding": ("s01-importance-of-design", None),
            "ex1-card-deck-abstraction": ("s02-abstraction-and-reuse", None),
            "Fig 4.3 Concept: Relative Growth Rates of Common Big-O Classes": ("s03-reusing-code-bigo-and-ecosystems", "Big-O"),
            "c02-bigo-complexity": ("s03-reusing-code-bigo-and-ecosystems", None),
            "Figs 4.4 & 4.5 Concept: Chess MVC Feedback Loop & Subsystem Interactions": ("s04-open-source-and-chess-mvc-architecture", "Subsystem Requirements"),
            "ex2-gameboard-template-reuse": ("s04-open-source-and-chess-mvc-architecture", None),
            "Figs 4.6 & 4.7 Concept: ChessPiece & ChessBoardView Hierarchies": ("s05-chess-hierarchies-data-structures-and-sequence", "Specify Classes,"),
            "Fig 4.8 Concept: Partial Chess Sequence Diagram (One Player Turn)": ("s05-chess-hierarchies-data-structures-and-sequence", None),
            "c03-mvc-and-patterns": ("s05-chess-hierarchies-data-structures-and-sequence", None),
            "iv1-abstraction-vs-reuse-design": ("s06-error-handling-architecture-and-drills", None),
            "iv2-bigo-amortized-and-mvc": ("s06-error-handling-architecture-and-drills", None),
            "ex3-strategy-error-logger": ("s06-error-handling-architecture-and-drills", None),
        },
    },
    "05-designing-with-classes": {
        "slice_dir": "chapter-5-designing-with-classes",
        "steps": [
            ("s01-procedural-vs-oop-philosophy", "Thinking Procedurally vs. The Object-Oriented Philosophy", r"^AM I THINKING PROCEDURALLY\?$"),
            ("s02-living-in-a-world-of-classes", "Living in a World of Classes: Over-Classification vs. Overly General Classes", r"^LIVING IN A WORLD OF CLASSES$"),
            ("s03-has-a-and-is-a-relationships", "Class Relationships: Has-a (Aggregation vs. Composition), Is-a, and Polymorphism", r"^CLASS RELATIONSHIPS$"),
            ("s04-fine-line-has-a-vs-is-a-and-not-a", "The Fine Line Between Has-a and Is-a (LSP) & The Not-a Relationship", r"^The Fine Line Between Has-a and Is-a$"),
            ("s05-hierarchies-multiple-inheritance-and-mixins", "Hierarchies, Multiple Inheritance, Mixin Classes, Summary, and Exercises", r"^Hierarchies$"),
        ],
        "anchors": {
            "Figs 5.1 & 5.2: UML Multiplicities (StockQuoteCollection & Orange/Seed)": ("s01-procedural-vs-oop-philosophy", None),
            "c01-oop-vs-procedural": ("s01-procedural-vs-oop-philosophy", None),
            "ex1-racing-car-composition": ("s02-living-in-a-world-of-classes", None),
            "Figs 5.3 & 5.4: Has-a (Aggregation & Composition) vs Is-a (Inheritance)": ("s03-has-a-and-is-a-relationships", "Inheritance Techniques"),
            "c02-aggregation-vs-composition": ("s03-has-a-and-is-a-relationships", None),
            "ex2-polymorphic-zoo-and-drivers": ("s03-has-a-and-is-a-relationships", None),
            "Figs 5.5 & 5.6: MultiAssociativeArray — Bad Is-a vs. Clean Has-a": ("s04-fine-line-has-a-vs-is-a-and-not-a", "The Not-a Relationship"),
            "c03-lsp-and-not-a": ("s04-fine-line-has-a-vs-is-a-and-not-a", None),
            "Figs 5.9, 5.10 & 5.11: Functional Hierarchy vs. Multiple Inheritance Lattice vs. Mixin Idea": ("s05-hierarchies-multiple-inheritance-and-mixins", "Multiple Inheritance"),
            "iv1-composition-vs-inheritance-and-lsp": ("s05-hierarchies-multiple-inheritance-and-mixins", None),
            "iv2-multiple-inheritance-vs-mixins": ("s05-hierarchies-multiple-inheritance-and-mixins", None),
            "ex3-multi-associative-and-hr-hierarchy": ("s05-hierarchies-multiple-inheritance-and-mixins", None),
        },
    },
    "06-designing-for-reuse": {
        "slice_dir": "chapter-6-designing-for-reuse",
        "steps": [
            ("s01-reuse-philosophy-and-abstraction", "The Reuse Philosophy & Designing Reusable Code with Abstraction", r"^THE REUSE PHILOSOPHY$"),
            ("s02-structuring-code-srp-mixins-and-ui", "Structuring Code for Optimal Reuse: SRP, Mixin Templates, and UI Decoupling", r"^Structure Your Code for Optimal Reuse$"),
            ("s03-templates-safeguards-and-ocp", "Generic Templates vs. void*/any, Checks & Safeguards, and Open/Closed Extensibility", r"^Use Templates for Generic Data Structures and Algorithms$"),
            ("s04-usable-and-general-interfaces", "Designing Usable & General-Purpose Interfaces (Hyrum's Law, KISS, ISP)", r"^Design Usable Interfaces$"),
            ("s05-iteration-and-solid-summary", "Designing a Successful Abstraction, The SOLID Principles, Summary, and Exercises", r"^Designing a Successful Abstraction$"),
        ],
        "anchors": {
            "c01-abstraction-and-handles": ("s01-reuse-philosophy-and-abstraction", None),
            "Figs 6.1 & 6.2: Separating Orthogonal Capabilities with the SelfDrivable<T> Template Mixin": ("s02-structuring-code-srp-mixins-and-ui", "Use Aggregation to Separate"),
            "ex1-self-drivable-mixin-and-srp": ("s02-structuring-code-srp-mixins-and-ui", None),
            "c02-templates-vs-inheritance-and-dbc": ("s03-templates-safeguards-and-ocp", None),
            "ex2-ocp-shape-renderer-and-safeguards": ("s03-templates-safeguards-and-ocp", None),
            "c02b-hyrum-and-isp": ("s04-usable-and-general-interfaces", None),
            "SOLID Principles Across Chapters 4–6": ("s05-iteration-and-solid-summary", "SUMMARY"),
            "c03-solid-and-hyrums-law": ("s05-iteration-and-solid-summary", None),
            "iv1-solid-principles-in-cpp": ("s05-iteration-and-solid-summary", None),
            "iv2-interface-design-hyrum-and-pimpl": ("s05-iteration-and-solid-summary", None),
            "ex3-isp-dip-reusable-storage-and-fraction": ("s05-iteration-and-solid-summary", None),
        },
    },
    "07-memory-management": {
        "slice_dir": "chapter-7-memory-management",
        "steps": [
            ("s01-dynamic-memory-and-arrays", "Working with Dynamic Memory, Allocation/Deallocation, Arrays, and Pointers", r"^WORKING WITH DYNAMIC MEMORY$"),
            ("s02-array-pointer-duality-and-low-level", "Array-Pointer Duality, Pointer Arithmetic, Custom Memory Management, and Object Pools", r"^ARRAY-POINTER DUALITY$"),
            ("s03-common-memory-pitfalls", "Common Memory Pitfalls: Buffer Overflows, Leaks (CRTDBG/Valgrind), and Double-Deletion", r"^COMMON MEMORY PITFALLS$"),
            ("s04-unique-ptr-ownership", "Smart Pointers: std::unique_ptr, C-Style Arrays, and Custom Deleters", r"^SMART POINTERS$"),
            ("s05-shared-ptr-and-weak-ptr", "Shared Ownership: std::shared_ptr, Reference Counting, Aliasing, and std::weak_ptr", r"^shared_ptr$"),
            ("s06-smart-ptr-interop-drills-and-capstone", "Passing/Returning Smart Pointers, enable_shared_from_this, C Interop, Summary, and Exercises", r"^Passing to Functions$"),
        ],
        "anchors": {
            "Stack Frame vs. Free Store & Smart Pointer Ownership": ("s01-dynamic-memory-and-arrays", "Allocation and Deallocation"),
            "c01-new-delete-array-mismatch": ("s01-dynamic-memory-and-arrays", None),
            "c02-pointer-arithmetic-and-decay": ("s02-array-pointer-duality-and-low-level", None),
            "c03-spot-oob-and-leak": ("s03-common-memory-pitfalls", "Double-Deletion"),
            "ex1-safe-memory-and-fill": ("s03-common-memory-pitfalls", None),
            "c04-unique-ptr-move-vs-copy": ("s04-unique-ptr-ownership", None),
            "ex2-point3d-unique-ptr": ("s04-unique-ptr-ownership", None),
            "shared_ptr Control Block & weak_ptr Cycle Breaker": ("s05-shared-ptr-and-weak-ptr", "weak_ptr"),
            "c05-weak-ptr-cycle-breaker": ("s05-shared-ptr-and-weak-ptr", None),
            "iv1-unique-vs-shared-and-make-shared": ("s06-smart-ptr-interop-drills-and-capstone", None),
            "iv2-weak-ptr-cycles-and-out-ptr": ("s06-smart-ptr-interop-drills-and-capstone", None),
            "ex3-resource-graph-and-weak-cache": ("s06-smart-ptr-interop-drills-and-capstone", None),
        },
    },
    "08-gaining-proficiency-with-classes": {
        "slice_dir": "chapter-8-gaining-proficiency-with-classes",
        "steps": [
            ("s01-writing-classes-and-this", "Introducing SpreadsheetCell, Writing Classes, Access Control, and the this Pointer", r"^INTRODUCING THE SPREADSHEET EXAMPLE$"),
            ("s02-object-creation-and-constructors", "Object Life Cycles, Writing/Using Constructors, and Default Constructors", r"^UNDERSTANDING OBJECT LIFE CYCLES$"),
            ("s03-ctor-initializers-and-order", "Constructor Initializers (Ctor-Initializers) and Member Initialization Order", r"^Constructor Initializers aka Ctor-Initializers$"),
            ("s04-copy-initlist-delegating-explicit", "Copy Constructors, Initializer-List, Delegating, and Explicit Constructors", r"^Copy Constructors$"),
            ("s05-destruction-and-copy-assignment", "Object Destruction and Copy Assignment (operator=)", r"^Object Destruction$"),
            ("s06-copy-vs-assign-drills-and-capstone", "Copying vs. Assignment, Return Values, Object Members, Summary, and Exercises", r"^Distinguishing Copying from Assignment$"),
        ],
        "anchors": {
            "c01-access-control-and-this": ("s01-writing-classes-and-this", None),
            "c02-default-ctor-suppression": ("s02-object-creation-and-constructors", None),
            "ex1-person-constructors": ("s02-object-creation-and-constructors", None),
            "c03-ctor-init-declaration-order": ("s03-ctor-initializers-and-order", None),
            "Object Life Cycle: Construction, Copy/Assign, and Destruction": ("s04-copy-initlist-delegating-explicit", "Summary of Compiler-Generated"),
            "c04-explicit-and-delegating-ctors": ("s04-copy-initlist-delegating-explicit", None),
            "ex2-person-delegating-initials": ("s04-copy-initlist-delegating-explicit", None),
            "c05-copy-ctor-vs-copy-assign": ("s05-destruction-and-copy-assignment", None),
            "iv1-ctor-init-order-and-explicit": ("s06-copy-vs-assign-drills-and-capstone", None),
            "iv2-copy-ctor-vs-assignment-and-rule-of-zero": ("s06-copy-vs-assign-drills-and-capstone", None),
            "ex3-traced-spreadsheet-cell-lifecycle": ("s06-copy-vs-assign-drills-and-capstone", None),
        },
    },
    "09-mastering-classes-and-objects": {
        "slice_dir": "chapter-9-mastering-classes-and-objects",
        "steps": [
            ("s01-friends-and-dynamic-spreadsheet", "Friends, Dynamic Memory in Objects, Destructors, and Copy-and-Swap", r"^FRIENDS$"),
            ("s02-move-semantics-and-rvalues", "Rvalue References, Decay Copy, Move Semantics, std::move, and Optimal Passing", r"^Handling Moving with Move Semantics$"),
            ("s03-member-functions-const-and-ref-qualifiers", "static/const/mutable Member Functions, Overloading, Ref-Qualifiers, Inline, and Default Args", r"^MORE ABOUT MEMBER FUNCTIONS$"),
            ("s04-constexpr-and-consteval-classes", "Compile-Time Evaluation: constexpr, consteval, and constexpr Classes", r"^CONSTEXPR AND CONSTEVAL$"),
            ("s05-data-members-nested-and-enums", "static/inline/constexpr/Reference Data Members, Nested Classes, and Class Enums", r"^DIFFERENT KINDS OF DATA MEMBERS$"),
            ("s06-operator-overloading-arithmetic", "Operator Overloading: Member vs. Global Arithmetic & Shorthand Operators", r"^OPERATOR OVERLOADING$"),
            ("s07-comparison-operators-and-spaceship", "Comparison Operators: Pre-C++20 vs. C++20/23 <=> and Compiler-Generated Comparisons", r"^Overloading Comparison Operators$"),
            ("s08-stable-interfaces-pimpl-and-capstone", "Building Stable Interfaces (Pimpl Idiom), Summary, and Exercises", r"^BUILDING STABLE INTERFACES$"),
        ],
        "anchors": {
            "c01-copy-and-swap-and-friends": ("s01-friends-and-dynamic-spreadsheet", None),
            "Rule of Five & Copy-and-Swap vs. Move Semantics": ("s02-move-semantics-and-rvalues", "Implementing Move Semantics"),
            "c02-move-and-noexcept": ("s02-move-semantics-and-rvalues", "Rule of Zero"),
            "ex1-movable-person-and-ref-qualifiers": ("s02-move-semantics-and-rvalues", None),
            "c03-const-mutable-and-ref-qualifiers": ("s03-member-functions-const-and-ref-qualifiers", None),
            "c04-constexpr-vs-consteval": ("s04-constexpr-and-consteval-classes", None),
            "c05-inline-static-and-nested": ("s05-data-members-nested-and-enums", None),
            "c06-global-vs-member-operator-plus": ("s06-operator-overloading-arithmetic", None),
            "c07-spaceship-default-comparisons": ("s07-comparison-operators-and-spaceship", None),
            "ex2-comparable-person-and-cell-ops": ("s07-comparison-operators-and-spaceship", None),
            "Pimpl (Interface / Implementation) Binary Stability Boundary": ("s08-stable-interfaces-pimpl-and-capstone", "SUMMARY"),
            "iv1-rule-of-five-noexcept-and-copy-and-swap": ("s08-stable-interfaces-pimpl-and-capstone", None),
            "iv2-pimpl-and-optimal-argument-passing": ("s08-stable-interfaces-pimpl-and-capstone", None),
            "ex3-pimpl-person-and-spreadsheet-grid": ("s08-stable-interfaces-pimpl-and-capstone", None),
        },
    },
    "10-discovering-inheritance-techniques": {
        "slice_dir": "chapter-10-discovering-inheritance-techniq",
        "steps": [
            ("s01-extending-classes-and-virtual-override", "Extending Classes, Access Specifiers, virtual/override/final, and the vtable", r"^BUILDING CLASSES WITH INHERITANCE$"),
            ("s02-inheritance-for-reuse-and-parents", "Inheritance for Reuse, Parent Constructors/Destructors, Virtual-in-Ctor Pitfall, and Slicing", r"^INHERITANCE FOR REUSE$"),
            ("s03-polymorphic-spreadsheet-cells", "Inheritance for Polymorphism: Abstract Base Classes, Pure virtual, and SpreadsheetCell", r"^INHERITANCE FOR POLYMORPHISM$"),
            ("s04-multiple-inheritance-and-ambiguity", "Multiple Inheritance, Name Ambiguity, and Ambiguous Base Classes", r"^MULTIPLE INHERITANCE$"),
            ("s05-covariant-returns-and-inherited-ctors", "Covariant Return Types, Overload Hiding, and Inherited Constructors (using Base::Base)", r"^INTERESTING AND OBSCURE INHERITANCE ISSUES$"),
            ("s06-special-overriding-and-copy-in-derived", "Special Overriding Cases (static/private/default args), Derived Copy/Assign, and RTTI", r"^Special Cases in Overriding Member Functions$"),
            ("s07-nonpublic-and-virtual-base-classes", "Non-public Inheritance and Virtual Base Classes (Diamond Resolution)", r"^Non-public Inheritance$"),
            ("s08-casts-drills-and-capstone", "C++ Casts (static_cast, reinterpret_cast, dynamic_cast, std::bit_cast), Summary, and Exercises", r"^CASTS$"),
        ],
        "anchors": {
            "vtable Dispatch & Object Slicing vs. Polymorphic References": ("s01-extending-classes-and-virtual-override", "The Truth about virtual"),
            "c01-virtual-destructor-and-override": ("s01-extending-classes-and-virtual-override", None),
            "c02-ctor-dtor-order-and-slicing": ("s02-inheritance-for-reuse-and-parents", None),
            "ex1-hr-hierarchy-and-overrides": ("s02-inheritance-for-reuse-and-parents", None),
            "c03-pure-virtual-and-abstract-base": ("s03-polymorphic-spreadsheet-cells", None),
            "ex2-polymorphic-spreadsheet-cells": ("s03-polymorphic-spreadsheet-cells", None),
            "c04-multiple-inheritance-ambiguity": ("s04-multiple-inheritance-and-ambiguity", None),
            "c05-covariant-return-and-using-base": ("s05-covariant-returns-and-inherited-ctors", None),
            "c06-default-args-static-binding-and-rtti": ("s06-special-overriding-and-copy-in-derived", None),
            "Diamond Inheritance: Duplicated Base vs. Virtual Base Class": ("s07-nonpublic-and-virtual-base-classes", None),
            "c07-virtual-base-diamond": ("s07-nonpublic-and-virtual-base-classes", None),
            "iv1-vtable-virtual-dtor-and-slicing": ("s08-casts-drills-and-capstone", None),
            "iv2-dynamic-cast-bit-cast-and-virtual-base": ("s08-casts-drills-and-capstone", None),
            "ex3-polymorphic-hr-promotions-and-casts": ("s08-casts-drills-and-capstone", None),
        },
    },
    "11-modules-header-files-and-misc": {
        "slice_dir": "chapter-11-modules-header-files-and-miscel",
        "steps": [
            ("s01-modules-interfaces-and-visibility", "Modules: Standard Named Modules, Interfaces, Implementations, and Visibility vs. Reachability", r"^MODULES$"),
            ("s02-submodules-partitions-and-fragments", "Submodules, Module Partitions, Private Module Fragments, and Header Units", r"^Submodules$"),
            ("s03-preprocessor-directives-and-macros", "Preprocessor Directives, Conditional Compilation, and Why Macros Are Dangerous", r"^PREPROCESSOR DIRECTIVES$"),
            ("s04-linkage-odr-and-header-files", "Linkage (Internal vs. External, extern), One Definition Rule (ODR), Header Files, and Feature-Test Macros", r"^LINKAGE$"),
            ("s05-static-keyword-and-init-order", "The static Keyword (Class Members, Function Locals) and Nonlocal Init/Destruction Order", r"^THE STATIC KEYWORD$"),
            ("s06-c-varargs-drills-and-capstone", "C-Style Variable-Length Argument Lists, Summary, and Exercises", r"^C-STYLE VARIABLE-LENGTH ARGUMENT LISTS$"),
        ],
        "anchors": {
            "C++23 Module Structure: Primary Interface, Partitions & Private Fragment": ("s01-modules-interfaces-and-visibility", "Splitting Interface from Implementation"),
            "c01-visibility-vs-reachability": ("s01-modules-interfaces-and-visibility", None),
            "c02-partitions-and-private-fragment": ("s02-submodules-partitions-and-fragments", "Header Units"),
            "ex1-simulator-split-module": ("s02-submodules-partitions-and-fragments", None),
            "c03-preprocessor-macro-pitfalls": ("s03-preprocessor-directives-and-macros", None),
            "ex2-preprocessor-guards-and-linkage": ("s04-linkage-odr-and-header-files", None),
            "c04-odr-linkage-and-extern": ("s04-linkage-odr-and-header-files", "HEADER FILES"),
            "c05-static-init-fiasco": ("s05-static-keyword-and-init-order", None),
            "iv1-modules-partitions-vs-headers-odr": ("s06-c-varargs-drills-and-capstone", None),
            "iv2-linkage-static-init-order-and-macros": ("s06-c-varargs-drills-and-capstone", None),
            "ex3-partitioned-simulator-with-internals": ("s06-c-varargs-drills-and-capstone", None),
        },
    },
    "12-writing-generic-code-with-templates": {
        "slice_dir": "chapter-12-writing-generic-code-with-templ",
        "steps": [
            ("s01-overview-and-class-templates", "Overview of Templates, Writing the Grid<T> Class Template, and Instantiation Rules", r"^OVERVIEW OF TEMPLATES$"),
            ("s02-template-parameters-nttp-and-ctad", "Template Parameters, Non-Type Template Parameters (NTTPs), Defaults, and CTAD", r"^Template Parameters$"),
            ("s03-member-function-templates-and-deducing-this", "Member Function Templates, Cross-Type Conversions, and Deducing this", r"^Member Function Templates$"),
            ("s04-specialization-inheritance-and-aliases", "Class Template Specialization, Deriving from Class Templates, Inheritance vs. Specialization, and Alias Templates", r"^Class Template Specialization$"),
            ("s05-function-and-variable-templates", "Function Templates, Deduction, Return Types, Abbreviated Syntax, and Variable Templates", r"^FUNCTION TEMPLATES$"),
            ("s06-concepts-and-requires-expressions", "C++20/23 Concepts: Syntax, requires Expressions, Standard Concepts, and Type-Constrained auto", r"^CONCEPTS$"),
            ("s07-type-constraints-subsumption-and-capstone", "Type Constraints, Constraint Subsumption, Constrained Specialization, Best Practices, Summary, and Exercises", r"^Type Constraints and Function Templates$"),
        ],
        "anchors": {
            "c01-selective-instantiation-and-header-defs": ("s01-overview-and-class-templates", None),
            "Template Instantiation, Specialization & CTAD Resolution Flow": ("s02-template-parameters-nttp-and-ctad", "Class Template Argument Deduction"),
            "c02-nttp-and-ctad": ("s02-template-parameters-nttp-and-ctad", None),
            "c03-member-templates-and-deducing-this": ("s03-member-function-templates-and-deducing-this", None),
            "c04-specialization-vs-inheritance": ("s04-specialization-inheritance-and-aliases", "Alias Templates"),
            "ex1-key-value-pair-and-specialization": ("s04-specialization-inheritance-and-aliases", None),
            "c05-abbreviated-fn-templates-and-auto-return": ("s05-function-and-variable-templates", None),
            "C++20/23 Concept & Constraint Subsumption Hierarchy": ("s06-concepts-and-requires-expressions", "Predefined Standard Concepts"),
            "c06-requires-expressions-and-concepts": ("s06-concepts-and-requires-expressions", None),
            "ex2-constrained-kv-and-find-template": ("s06-concepts-and-requires-expressions", None),
            "iv1-templates-instantiation-and-specialization": ("s07-type-constraints-subsumption-and-capstone", None),
            "iv2-concepts-requires-and-subsumption": ("s07-type-constraints-subsumption-and-capstone", None),
            "ex3-concept-concat-and-generic-grid": ("s07-type-constraints-subsumption-and-capstone", None),
        },
    },
    "13-demystifying-cpp-io": {
        "slice_dir": "chapter-13-demystifying-c-i-o",
        "steps": [
            ("s01-streams-and-output", "Using Streams, Sources/Destinations, Output Basics, Errors, and Output Manipulators", r"^USING STREAMS$"),
            ("s02-input-streams-objects-and-manipulators", "Input with Streams, Input Errors, Member Functions, Object I/O, and Custom Manipulators", r"^Input with Streams$"),
            ("s03-string-and-span-streams", "String Streams (ostringstream/istringstream) and C++23 Span-Based Streams (spanstream)", r"^STRING STREAMS$"),
            ("s04-file-streams-seeking-and-linking", "File Streams, Text vs. Binary Mode, seek/tell Positioning, Stream Linking, and Reading Whole Files", r"^FILE STREAMS$"),
            ("s05-bidirectional-io-and-filesystem-paths", "Bidirectional I/O and the Filesystem Support Library (path, directory_entry)", r"^BIDIRECTIONAL I/O$"),
            ("s06-filesystem-iteration-drills-and-capstone", "Filesystem Helpers, Directory Iteration, Summary, and Exercises", r"^Helper Functions$"),
        ],
        "anchors": {
            "C++ Stream Hierarchy & Buffering Pipeline": ("s01-streams-and-output", "Output with Streams"),
            "c01-stream-buffering-and-manipulators": ("s01-streams-and-output", None),
            "c02-input-stream-states-and-getline": ("s02-input-streams-objects-and-manipulators", "Custom Manipulators"),
            "ex1-person-stream-output-and-io": ("s02-input-streams-objects-and-manipulators", None),
            "c03-stringstream-and-spanstream": ("s03-string-and-span-streams", None),
            "c04-file-modes-and-seek-tell": ("s04-file-streams-seeking-and-linking", "Linking Streams Together"),
            "ex2-quoted-person-file-database": ("s04-file-streams-seeking-and-linking", None),
            "c05-bidirectional-and-fs-path": ("s05-bidirectional-io-and-filesystem-paths", None),
            "iv1-stream-states-buffering-and-quoted-io": ("s06-filesystem-iteration-drills-and-capstone", None),
            "iv2-bidirectional-io-and-std-filesystem": ("s06-filesystem-iteration-drills-and-capstone", None),
            "ex3-filesystem-directory-person-store": ("s06-filesystem-iteration-drills-and-capstone", None),
        },
    },
    "14-handling-errors": {
        "slice_dir": "chapter-14-handling-errors",
        "steps": [
            ("s01-errors-and-exception-mechanics", "Errors and Exceptions, Throwing/Catching by const&, Uncaught Exceptions, and noexcept", r"^ERRORS AND EXCEPTIONS$"),
            ("s02-polymorphic-and-nested-exceptions", "Standard Exception Hierarchy, Custom Exception Classes, Nested Exceptions, and Rethrowing", r"^EXCEPTIONS AND POLYMORPHISM$"),
            ("s03-stack-unwinding-and-raii-cleanup", "Stack Unwinding, Smart-Pointer Cleanup, and Catch/Cleanup/Rethrow", r"^STACK UNWINDING AND CLEANUP$"),
            ("s04-source-location-and-stacktrace", "C++20 std::source_location and C++23 std::stacktrace in Logging & Exceptions", r"^SOURCE LOCATION$"),
            ("s05-allocation-ctor-and-dtor-errors", "Memory Allocation Errors (bad_alloc/nothrow/new_handler), Constructor Function-Try-Blocks, and Destructors", r"^COMMON ERROR-HANDLING ISSUES$"),
            ("s06-exception-safety-drills-and-capstone", "Exception Safety Guarantees (No-Throw, Strong, Basic), Summary, and Exercises", r"^EXCEPTION SAFETY GUARANTEES$"),
        ],
        "anchors": {
            "c01-catch-const-ref-and-noexcept": ("s01-errors-and-exception-mechanics", None),
            "Exception Hierarchy Catch Order & Stack Unwinding Flow": ("s02-polymorphic-and-nested-exceptions", "Writing Your Own Exception Classes"),
            "c02-catch-hierarchy-and-rethrow-slicing": ("s02-polymorphic-and-nested-exceptions", "Nested Exceptions"),
            "ex1-fix-exception-hierarchy-and-rethrow": ("s02-polymorphic-and-nested-exceptions", None),
            "c03-stack-unwinding-and-raii": ("s03-stack-unwinding-and-raii-cleanup", None),
            "c04-source-location-and-stacktrace": ("s04-source-location-and-stacktrace", None),
            "ex2-exception-safe-bidirectional-and-db": ("s04-source-location-and-stacktrace", None),
            "c05-ctor-function-try-and-dtor-noexcept": ("s05-allocation-ctor-and-dtor-errors", None),
            "iv1-rethrow-slicing-and-nested-exceptions": ("s06-exception-safety-drills-and-capstone", None),
            "iv2-exception-safety-guarantees-and-dtors": ("s06-exception-safety-drills-and-capstone", None),
            "ex3-invalid-coordinate-and-safe-spreadsheet": ("s06-exception-safety-drills-and-capstone", None),
        },
    },
    "15-overloading-cpp-operators": {
        "slice_dir": "chapter-15-overloading-c-operators",
        "steps": [
            ("s01-operator-overloading-overview-and-rules", "Overview of Operator Overloading, Member vs. Global Choices, Precedence, and Overloadable Summary", r"^OVERVIEW OF OPERATOR OVERLOADING$"),
            ("s02-arithmetic-inc-dec-bitwise-and-streams", "Arithmetic, Unary, Prefix/Postfix ++/--, Bitwise/Logical, and Stream << / >> Operators", r"^OVERLOADING THE ARITHMETIC OPERATORS$"),
            ("s03-subscripting-and-multidim-brackets", "Subscripting operator[], Read-Only Access, C++23 Multidimensional operator[x, y], Non-Integral & static []", r"^OVERLOADING THE SUBSCRIPTING OPERATOR$"),
            ("s04-function-call-and-dereferencing", "Function Call operator() (Functors, C++23 static operator()) and Dereferencing (*, ->)", r"^OVERLOADING THE FUNCTION CALL OPERATOR$"),
            ("s05-conversion-operators-and-explicit-bool", "Conversion Operators, operator auto, Explicit Conversions, and Boolean Contexts", r"^WRITING CONVERSION OPERATORS$"),
            ("s06-memory-new-and-delete-operators", "Overloading operator new / operator delete, Placement/Extra Params, and Sized Deallocation", r"^OVERLOADING THE MEMORY ALLOCATION AND DEALLOCATION OPERATORS$"),
            ("s07-user-defined-literals-drills-and-capstone", "Standard & User-Defined Literals (Cooked & Raw Mode), Summary, and Exercises", r"^OVERLOADING USER-DEFINED LITERAL OPERATORS$"),
        ],
        "anchors": {
            "Operator Overloading Design Matrix: Member vs. Free & Special Forms": ("s01-operator-overloading-overview-and-rules", "Summary of Overloadable Operators"),
            "c01-operators-not-to-overload": ("s01-operator-overloading-overview-and-rules", None),
            "c02-prefix-vs-postfix-and-stream-ops": ("s02-arithmetic-inc-dec-bitwise-and-streams", None),
            "ex1-streamable-literal-person": ("s02-arithmetic-inc-dec-bitwise-and-streams", None),
            "c03-subscript-const-and-multidim": ("s03-subscripting-and-multidim-brackets", None),
            "ex2-associative-array-and-multidim-matrix": ("s03-subscripting-and-multidim-brackets", None),
            "c04-functor-static-call-and-arrow": ("s04-function-call-and-dereferencing", None),
            "c05-explicit-conversion-and-bool-trap": ("s05-conversion-operators-and-explicit-bool", None),
            "c06-operator-new-vs-new-expression": ("s06-memory-new-and-delete-operators", None),
            "iv1-operator-overloading-choices-and-explicit-bool": ("s07-user-defined-literals-drills-and-capstone", None),
            "iv2-operator-new-delete-and-udls": ("s07-user-defined-literals-drills-and-capstone", None),
            "ex3-smart-pointer-functor-and-tracked-new": ("s07-user-defined-literals-drills-and-capstone", None),
        },
    },
    "16-overview-of-the-cpp-standard-library": {
        "slice_dir": "chapter-16-overview-of-the-c-standard-libr",
        "steps": [
            ("s01-principles-strings-numerics-and-bits", "Coding Principles, Standard Library Overview, Safe Integer Comparisons, and <bit> Utilities", r"^CODING PRINCIPLES$"),
            ("s02-vocabulary-types-utilities-and-version", "Time/Random, Pair/Tuple, Vocabulary Types (optional/variant/any/expected), Function Objects, and <version>", r"^Time and Date Utilities$"),
            ("s03-standard-containers-and-adapters", "Containers: Sequential, Views (span/mdspan), Adapters (stack/queue), Ordered & Unordered Maps, and bitset", r"^Containers$"),
            ("s04-nonmodifying-and-modifying-algorithms", "Algorithms: Non-Modifying, Modifying, Operational, Swap, and Partitioning Algorithms", r"^Algorithms$"),
            ("s05-sorting-searching-heaps-and-numerics", "Sorting, Binary Search, Set Operations, Heaps, Min/Max, Numerical Processing, and Permutations", r"^Sorting Algorithms$"),
            ("s06-ranges-gaps-drills-and-capstone", "Ranges Library Overview, What's Missing from the Standard Library, Summary, and Exercises", r"^Ranges Library$"),
        ],
        "anchors": {
            "c01-cmp-less-and-bit-manipulation": ("s01-principles-strings-numerics-and-bits", None),
            "c02-vocabulary-types-choice": ("s02-vocabulary-types-utilities-and-version", None),
            "ex1-safe-bits-and-vocabulary-types": ("s02-vocabulary-types-utilities-and-version", None),
            "C++ Standard Library Container Selection Guide": ("s03-standard-containers-and-adapters", "Summary of Standard Library Containers"),
            "c03-vector-default-and-map-vs-unordered": ("s03-standard-containers-and-adapters", None),
            "ex2-plate-stack-and-map-lookup": ("s03-standard-containers-and-adapters", None),
            "c04-partition-and-modifying-algorithms": ("s04-nonmodifying-and-modifying-algorithms", None),
            "c05-binary-search-and-sorted-preconditions": ("s05-sorting-searching-heaps-and-numerics", None),
            "iv1-container-selection-and-vocabulary-types": ("s06-ranges-gaps-drills-and-capstone", None),
            "iv2-algorithms-partitions-and-ranges": ("s06-ranges-gaps-drills-and-capstone", None),
            "ex3-partition-and-algorithm-pipeline": ("s06-ranges-gaps-drills-and-capstone", None),
        },
    },
    "17-understanding-iterators-and-ranges": {
        "slice_dir": "chapter-17-understanding-iterators-and-the",
        "steps": [
            ("s01-iterators-traits-and-dispatch", "Iterators, Categories, Getting Container Iterators, Iterator Traits, and Tag Dispatch", r"^ITERATORS$"),
            ("s02-stream-iterators", "Stream Iterators: ostream_iterator, istream_iterator, and istreambuf_iterator", r"^STREAM ITERATORS$"),
            ("s03-iterator-adapters", "Iterator Adapters: Insert Iterators, Reverse Iterators, and Move Iterators", r"^ITERATOR ADAPTERS$"),
            ("s04-ranges-algorithms-and-projections", "The Ranges Library: Constrained Algorithms and Projections", r"^RANGES$"),
            ("s05-views-and-transformations", "Views, Lazy Pipelines, Modifying Through Views, and Mapping Elements", r"^Views$"),
            ("s06-range-factories-to-container-and-capstone", "Range Factories, istream_view, Converting Ranges to Containers, Summary, and Exercises", r"^Range Factories$"),
        ],
        "anchors": {
            "C++20/23 Iterator Category Hierarchy & Capabilities": ("s01-iterators-traits-and-dispatch", "Getting Iterators for Containers"),
            "c01-iterator-categories-and-traits": ("s01-iterators-traits-and-dispatch", None),
            "c02-stream-iterators-and-eof": ("s02-stream-iterators", None),
            "c03-reverse-insert-and-move-iterators": ("s03-iterator-adapters", None),
            "c04-ranges-projections-and-dangling": ("s04-ranges-algorithms-and-projections", None),
            "Lazy Ranges Pipeline: Range Factories, Views & common_view": ("s05-views-and-transformations", "Modifying Elements Through a View"),
            "c05-lazy-views-and-common-range": ("s05-views-and-transformations", None),
            "ex1-lazy-ranges-pipeline-and-istream-view": ("s05-views-and-transformations", None),
            "ex2-person-age-common-range-and-copy": ("s06-range-factories-to-container-and-capstone", None),
            "iv1-iterator-categories-traits-and-adapters": ("s06-range-factories-to-container-and-capstone", None),
            "iv2-ranges-projections-views-and-sentinels": ("s06-range-factories-to-container-and-capstone", None),
            "ex3-iterator-traits-dispatch-and-adapters": ("s06-range-factories-to-container-and-capstone", None),
        },
    },
    "18-standard-library-containers": {
        "slice_dir": "chapter-18-standard-library-containers",
        "steps": [
            ("s01-containers-overview-and-vector-basics", "Containers Overview, Element Requirements, and vector Basics", r"^CONTAINERS OVERVIEW$"),
            ("s02-vector-details-moves-and-round-robin", "vector Details, Capacity/Invalidation, Move Semantics, Round-Robin, and vector<bool>", r"^vector Details$"),
            ("s03-deque-list-forward-list-and-array", "deque, list (splice/merge), forward_list, and fixed-size std::array", r"^deque$"),
            ("s04-sequential-views-span-and-mdspan", "Sequential Views: std::span and C++23 std::mdspan", r"^SEQUENTIAL VIEWS$"),
            ("s05-container-adapters-queue-pq-stack", "Container Adapters: queue (PacketBuffer), priority_queue (ErrorCorrelator), and stack", r"^CONTAINER ADAPTERS$"),
            ("s06-ordered-associative-map-and-multimap", "Ordered Associative Containers: std::pair, map (insert/try_emplace/extract), and multimap", r"^ASSOCIATIVE CONTAINERS$"),
            ("s07-set-and-unordered-hash-containers", "set/multiset and Unordered Hash Tables (Custom Hash Functions, unordered_map, Buckets)", r"^set$"),
            ("s08-flat-maps-and-other-containers", "C++23 flat_map/flat_set Adapters, Associative Performance, C-Arrays, Strings, and Streams", r"^Flat Set and Flat Map Associative Container Adapters$"),
            ("s09-bitset-cable-channels-drills-and-capstone", "std::bitset (CableCompany Channels), Summary, and Exercises", r"^bitset$"),
        ],
        "anchors": {
            "c01-element-requirements-and-vector-basics": ("s01-containers-overview-and-vector-basics", None),
            "vector Reallocation & Iterator Invalidation Mechanics": ("s02-vector-details-moves-and-round-robin", "Move Semantics"),
            "c02-vector-invalidation-and-vector-bool": ("s02-vector-details-moves-and-round-robin", None),
            "c03-list-splice-vs-deque-and-array": ("s03-deque-list-forward-list-and-array", None),
            "c04-span-and-mdspan-views": ("s04-sequential-views-span-and-mdspan", None),
            "ex1-vector-ops-and-span-average": ("s04-sequential-views-span-and-mdspan", None),
            "c05-priority-queue-and-packet-buffer": ("s05-container-adapters-queue-pq-stack", None),
            "c06-map-operator-bracket-vs-try-emplace": ("s06-ordered-associative-map-and-multimap", None),
            "Associative Lookup: Ordered RB-Tree vs. Hash Buckets vs. C++23 flat_map": ("s07-set-and-unordered-hash-containers", "Hash Functions"),
            "c07-custom-hash-and-load-factor": ("s07-set-and-unordered-hash-containers", None),
            "ex2-phonebook-multimap-and-error-correlator": ("s07-set-and-unordered-hash-containers", None),
            "c08-flat-map-tradeoffs": ("s08-flat-maps-and-other-containers", None),
            "iv1-vector-invalidation-and-span-vs-vector": ("s09-bitset-cable-channels-drills-and-capstone", None),
            "iv2-map-node-extract-hash-and-flat-map": ("s09-bitset-cable-channels-drills-and-capstone", None),
            "ex3-round-robin-and-cable-bitset": ("s09-bitset-cable-channels-drills-and-capstone", None),
        },
    },
    "19-function-pointers-function-objects-and-lambdas": {
        "slice_dir": "chapter-19-function-pointers-function-obje",
        "steps": [
            ("s01-function-pointers-and-member-pointers", "Function Pointers, findMatches Callbacks, DLLs, and Pointers to Member Functions/Data", r"^FUNCTION POINTERS$"),
            ("s02-function-objects-and-transparent-functors", "Function Objects, Standard Library Arithmetic/Comparison/Logical/Bitwise & Transparent Functors", r"^FUNCTION OBJECTS$"),
            ("s03-adapters-binders-negators-and-mem-fn", "Adapter Function Objects: std::bind, std::bind_front, std::not_fn, and std::mem_fn", r"^Adapter Function Objects$"),
            ("s04-polymorphic-function-wrappers", "Polymorphic Function Wrappers: std::function and C++23 std::move_only_function", r"^POLYMORPHIC FUNCTION WRAPPERS$"),
            ("s05-lambda-syntax-captures-and-generics", "Lambda Expressions: Closures, Capture Clauses, Init Captures, Generic & Templated Lambdas", r"^LAMBDA EXPRESSIONS$"),
            ("s06-recursive-lambdas-invokers-and-capstone", "Recursive Lambdas (Deducing this), std::invoke / C++23 std::invoke_r, Summary, and Exercises", r"^Recursive Lambda Expressions$"),
        ],
        "anchors": {
            "C++23 Callable Spectrum: Function Pointers, Functors, std::function, move_only_function & Lambdas": ("s01-function-pointers-and-member-pointers", "POINTERS TO MEMBER FUNCTIONS (AND DATA MEMBERS)"),
            "c01-function-pointers-vs-member-pointers": ("s01-function-pointers-and-member-pointers", None),
            "c02-transparent-operator-functors": ("s02-function-objects-and-transparent-functors", None),
            "c03-bind-vs-lambdas-and-not-fn": ("s03-adapters-binders-negators-and-mem-fn", None),
            "ex1-callbacks-erase-if-and-processor": ("s03-adapters-binders-negators-and-mem-fn", None),
            "c04-function-vs-move-only-function": ("s04-polymorphic-function-wrappers", None),
            "Lambda Closure Compilation & Capture Modes": ("s05-lambda-syntax-captures-and-generics", "Generic Lambda Expressions"),
            "c05-lambda-captures-and-mutable": ("s05-lambda-syntax-captures-and-generics", None),
            "ex2-lambda-matches-and-recursive-power": ("s05-lambda-syntax-captures-and-generics", None),
            "iv1-callbacks-functors-and-function-wrappers": ("s06-recursive-lambdas-invokers-and-capstone", None),
            "iv2-lambda-captures-generic-and-recursive-this": ("s06-recursive-lambdas-invokers-and-capstone", None),
            "ex3-move-only-dispatch-and-invokers": ("s06-recursive-lambdas-invokers-and-capstone", None),
        },
    },
    "20-mastering-standard-library-algorithms": {
        "slice_dir": "chapter-20-mastering-standard-library-algo",
        "steps": [
            ("s01-algorithms-overview-find-accumulate", "Overview of Algorithms: find/find_if, accumulate, Move Semantics, and Callbacks", r"^OVERVIEW OF ALGORITHMS$"),
            ("s02-non-modifying-search-compare-count", "Non-Modifying Sequence Algorithms: Searchers (Boyer-Moore), Comparison, and Counting", r"^Non-modifying Sequence Algorithms$"),
            ("s03-modifying-transform-copy-remove-unique", "Modifying Sequence Algorithms: generate, transform, copy/move, erase-remove, unique, shuffle, sample, and shift", r"^Modifying Sequence Algorithms$"),
            ("s04-operational-partition-and-sorting", "Operational (for_each/for_each_n), Partition (partition/partition_copy), and Sorting Algorithms", r"^Operational Algorithms$"),
            ("s05-binary-search-set-and-minmax", "Binary Search (lower_bound/equal_range), Sorted Set Operations, and Min/Max/Clamp Algorithms", r"^Binary Search Algorithms$"),
            ("s06-parallel-execution-policies", "Parallel Algorithms and Execution Policies (seq, par, unseq, par_unseq)", r"^Parallel Algorithms$"),
            ("s07-numerical-iota-reduce-and-scan", "Numerical Processing: iota, reduce, inner_product, transform_reduce, and Inclusive/Exclusive Scans", r"^Numerical Processing Algorithms$"),
            ("s08-constrained-ranges-algorithms-and-capstone", "Constrained std::ranges Algorithms (find/generate/for_each), Summary, and Exercises", r"^Constrained Algorithms$"),
        ],
        "anchors": {
            "c01-find-accumulate-and-move-algorithms": ("s01-algorithms-overview-find-accumulate", None),
            "Standard Library Algorithm Taxonomy & Complexity Guarantees": ("s02-non-modifying-search-compare-count", "Comparison Algorithms"),
            "c02-boyer-moore-and-four-iterator-equal": ("s02-non-modifying-search-compare-count", None),
            "c03-erase-remove-and-unique-precondition": ("s03-modifying-transform-copy-remove-unique", None),
            "ex1-fill-and-trim-algorithms": ("s03-modifying-transform-copy-remove-unique", None),
            "c04-partition-copy-and-nth-element": ("s04-operational-partition-and-sorting", None),
            "Binary Search & Sorted Set Operations Preconditions": ("s05-binary-search-set-and-minmax", "Set Algorithms"),
            "c05-binary-search-and-set-operations": ("s05-binary-search-set-and-minmax", None),
            "ex2-permutations-and-partition-split": ("s05-binary-search-set-and-minmax", None),
            "c06-parallel-execution-policies-and-data-races": ("s06-parallel-execution-policies", None),
            "c07-reduce-vs-accumulate-and-scans": ("s07-numerical-iota-reduce-and-scan", None),
            "iv1-modifying-erase-remove-and-partition-algorithms": ("s08-constrained-ranges-algorithms-and-capstone", None),
            "iv2-parallel-numerics-scans-and-constrained-ranges": ("s08-constrained-ranges-algorithms-and-capstone", None),
            "ex3-numeric-scans-set-ops-and-clamp": ("s08-constrained-ranges-algorithms-and-capstone", None),
        },
    },
    "21-string-localization-and-regular-expressions": {
        "slice_dir": "chapter-21-string-localization-and-regular",
        "steps": [
            ("s01-localization-unicode-and-locales", "Localization: Wide Characters, Unicode (UTF-8/16/32), String Literals, Locales, and Facets", r"^LOCALIZATION$"),
            ("s02-regex-ecmascript-syntax-and-lookahead", "Regular Expressions: ECMAScript Grammar, Quantifiers, Character Sets, Back References, Lookahead, and Raw Strings", r"^REGULAR EXPRESSIONS$"),
            ("s03-regex-match-and-regex-search", "The <regex> Library: regex_match vs. regex_search and smatch Capture Groups", r"^The regex Library$"),
            ("s04-regex-iterators-and-token-iterators", "Iterating Matches and Splitting Tokens: sregex_iterator and sregex_token_iterator", r"^regex_iterator$"),
            ("s05-regex-replace-and-format-flags", "regex_replace: Backreferences ($1), Format Flags (format_no_copy), and Text Transformations", r"^regex_replace\(\)$"),
            ("s06-summary-drills-and-capstone", "Summary, Interview Drills, and Exercises", r"^SUMMARY$"),
        ],
        "anchors": {
            "C++ Localization & Facet Architecture (Unicode, std::locale & std::use_facet)": ("s01-localization-unicode-and-locales", "Locales and Facets"),
            "c01-unicode-utf8-and-locale-facets": ("s01-localization-unicode-and-locales", None),
            "c02-ecmascript-lookahead-and-raw-literals": ("s02-regex-ecmascript-syntax-and-lookahead", None),
            "ex1-locale-facet-and-phone-validator": ("s02-regex-ecmascript-syntax-and-lookahead", None),
            "C++ <regex> Algorithm Selector: match vs. search vs. iterators vs. replace": ("s03-regex-match-and-regex-search", "regex_search()"),
            "c03-regex-match-vs-regex-search": ("s03-regex-match-and-regex-search", None),
            "c04-regex-token-iterator-splitting": ("s04-regex-iterators-and-token-iterators", None),
            "ex2-comment-stripper-and-password-policy": ("s04-regex-iterators-and-token-iterators", None),
            "c05-regex-replace-format-no-copy": ("s05-regex-replace-and-format-flags", None),
            "iv1-localization-unicode-locales-and-facets": ("s06-summary-drills-and-capstone", None),
            "iv2-regex-engines-lookahead-iterators-and-replace": ("s06-summary-drills-and-capstone", None),
            "ex3-regex-token-extractor-and-rewriter": ("s06-summary-drills-and-capstone", None),
        },
    },
    "22-date-and-time-utilities": {
        "slice_dir": "chapter-22-date-and-time-utilities",
        "steps": [
            ("s01-compile-time-rational-numbers", "Compile-Time Rational Numbers (<ratio>): std::ratio, Arithmetic, and Comparisons", r"^COMPILE-TIME RATIONAL NUMBERS$"),
            ("s02-durations-literals-and-hh-mm-ss", "Durations: std::chrono::duration, duration_cast, Predefined Units, Literals, and hh_mm_ss", r"^DURATION$"),
            ("s03-clocks-and-time-points", "Clocks (system_clock, steady_clock), Execution Timing, and time_point", r"^CLOCK$"),
            ("s04-dates-and-calendar-arithmetic", "C++20/23 Dates and Calendars: year_month_day, weekday, sys_days, and Calendar Arithmetic", r"^DATE$"),
            ("s05-time-zones-and-zoned-time", "IANA Time Zone Database: get_tzdb, locate_zone, to_local/to_sys, and zoned_time", r"^TIME ZONE$"),
            ("s06-summary-drills-and-capstone", "Summary, Interview Drills, and Exercises", r"^SUMMARY$"),
        ],
        "anchors": {
            "c01-ratio-compile-time-arithmetic": ("s01-compile-time-rational-numbers", None),
            "C++20/23 <chrono> Type Architecture: Ratio, Duration, Clock, Time Point & Calendars": ("s02-durations-literals-and-hh-mm-ss", "Predefined Durations"),
            "c02-duration-cast-and-hh-mm-ss": ("s02-durations-literals-and-hh-mm-ss", None),
            "ex1-ratios-durations-and-hh-mm-ss": ("s02-durations-literals-and-hh-mm-ss", None),
            "c03-steady-clock-vs-system-clock": ("s03-clocks-and-time-points", None),
            "Civil Dates (year_month_day) vs. Serial Day Counts (sys_days) & Time Zones": ("s04-dates-and-calendar-arithmetic", "Arithmetic with Dates"),
            "c04-ymd-ok-and-sys-days-conversion": ("s04-dates-and-calendar-arithmetic", None),
            "ex2-date-parser-days-between-and-weekday": ("s04-dates-and-calendar-arithmetic", None),
            "c05-zoned-time-and-dst-exceptions": ("s05-time-zones-and-zoned-time", None),
            "iv1-ratios-durations-clocks-and-time-points": ("s06-summary-drills-and-capstone", None),
            "iv2-calendars-sys-days-and-zoned-time-dst": ("s06-summary-drills-and-capstone", None),
            "ex3-timezone-roundtrip-and-calendar-schedule": ("s06-summary-drills-and-capstone", None),
        },
    },
}


def resolve_pdf_range(repo_root: pathlib.Path, chapter_id: str, slice_dir_name: str) -> tuple[int, int]:
    if chapter_id in DEFAULT_PDF_RANGES:
        return DEFAULT_PDF_RANGES[chapter_id]
    idx_path = repo_root / "sources" / "professional-cpp-6e" / "book_index.json"
    if idx_path.is_file():
        data = json.loads(idx_path.read_text(encoding="utf-8"))
        pages = [
            (s["start_page"], s["end_page"])
            for s in data.get("slices", [])
            if s.get("chapter_id") == slice_dir_name
        ]
        if pages:
            return (min(p[0] for p in pages), max(p[1] for p in pages))
    raise KeyError(f"Unknown chapter PDF range: {chapter_id}")


def build_chapter_lesson(repo_root: pathlib.Path, chapter_id: str, pdf_path: pathlib.Path) -> tuple[int, int, int]:
    cfg = CHAPTER_CONFIGS[chapter_id]
    slice_dir = repo_root / "sources" / "professional-cpp-6e" / "slices" / cfg["slice_dir"]
    chapter_dir = repo_root / "courses" / "professional-cpp-6e" / "chapters" / chapter_id
    lesson_path = chapter_dir / "lesson.md"

    start_p, end_p = resolve_pdf_range(repo_root, chapter_id, cfg["slice_dir"])
    md_lines = extract_chapter_xml_blocks(pdf_path, start_p, end_p)
    baseline_words = count_source_words_from_slices(slice_dir)

    existing_blocks = extract_interactive_blocks(chapter_dir, chapter_id)
    existing_keys = {b.key for b in existing_blocks}
    extra_map = EXTRA_STEP_CHECKS.get(chapter_id, {})

    step_specs = cfg["steps"]
    split_indices: list[tuple[int, str, str]] = []
    search_start = 0
    for step_id, step_title, regex_pat in step_specs:
        found = None
        pat = re.compile(regex_pat)
        in_fence = False
        for idx in range(search_start, len(md_lines)):
            s = md_lines[idx].strip()
            if s.startswith("```"):
                in_fence = not in_fence
                continue
            if in_fence:
                continue
            plain = re.sub(r"^#+\s*", "", s).replace("`", "").strip()
            if pat.search(plain):
                found = idx
                break
        if found is None:
            raise RuntimeError(f"[{chapter_id}] Could not locate step boundary regex: {regex_pat}")
        split_indices.append((found, step_id, step_title))
        search_start = found + 1

    step_chunks: list[tuple[str, str, list[str]]] = []
    for i, (start_idx, step_id, step_title) in enumerate(split_indices):
        chunk_start = 0 if i == 0 else start_idx
        chunk_end = split_indices[i + 1][0] if i + 1 < len(split_indices) else len(md_lines)
        chunk = md_lines[chunk_start:chunk_end]
        step_chunks.append((step_id, step_title, chunk))

    step_blocks: dict[str, list[tuple[InteractiveBlock, str | None]]] = {sid: [] for _, sid, _ in split_indices}
    placed_keys: set[str] = set()
    for blk in existing_blocks:
        if blk.key in cfg["anchors"]:
            target_step, sub_anchor = cfg["anchors"][blk.key]
            step_blocks[target_step].append((blk, sub_anchor))
            placed_keys.add(blk.key)
    for blk in existing_blocks:
        if blk.key not in placed_keys:
            step_blocks[split_indices[-1][1]].append((blk, None))

    # Layer in any extra check for steps that had zero interactive elements
    added_extras = 0
    for sid, chk in extra_map.items():
        if chk.key not in existing_keys and sid in step_blocks:
            step_blocks[sid].append((chk, None))
            added_extras += 1

    final_parts: list[str] = []
    for step_id, step_title, lines in step_chunks:
        step_words = sum(len(l.split()) for l in lines)
        minutes = max(8, math.ceil(step_words / 180))
        step_text_lines = list(lines)

        tail_blocks: list[InteractiveBlock] = []
        for blk, sub_anchor in step_blocks[step_id]:
            if sub_anchor is None:
                tail_blocks.append(blk)
                continue
            inserted = False
            in_fence = False
            for pos, ln in enumerate(step_text_lines):
                st = ln.strip()
                if st.startswith("```"):
                    in_fence = not in_fence
                    continue
                if not in_fence and sub_anchor in st.replace("`", ""):
                    step_text_lines = (
                        step_text_lines[:pos]
                        + ["", blk.raw, ""]
                        + step_text_lines[pos:]
                    )
                    inserted = True
                    break
            if not inserted:
                tail_blocks.append(blk)

        body = "\n".join(step_text_lines).strip()
        tail_str = "\n\n".join(b.raw for b in tail_blocks)
        if tail_str:
            body = f"{body}\n\n{tail_str}"

        safe_title = step_title.replace('"', '\\"')
        final_parts.append(f':::step{{id="{step_id}" title="{safe_title}" minutes="{minutes}"}}\n{body}\n:::endstep')

    final_md = "\n\n".join(final_parts) + "\n"
    lesson_path.write_text(final_md, encoding="utf-8")

    prose_only = re.sub(r":::(?:diagram|check|plugin:[^\n{]+|exercise)\{[^\n}]+\}\n(?:.*?\n)?:::", "", final_md, flags=re.DOTALL)
    prose_only = re.sub(r":::(?:step\{[^\n}]+\}|endstep)", "", prose_only)
    out_words = len(prose_only.split())
    return (baseline_words, out_words, len(existing_blocks) + added_extras)


def main() -> None:
    parser = argparse.ArgumentParser(description="Transfer uncompressed PDF book chapters into clean interactive lesson.md steps.")
    parser.add_argument("--repo-root", default=".", help="Repository root containing docs/, sources/, and courses/")
    parser.add_argument("--pdf", default=None, help="Path to source PDF (defaults to docs/sample_book/Professional C++ (Marc Gregoire).pdf)")
    parser.add_argument("--chapter", default="all", help="Single chapter_id or 'all' (all configured chapters)")
    args = parser.parse_args()
    repo_root = pathlib.Path(args.repo_root).resolve()
    pdf_path = pathlib.Path(args.pdf).resolve() if args.pdf else (repo_root / DEFAULT_PDF_REL)
    if not pdf_path.is_file():
        raise FileNotFoundError(f"Source PDF not found: {pdf_path}")

    targets = list(CHAPTER_CONFIGS.keys()) if args.chapter == "all" else [args.chapter]
    total_src = 0
    total_out = 0
    for cid in targets:
        src_w, out_w, blk_n = build_chapter_lesson(repo_root, cid, pdf_path)
        total_src += src_w
        total_out += out_w
        ratio = (out_w / max(1, src_w)) * 100.0
        print(f"{cid}: baseline_slice={src_w}w -> lesson_core={out_w}w ({ratio:.1f}%), blocks={blk_n}")
    print(f"TOTAL: baseline_slice={total_src}w -> lesson_core={total_out}w ({(total_out / max(1, total_src)) * 100.0:.1f}%)")


if __name__ == "__main__":
    main()
