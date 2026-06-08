#!/usr/bin/env python3
"""
Assemble every surface page into ONE self-contained file: gallery.html.

Why: macOS denies a browser link-navigation between separate files inside the
Google Drive (CloudStorage) folder. A single file with in-page navigation has
no second file to be denied, so it works from a plain double-click anywhere,
no web server needed.

Re-run after editing any page or the shared assets. Output: gallery.html.
"""
import re
import pathlib

base = pathlib.Path(__file__).parent
shared_css = (base / "assets" / "styles.css").read_text(encoding="utf-8")
app_js = (base / "assets" / "app.js").read_text(encoding="utf-8")

# section id -> source file (also the in-page hash target)
PAGES = [
    ("final-design", "final-design.html"),
    ("corrections", "corrections.html"),
    ("panel", "panel.html"),
    ("panel-optimized", "panel-optimized.html"),
    ("panel-search", "panel-search.html"),
    ("panel-preview", "panel-preview.html"),
    ("row-actions", "row-actions.html"),
    ("masked-mode", "masked-mode.html"),
    ("credential-reveal", "credential-reveal.html"),
    ("lock", "lock.html"),
    ("menubar", "menubar.html"),
    ("onboarding", "onboarding.html"),
    ("settings", "settings.html"),
]


def read(f):
    return (base / f).read_text(encoding="utf-8")


def inner_main(html):
    m = re.search(r"<main class=\"stage\">(.*?)</main>", html, re.S)
    return m.group(1) if m else ""


def local_styles(html):
    # every <style> block EXCEPT the shared styles.css one — covers bare
    # <style> (linked sources) and data-merged blocks (self-contained sources)
    return [c for a, c in re.findall(r"<style([^>]*)>(.*?)</style>", html, re.S)
            if 'data-inlined="styles' not in a]


def relink(s):
    # turn cross-file links into in-page hashes
    s = s.replace('href="index.html"', 'href="#home"')
    return re.sub(r'href="([a-z0-9-]+)\.html"', r'href="#\1"', s)


# merge page-local styles, dedup identical blocks (e.g. .block helpers repeat)
seen, merged_local = set(), []
for _id, f in [("home", "index.html")] + PAGES:
    for blk in local_styles(read(f)):
        key = blk.strip()
        if key and key not in seen:
            seen.add(key)
            merged_local.append(key)

BACK = ('<a class="backlink" href="#home"><svg class="icon-sm">'
        '<use href="#i-chevron-r" style="transform:rotate(180deg);transform-origin:center"/>'
        '</svg> Gallery</a>')

sections = ['<section class="page" id="home"><main class="stage">'
            + relink(inner_main(read("index.html"))) + "</main></section>"]
for _id, f in PAGES:
    body = relink(inner_main(read(f)))
    sections.append(f'<section class="page" id="{_id}">{BACK}'
                    f'<main class="stage">{body}</main></section>')

router = """
document.addEventListener("DOMContentLoaded", function () {
  function activate(id) {
    document.querySelectorAll(".page").forEach(function (p) {
      p.classList.toggle("active", p.id === id);
    });
    window.scrollTo(0, 0);
  }
  function show() {
    var h = location.hash;
    if (!h) { activate("home"); return; }
    var el = document.getElementById(h.slice(1));
    // Only switch sections for real page targets; in-page anchors (a page's
    // own TOC) fall through so the browser scrolls within the active section.
    if (el && el.classList.contains("page")) { activate(h.slice(1)); }
  }
  show();
  window.addEventListener("hashchange", show);
});
"""

html = (
    "<!doctype html>\n<html lang=\"en\">\n<head>\n"
    "<meta charset=\"utf-8\">\n"
    "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
    "<title>CopyNest — UI Gallery</title>\n"
    f"<style data-inlined=\"styles.css\">\n{shared_css}\n</style>\n"
    "<style data-merged=\"page-local\">\n"
    ".page{display:none}\n.page.active{display:block}\n"
    + "\n".join(merged_local)
    + "\n</style>\n</head>\n<body>\n"
    + "\n".join(sections)
    + f"\n<script data-inlined=\"app.js\">\n{app_js}\n</script>\n"
    + f"<script data-router>\n{router}\n</script>\n"
    + "</body>\n</html>\n"
)

out = base / "gallery.html"
out.write_text(html, encoding="utf-8")
print(f"wrote {out.name}: {len(html)} bytes, {len(sections)} sections "
      f"({len(merged_local)} page-local style blocks merged)")
