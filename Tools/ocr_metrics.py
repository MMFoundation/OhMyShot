"""Content error rate for both OCR spikes. The independent reference is ocr-bench/Metrics.swift."""
import unicodedata

CONTENT_METRIC = "content-v2"

PUNCTUATION = {
    "，": ",", "、": ",", "。": ".", "：": ":", "；": ";", "！": "!", "？": "?",
    "（": "(", "）": ")", "【": "[", "】": "]", "「": '"', "」": '"', "『": '"', "』": '"',
    "“": '"', "”": '"', "‘": "'", "’": "'", "～": "~", "—": "-", "–": "-", "−": "-", "…": "...",
}


def content(text):
    if text.isascii():
        return [ch for ch in text if ch not in " \t\r\n\v\f"]
    # Formula scoring only needs edit(). Keep its imports independent of the OCR environment.
    import regex

    # Match Swift's Character.isWhitespace and Normalize.isEmoji on whole grapheme clusters.
    skip = regex.compile(r"^\p{White_Space}|\uFE0F|\p{Emoji_Presentation}|(?![\x00-\u238C])\p{Emoji}")
    out = []
    for ch in regex.findall(r"\X", unicodedata.normalize("NFC", text)):
        if skip.search(ch):
            continue
        if ch in PUNCTUATION:
            out.extend(PUNCTUATION[ch])
        elif len(ch) == 1 and 0xFF01 <= ord(ch) <= 0xFF5E:
            out.append(chr(ord(ch) - 0xFEE0))
        else:
            out.append(ch)
    return out


def edit(a, b) -> int:
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def cer(output, truth):
    if not truth:
        return 1.0 if output else 0.0
    return edit(output, truth) / len(truth)


def content_cer(output, truth):
    return cer(content(output), content(truth))
