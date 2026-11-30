"""MkDocs hook: insert the warning in vibe-coded-warning.md under each page's title."""

from pathlib import Path

WARNING = (Path(__file__).parent / "vibe-coded-warning.md").read_text().rstrip("\n")


def on_page_markdown(markdown, page, **kwargs):
    if WARNING in markdown:
        return markdown
    lines = markdown.split("\n")
    for i, line in enumerate(lines):
        if line.startswith("# "):
            return "\n".join(lines[: i + 1] + ["", WARNING, ""] + lines[i + 1 :])
    return WARNING + "\n\n" + markdown
