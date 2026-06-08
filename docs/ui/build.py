#!/usr/bin/env python3
"""
Inline assets/styles.css and assets/app.js into every *.html in this folder so
each page is self-contained and renders over file:// (and when emailed/synced)
with no external subresource fetch.

Idempotent: re-run after editing styles.css or app.js to refresh the inlined
copies. The shared <style>/<script> are tagged data-inlined so re-runs replace
them in place; page-local <style> blocks are left untouched.
"""
import re
import pathlib

base = pathlib.Path(__file__).parent
css = (base / "assets" / "styles.css").read_text(encoding="utf-8")
js = (base / "assets" / "app.js").read_text(encoding="utf-8")

style_block = '<style data-inlined="styles.css">\n' + css + "\n</style>"
script_block = '<script data-inlined="app.js">\n' + js + "\n</script>"

count = 0
for html in sorted(base.glob("*.html")):
    t = html.read_text(encoding="utf-8")
    orig = t

    # CSS: refresh an existing inlined block, else replace the <link> tag.
    if 'data-inlined="styles.css"' in t:
        t = re.sub(r'<style data-inlined="styles\.css">.*?</style>',
                   lambda _m: style_block, t, flags=re.S)
    else:
        t = t.replace('<link rel="stylesheet" href="assets/styles.css">', style_block)

    # JS: refresh an existing inlined block, else replace the <script src> tag.
    if 'data-inlined="app.js"' in t:
        t = re.sub(r'<script data-inlined="app\.js">.*?</script>',
                   lambda _m: script_block, t, flags=re.S)
    else:
        t = t.replace('<script src="assets/app.js"></script>', script_block)

    if t != orig:
        html.write_text(t, encoding="utf-8")
        count += 1
        print("inlined:", html.name)

print(f"done: {count} file(s) updated")
