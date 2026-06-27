#!/usr/bin/env python3
"""
Build ux-design.html — the consolidated CopyNest UX design doc.

One self-contained page: every surface shown with the variant the owner chose
and the corrections they asked for, grouped by function, each with purpose,
placement, how it configures, and the work needed to build it. Live variant
switchers let you flip between the configurable options inline.

Self-contained on purpose: macOS blocks file-to-file links inside the Google
Drive (CloudStorage) folder, so the CSS, icon sprite, and switcher JS are all
inlined. Re-run after editing this script or the shared assets.

    python3 build-design.py   ->   ux-design.html
"""
import pathlib

base = pathlib.Path(__file__).parent
shared_css = (base / "assets" / "styles.css").read_text(encoding="utf-8")
app_js = (base / "assets" / "app.js").read_text(encoding="utf-8")

# ------------------------------------------------------------------ page-local
PAGE_LOCAL = r"""
/* doc layout carried over from the final-design page */
.lede2 { width:min(720px,100%); text-align:center; color:var(--label-2); font-size:14px; line-height:1.6; }
.surface { width:min(900px,100%); display:flex; flex-direction:column; gap:16px; align-items:center; padding:30px 0; border-top:0.5px solid var(--sep); }
.surface:first-of-type { border-top:0; }
.surface-h { width:100%; display:flex; align-items:center; gap:11px; }
.surface-h .num { width:27px; height:27px; border-radius:7px; background:var(--accent); color:#fff; display:grid; place-items:center; font-weight:700; font-size:13px; flex:none; }
.surface-h .num.alt { background:linear-gradient(160deg,#7a78f0,#5e5ce6); }
.surface-h h2 { font-size:18px; font-weight:700; letter-spacing:-.01em; }
.surface-h .st { margin-left:auto; }
.spec { width:100%; background:var(--card); border:0.5px solid var(--sep); border-radius:12px; padding:15px 18px 17px; }
.spec h4 { font-size:11px; text-transform:uppercase; letter-spacing:.06em; color:var(--label-2); margin:15px 0 8px; }
.spec h4:first-child { margin-top:0; }
.spec ul { list-style:none; display:flex; flex-direction:column; gap:8px; }
.spec li { display:flex; gap:9px; font-size:13px; color:var(--label); line-height:1.5; align-items:flex-start; }
.spec li::before { content:""; width:5px; height:5px; border-radius:50%; background:var(--accent); margin-top:7px; flex:none; }
.spec li b { font-weight:600; }
.vtag { display:inline-block; font-size:10px; font-weight:700; text-transform:uppercase; letter-spacing:.04em; color:#7fd7ff; background:rgba(100,210,255,.14); border:1px solid rgba(100,210,255,.32); border-radius:4px; padding:0 6px; margin-right:2px; vertical-align:1px; white-space:nowrap; }
.maps { font-size:11.5px; color:var(--label-3); margin-top:13px; padding-top:11px; border-top:0.5px solid var(--sep); }
.maps code { font-family:var(--font-mono); color:var(--label-2); background:rgba(255,255,255,.06); padding:1px 5px; border-radius:4px; }
.mockcap { font-size:11px; color:var(--label-3); text-align:center; }
.toc { width:min(900px,100%); display:grid; grid-template-columns:repeat(auto-fill,minmax(200px,1fr)); gap:8px; }
.toc a { display:flex; gap:9px; align-items:center; padding:9px 12px; border-radius:9px; text-decoration:none; color:var(--label); font-size:12.5px; background:rgba(255,255,255,.035); border:0.5px solid var(--sep); }
.toc a:hover { background:rgba(255,255,255,.07); }
.toc a .n { width:20px;height:20px;border-radius:5px;background:rgba(255,255,255,.08);color:var(--label-2);display:grid;place-items:center;font-weight:700;font-size:11px;flex:none; }

/* onboarding badges + centered card (lifted from onboarding.html locals) */
.onb-hero { position:relative; }
.onb-foot .progress { display:flex; align-items:center; gap:12px; }
.onb-main .rec { font-size:12px; font-weight:600; color:var(--green); letter-spacing:0; margin-left:7px; vertical-align:1px; }
.onb-hero .badge { position:absolute; right:-6px; bottom:-6px; width:30px; height:30px; border-radius:50%; display:grid; place-items:center; background:#1e1e22; box-shadow:0 4px 12px rgba(0,0,0,.5); }
.onb-hero .badge svg { width:26px; height:26px; }
.onb-hero .badge.ok svg { color:var(--green); }
.onb-hero .badge.bolt { background:linear-gradient(160deg,#ffd60a,#ff9f0a); }
.onb-hero .badge.bolt svg { color:#1e1e22; width:16px; height:16px; }
.onb.center .onb-main { align-items:center; text-align:center; }
.onb.center .onb-list { text-align:left; }

/* settings extras (lifted from settings.html locals) */
.win.settings { width:720px; }
.secondary { color:var(--label-2); font-size:12px; }
.dots-pw { letter-spacing:2px; color:var(--label-2); font-size:14px; }
.btnrow { display:flex; gap:10px; margin-top:18px; flex-wrap:wrap; }
.kref { width:56px; flex:none; display:flex; justify-content:center; }

/* doc-only chrome: the purpose/where/configure strip + view callout */
.meta-row { width:100%; display:grid; grid-template-columns:repeat(auto-fit,minmax(210px,1fr)); gap:12px; }
.meta-cell { background:rgba(255,255,255,.03); border:.5px solid var(--sep); border-radius:10px; padding:12px 14px; }
.meta-cell h5 { font-size:10px; text-transform:uppercase; letter-spacing:.08em; color:var(--label-3); margin-bottom:6px; font-weight:700; }
.meta-cell p { font-size:12.5px; color:var(--label-2); line-height:1.5; }
.meta-cell p b { color:var(--label); font-weight:600; }
.cfg { width:100%; display:flex; gap:11px; align-items:flex-start; padding:11px 14px; border-radius:10px; background:rgba(100,210,255,.08); border:.5px solid rgba(100,210,255,.22); font-size:12.5px; color:var(--label-2); line-height:1.5; }
.cfg svg { color:#7fd7ff; flex:none; margin-top:2px; width:15px; height:15px; }
.cfg b { color:var(--label); font-weight:600; }
.spec li code, .meta-cell code, .cfg code { font-family:var(--font-mono); font-size:12px; color:var(--label-2); background:rgba(255,255,255,.06); padding:1px 5px; border-radius:4px; }
.sublabel { width:100%; max-width:720px; font-size:11px; font-weight:700; color:var(--label-2); text-transform:uppercase; letter-spacing:.06em; margin-top:6px; }
.legend { width:min(900px,100%); display:flex; gap:14px; flex-wrap:wrap; justify-content:center; font-size:11.5px; color:var(--label-3); }
.legend span { display:inline-flex; align-items:center; gap:6px; }
.legend i { width:9px; height:9px; border-radius:3px; display:inline-block; }

/* paste transform feature */
.xform-row { width:100%; display:flex; gap:14px; flex-wrap:wrap; justify-content:center; align-items:center; }
.xform-card { width:264px; background:rgba(255,255,255,.03); border:.5px solid var(--sep); border-radius:11px; overflow:hidden; }
.xform-card .xh { display:flex; align-items:center; gap:8px; padding:9px 12px; border-bottom:.5px solid var(--sep); font-size:11.5px; color:var(--label-2); }
.xform-card .xh .tchip { width:20px; height:20px; }
.xform-card .xh .tchip svg { width:11px; height:11px; }
.xform-card pre { margin:0; padding:12px 13px; font-family:var(--font-mono); font-size:11.5px; line-height:1.55; color:var(--label); white-space:pre; overflow-x:auto; }
.xbadge { margin-left:auto; font-size:9.5px; font-weight:700; text-transform:uppercase; letter-spacing:.04em; padding:1px 6px; border-radius:4px; background:rgba(255,255,255,.08); color:var(--label-2); }
.xbadge.ok { background:rgba(50,215,75,.16); color:var(--green); }
.xarrow { display:flex; flex-direction:column; align-items:center; gap:5px; color:var(--accent-hi); font-size:10.5px; font-weight:600; }
.xarrow svg { width:22px; height:22px; }
.code-card { width:100%; background:rgba(0,0,0,.28); border:.5px solid var(--sep); border-radius:8px; padding:12px 14px; font-family:var(--font-mono); font-size:11.5px; line-height:1.6; color:var(--label); white-space:pre-wrap; overflow-x:auto; }
.code-card .cm { color:var(--label-3); }
.code-card .kw { color:#d07bff; }
.code-card .str { color:#7fd7ff; }

/* update notes / what's new */
.updnote { display:flex; flex-direction:column; }
.upd-hero { display:flex; align-items:center; gap:14px; padding:22px 24px 14px; }
.upd-hero h2 { font-size:20px; font-weight:700; letter-spacing:-.02em; font-family:"SF Pro Display",var(--font-ui); }
.upd-ver { font-size:12px; color:var(--label-2); margin-top:3px; }
.upd-body { padding:0 24px 4px; max-height:300px; overflow-y:auto; }
.upd-sec { font-size:11px; font-weight:700; text-transform:uppercase; letter-spacing:.06em; color:var(--label-2); margin:14px 0 8px; }
.upd-item { display:flex; gap:11px; align-items:flex-start; padding:8px 0; border-bottom:.5px solid var(--sep); }
.upd-item:last-child { border-bottom:0; }
.upd-ic { width:24px; height:24px; border-radius:7px; flex:none; display:grid; place-items:center; color:#fff; margin-top:1px; }
.upd-ic svg { width:14px; height:14px; }
.upd-item.feat .upd-ic { background:linear-gradient(160deg,#d07bff,#bf5af2); }
.upd-item.fix .upd-ic { background:rgba(255,255,255,.08); color:var(--green); }
.upd-item b { font-size:13px; font-weight:600; }
.upd-item p { font-size:12px; color:var(--label-2); line-height:1.45; margin-top:1px; }
.upd-item .fixline { font-size:12.5px; color:var(--label); line-height:1.45; }
.upd-foot { display:flex; align-items:center; gap:12px; padding:14px 24px 18px; border-top:.5px solid var(--sep); }
.upd-foot .grow { flex:1; }
.upd-check { display:flex; align-items:center; gap:8px; font-size:12.5px; color:var(--label-2); cursor:pointer; }

/* about window */
.about { padding:28px 30px 20px; display:flex; flex-direction:column; align-items:center; text-align:center; gap:3px; }
.about-icon { width:84px; height:84px; border-radius:21px; display:grid; place-items:center; background:linear-gradient(160deg,var(--accent-hi),var(--accent)); box-shadow:0 16px 40px rgba(10,132,255,.4), inset 0 1px 0 rgba(255,255,255,.3); color:#fff; margin-bottom:12px; }
.about-icon svg { width:44px; height:44px; }
.about h2 { font-size:22px; font-weight:700; letter-spacing:-.02em; font-family:"SF Pro Display",var(--font-ui); }
.about-ver { font-size:12px; color:var(--label-2); }
.about-tag { font-size:13px; color:var(--label); margin-top:9px; }
.about-acr { font-size:11.5px; color:var(--label-2); margin-top:6px; }
.about-acr b { color:var(--accent-hi); font-weight:700; }
.about-sec { display:flex; align-items:center; gap:7px; font-size:11px; color:var(--label-2); margin-top:13px; padding:6px 12px; border-radius:8px; background:rgba(255,255,255,.04); border:.5px solid var(--sep); }
.about-sec svg { color:var(--green); width:13px; height:13px; flex:none; }
.about-links { display:flex; gap:8px; margin-top:17px; flex-wrap:wrap; justify-content:center; }
.about-links2 { display:flex; gap:2px; margin-top:6px; flex-wrap:wrap; justify-content:center; }
.about-copy { font-size:11px; color:var(--label-3); margin-top:16px; }

/* user notifications (#15) — advisory + permission notice cards, What's-New styling */
.ntf-card { overflow:hidden; }
.ntf-hero { display:flex; align-items:center; gap:13px; padding:16px 18px 12px; }
.ntf-ic { width:42px; height:42px; border-radius:11px; flex:none; display:grid; place-items:center; box-shadow:0 6px 16px rgba(0,0,0,.3); }
.ntf-ic svg { width:22px; height:22px; }
.ntf-ic.warn { background:linear-gradient(160deg,#ffc24d,#ff9f0a); color:#1e1e22; }
.ntf-ic.alert { background:linear-gradient(160deg,#ff6a60,#ff453a); color:#fff; }
.ntf-hero h3 { font-size:15px; font-weight:700; letter-spacing:-.01em; }
.ntf-hero .ntf-sub { font-size:12px; color:var(--label-2); margin-top:2px; }
.ntf-body { padding:4px 18px 2px; }
.ntf-line { font-size:12.5px; color:var(--label); line-height:1.5; }
.ntf-line b { font-weight:600; }
.ntf-foot { display:flex; align-items:center; gap:10px; padding:13px 18px 16px; border-top:.5px solid var(--sep); margin-top:12px; }
.ntf-foot .grow { flex:1; }
.ntf-check { display:flex; align-items:center; gap:8px; font-size:12.5px; color:var(--label-2); cursor:pointer; }
.ntf-actions { display:flex; gap:8px; align-items:center; }

/* surface 16 — Settings ▸ Logs (Timeline, the picked layout). Scoped to #s16 so the
   840px width can't disturb the Settings surface (#s11), which keeps .win.settings at 720. */
#s16 .win.settings { width:840px; }
#s16 .s-content.logs { padding:0; display:flex; flex-direction:column; overflow:hidden; }
#s16 .logs-head { padding:18px 24px 0; }
#s16 .logs-toolbar { display:flex; align-items:center; gap:10px; padding:13px 24px; border-bottom:.5px solid var(--sep); }
#s16 .logs-toolbar .field { flex:1; display:flex; align-items:center; gap:7px; background:rgba(0,0,0,.22); border:.5px solid rgba(255,255,255,.08); border-radius:8px; padding:6px 10px; }
#s16 .logs-toolbar .field svg { color:var(--label-2); }
#s16 .logs-toolbar .field input { flex:1; border:0; outline:0; background:transparent; color:var(--label); font:inherit; font-size:13px; }
#s16 .logs-toolbar .field input::placeholder { color:var(--label-3); }
#s16 .logs-toolbar .seg button { padding:5px 11px; }
#s16 .grow { flex:1; }
#s16 .loglist { flex:1; overflow-y:auto; max-height:392px; }
#s16 .lrow { display:flex; gap:13px; align-items:flex-start; padding:11px 24px; border-bottom:.5px solid var(--sep); }
#s16 .lrow:last-child { border-bottom:0; }
#s16 .lrow.notice { background:rgba(255,255,255,.018); }
#s16 .lrow .when { font:500 11px/1.5 var(--font-mono); color:var(--label-3); width:74px; flex:none; padding-top:1px; }
#s16 .lvl { font:700 9.5px/1 var(--font-ui); letter-spacing:.04em; text-transform:uppercase; padding:4px 0; border-radius:4px; flex:none; width:50px; text-align:center; margin-top:1px; }
#s16 .lvl.info { color:var(--teal); background:rgba(100,210,255,.14); }
#s16 .lvl.warn { color:var(--orange); background:rgba(255,159,10,.16); }
#s16 .lvl.err { color:var(--red); background:rgba(255,69,58,.16); }
#s16 .lvl.debug { color:var(--label-2); background:rgba(255,255,255,.07); }
#s16 .lbody { flex:1; min-width:0; }
#s16 .lmsg { font-size:12.5px; color:var(--label); line-height:1.4; }
#s16 .lmsg .lcat { font-family:var(--font-mono); font-size:11px; color:var(--label-2); margin-right:8px; }
#s16 .lmeta { display:flex; align-items:center; gap:9px; margin-top:4px; font-size:11px; color:var(--label-2); flex-wrap:wrap; }
#s16 .ln-ic { width:30px; height:30px; border-radius:8px; display:grid; place-items:center; flex:none; color:#fff; margin-top:1px; }
#s16 .ln-ic svg { width:17px; height:17px; }
#s16 .ln-ic.warn { background:linear-gradient(160deg,#ffb340,#ff9f0a); }
#s16 .ln-ic.alert { background:linear-gradient(160deg,#ff6a60,#ff453a); }
#s16 .ln-head { display:flex; align-items:center; gap:9px; }
#s16 .ln-title { font-size:13px; font-weight:600; color:var(--label); }
#s16 .ln-msg { font-size:12px; color:var(--label-2); line-height:1.45; margin-top:3px; }
#s16 .ln-msg b { color:var(--label); font-weight:600; }
#s16 .cbadge { font:600 10px/1 var(--font-mono); color:var(--label-2); background:rgba(255,255,255,.08); padding:2px 6px; border-radius:999px; }
#s16 .nstate { font-size:10px; font-weight:700; text-transform:uppercase; letter-spacing:.04em; padding:2px 7px; border-radius:4px; }
#s16 .nstate.active { color:var(--orange); background:rgba(255,159,10,.16); }
#s16 .nstate.snoozed { color:var(--teal); background:rgba(100,210,255,.14); }
#s16 .nstate.closed { color:var(--label-2); background:rgba(255,255,255,.08); }
#s16 .nstate.resolved { color:var(--green); background:rgba(50,215,75,.14); }
#s16 .lactions { display:flex; gap:6px; margin-top:9px; flex-wrap:wrap; align-items:center; }
#s16 .btn.sm.done { color:var(--green); background:rgba(50,215,75,.10); border-color:rgba(50,215,75,.32); cursor:default; }
#s16 .btn.sm.done svg { width:12px; height:12px; color:var(--green); }
#s16 .btn.sm.off { opacity:.38; cursor:not-allowed; }
#s16 .chose { display:inline-flex; align-items:center; gap:6px; font-size:11px; color:var(--label-2); }
#s16 .chose svg { width:12px; height:12px; color:var(--green); }
#s16 .logs-foot { display:flex; align-items:center; gap:11px; padding:12px 24px; border-top:.5px solid var(--sep); background:rgba(0,0,0,.18); }
#s16 .retain { font-size:11px; color:var(--label-3); }
#s16 .buildchip { font:700 9.5px/1 var(--font-mono); letter-spacing:.05em; padding:3px 6px; border-radius:4px; background:rgba(255,255,255,.08); color:var(--label-2); }
#s16 .buildchip.debug { color:var(--purple); background:rgba(191,90,242,.16); }
#s16 .sicon.logs { background:linear-gradient(160deg,#7d7d82,#48484a); }
"""

# ------------------------------------------------------------------ helpers


def head(num, title, status, stcls, alt=False):
    cls = "num alt" if alt else "num"
    return (f'<div class="surface-h"><span class="{cls}">{num}</span>'
            f'<h2>{title}</h2><span class="st {stcls}">{status}</span></div>')


def meta(purpose, where, configure=None):
    cells = (f'<div class="meta-cell"><h5>Purpose</h5><p>{purpose}</p></div>'
             f'<div class="meta-cell"><h5>Where it lives</h5><p>{where}</p></div>')
    if configure:
        cells += f'<div class="meta-cell"><h5>How it configures</h5><p>{configure}</p></div>'
    return f'<div class="meta-row">{cells}</div>'


def spec(items, maps):
    lis = "".join(f"<li>{x}</li>" for x in items)
    return (f'<div class="spec"><h4>Build</h4><ul>{lis}</ul>'
            f'<div class="maps">Maps to: {maps}</div></div>')


def cfg(text):
    return (f'<div class="cfg"><svg><use href="#i-sliders"/></svg>'
            f'<div>{text}</div></div>')


def vbar(group, label, options, note=None):
    """options: list of (variant, text, rationale, is_pick)."""
    btns = ""
    for v, t, r, pick in options:
        p = " data-pick" if pick else ""
        btns += f'<button data-variant="{v}"{p} data-rationale="{r}">{t}</button>'
    extra = f'<span class="vtag">{note}</span>' if note else ""
    return (f'<div class="variant-bar" data-group="{group}">'
            f'<span class="variant-label">{label}</span>'
            f'<div class="seg">{btns}</div>{extra}</div>'
            f'<div class="rationale" data-group="{group}"></div>')


def pane(group, variant, html):
    return f'<div class="variant-pane" data-group="{group}" data-variant="{variant}">{html}</div>'


def variants(inner):
    return f'<div class="variants">{inner}</div>'


# reusable mock fragments ------------------------------------------------------

def search_header(placeholder="Search history…"):
    return ('<div class="p-search"><div class="field"><svg class="icon-sm">'
            '<use href="#i-search"/></svg><input placeholder="' + placeholder +
            '" readonly></div><div class="p-close"><svg class="icon-sm">'
            '<use href="#i-x"/></svg></div></div>')


PILLS = ('<div class="cats">'
         '<span class="pill" aria-selected="true">All <span class="cnt">25</span></span>'
         '<span class="pill">Text <span class="cnt">12</span></span>'
         '<span class="pill">Links <span class="cnt">5</span></span>'
         '<span class="pill">Images <span class="cnt">4</span></span>'
         '<span class="pill">Code <span class="cnt">3</span></span>'
         '<span class="pill">Secrets <span class="cnt">1</span></span></div>')

INLINE_ACTIONS = ('<div class="row-actions">'
                  '<div class="ra-btn" title="Paste"><svg class="icon-sm"><use href="#i-return"/></svg></div>'
                  '<div class="ra-btn" title="Pin"><svg class="icon-sm"><use href="#i-pin"/></svg></div>'
                  '<div class="ra-btn" title="Move to Secure"><svg class="icon-sm"><use href="#i-shield"/></svg></div>'
                  '<div class="ra-btn danger" title="Delete"><svg class="icon-sm"><use href="#i-trash"/></svg></div></div>')


# ============================================================ BODY
B = []

# ---- header + toc
B.append('''
<header class="stage-head rise">
  <div class="eyebrow">CopyNest · UX design doc</div>
  <h1>Chosen design, assembled</h1>
  <p class="lede2">Every surface with the variant you picked and the corrections you asked for, grouped by function, each with what it is for, where it shows up, how it is configured, and the work it needs. One idea ties it together: a <b style="color:var(--label)">View settings</b> panel that hands the history panel's look and behaviour to the user. The switchers below are live, so flip any option to see it.</p>
</header>
<div class="legend rise" style="animation-delay:.03s">
  <span><i style="background:var(--green)"></i> Shipped</span>
  <span><i style="background:var(--orange)"></i> Partial</span>
  <span><i style="background:rgba(255,255,255,.3)"></i> Planned</span>
  <span><svg class="icon-sm" style="color:#7fd7ff"><use href="#i-sliders"/></svg> View setting</span>
</div>
''')

B.append('''
<nav class="toc rise" style="animation-delay:.05s">
  <a href="#view"><span class="n"><svg class="icon-sm"><use href="#i-sliders"/></svg></span> View settings</a>
  <a href="#s1"><span class="n">1</span> Menu bar &amp; menu</a>
  <a href="#s2"><span class="n">2</span> History panel</a>
  <a href="#s3"><span class="n">3</span> Fast access</a>
  <a href="#s4"><span class="n">4</span> Search</a>
  <a href="#s5"><span class="n">5</span> Preview / peek</a>
  <a href="#s6"><span class="n">6</span> Row actions</a>
  <a href="#s7"><span class="n">7</span> Masked recording</a>
  <a href="#s8"><span class="n">8</span> Credential reveal</a>
  <a href="#s9"><span class="n">9</span> Locked panel</a>
  <a href="#s10"><span class="n">10</span> Onboarding</a>
  <a href="#s11"><span class="n">11</span> Settings</a>
  <a href="#s12"><span class="n">12</span> Paste transform</a>
  <a href="#s13"><span class="n">13</span> Update notes</a>
  <a href="#s14"><span class="n">14</span> About</a>
  <a href="#s15"><span class="n">15</span> User notifications</a>
  <a href="#s16"><span class="n">16</span> Logs</a>
</nav>
''')

# ---- VIEW SETTINGS (cross-cutting) -------------------------------------------
view_window = '''
<div class="win settings" style="width:560px">
  <div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">Settings — View</div></div>
  <div class="s-content" style="padding:20px 24px">
    <h2 style="font-size:17px;margin-bottom:4px">View</h2>
    <div class="sub">How the history panel looks and behaves. Changes apply to the open panel live.</div>
    <div class="group">
      <div class="frow"><div class="lab">Preview pane<span class="hint">Off = single column with Space peek · On = master-detail</span></div><div class="spacer"></div><div class="seg"><button>Off</button><button aria-selected="true">On</button></div></div>
      <div class="frow"><div class="lab">Paste on select<span class="hint">Preview off only: a click pastes the row and closes the panel</span></div><div class="spacer"></div><div class="switch"></div></div>
      <div class="frow"><div class="lab">Row density</div><div class="spacer"></div><div class="seg"><button>Compact</button><button aria-selected="true">Comfortable</button><button>Rich</button></div></div>
      <div class="frow"><div class="lab">Type indicator</div><div class="spacer"></div><div class="seg"><button aria-selected="true">Icon chip</button><button>Color bar</button></div></div>
      <div class="frow"><div class="lab">Inline row actions<span class="hint">Show Paste · Pin · Delete on the selected row</span></div><div class="spacer"></div><div class="switch on"></div></div>
      <div class="frow"><div class="lab">Quick-strip mode<span class="hint">Open as a compact last-clips bar; ⌥⌘V again expands</span></div><div class="spacer"></div><div class="switch"></div></div>
    </div>
  </div>
</div>
'''
B.append('<section class="surface rise" id="view">'
         + head('<svg class="icon-sm"><use href="#i-sliders"/></svg>',
                'View settings', 'New · cross-cutting', 'planned', alt=True)
         + meta(
             "Hand the look and feel of the history panel to the user. Everything you marked &ldquo;configurable&rdquo; collects here instead of being a fixed decision.",
             "A new <b>View</b> tab in Settings, plus a lightweight popover you can pull from the panel itself. Both write the same state.",
             "This <i>is</i> the configuration surface. The five controls below drive layout, density, type indicator, inline actions, and quick-strip mode across the whole app.")
         + view_window
         + spec([
             'A <b>View</b> tab in the Settings sidebar and a small <b>view popover</b> on the panel, both bound to one source of truth.',
             'New <code>AppSettings</code> fields: <code>previewPaneEnabled: Bool</code>, <code>rowDensity {compact, comfortable, rich}</code>, <code>typeIndicator {chip, bar}</code>, <code>inlineActions: Bool</code>, <code>quickStripMode: Bool</code>, <code>pasteOnSelect: Bool</code>.',
             'The panel reads them reactively. Changing a control re-renders the open panel; no relaunch.',
             '<b>Paste on select:</b> with the preview pane off and this on, a click on the row body pastes the item and closes the panel. Pin and Delete inline buttons stay exceptions; the inline Paste button also pastes and closes. Ignored while preview is on, where a click selects to show the detail.',
             'Defaults: preview <b>On</b>, density <b>Comfortable</b>, indicator <b>Icon chip</b>, inline actions <b>On</b>, quick strip <b>Off</b>, paste-on-select <b>Off</b>.',
         ], '<code>Settings/SettingsView.swift</code> (new tab), <code>Models/Settings.swift</code> (new fields), <code>Panel/HistoryPanelViewModel.swift</code> + <code>HistoryRowView.swift</code> (read state).')
         + '</section>')

# ---- 1 MENU BAR --------------------------------------------------------------
menu_states = '''
<div style="display:flex;gap:10px">
  <div style="text-align:center"><span style="display:inline-grid;place-items:center;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg></span><div class="mockcap" style="margin-top:5px">Idle</div></div>
  <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span class="mb-pulse" style="position:absolute;right:5px;top:6px"></span></span><div class="mockcap" style="margin-top:5px">Capturing</div></div>
  <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span style="position:absolute;right:3px;bottom:1px;width:13px;height:13px;border-radius:50%;background:var(--gray);border:1.5px solid #1a1a1e;display:grid;place-items:center"><svg style="width:8px;height:8px;color:#fff"><use href="#i-lock"/></svg></span></span><div class="mockcap" style="margin-top:5px">Locked</div></div>
  <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span style="position:absolute;right:3px;bottom:1px;width:13px;height:13px;border-radius:50%;background:var(--accent);border:1.5px solid #1a1a1e;display:grid;place-items:center"><svg style="width:8px;height:8px;color:#fff"><use href="#i-sync"/></svg></span></span><div class="mockcap" style="margin-top:5px">Sync busy</div></div>
  <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span style="position:absolute;right:2px;top:3px;width:14px;height:14px;border-radius:50%;background:var(--indigo);border:1.5px solid #1a1a1e;display:grid;place-items:center"><svg style="width:9px;height:9px;color:#fff"><use href="#i-sparkle"/></svg></span></span><div class="mockcap" style="margin-top:5px">Update</div></div>
</div>
'''
menu_pop = '''
<div class="menu mb-pop" style="width:300px">
  <div class="last">
    <span class="tchip text" style="width:24px;height:24px"><svg style="width:13px;height:13px"><use href="#i-text"/></svg></span>
    <div style="flex:1;min-width:0"><div class="preview" style="font-size:12.5px">Hey team. Pushed the fix for the rate-limiter…</div><div class="meta" style="margin-top:2px">Slack · 2 min ago</div></div>
    <button class="btn prom sm">Paste</button>
  </div>
  <div class="quick">
    <button class="btn qbtn"><svg class="icon-sm"><use href="#i-hand"/></svg>Pause</button>
    <button class="btn qbtn"><svg class="icon-sm"><use href="#i-lock"/></svg>Lock</button>
    <button class="btn qbtn"><svg class="icon-sm"><use href="#i-gear"/></svg>Settings</button>
  </div>
  <div style="display:flex;align-items:center;gap:10px;padding:9px 12px;border-top:.5px solid var(--sep)"><svg class="icon" style="width:15px;height:15px;color:var(--label-2)"><use href="#i-photo"/></svg><span style="flex:1;font-size:12.5px">Auto-capture screenshots</span><span class="switch on"></span></div>
  <div class="mhead">CopyNest · 25 items</div>
  <div class="mi"><svg><use href="#i-search"/></svg> Open history… <span class="k">⌥⌘V</span></div>
  <div class="sep"></div>
  <div class="mi" style="cursor:default"><svg style="color:var(--green)"><use href="#i-check-circle"/></svg> iCloud Sync: Up to date</div>
  <div class="mhead" style="padding-top:0">Last sync 12 sec ago • 3 devices</div>
  <div class="sep"></div>
  <div class="mi"><svg><use href="#i-sparkle"/></svg> What&rsquo;s New in 0.3…<span style="margin-left:auto;font-size:9.5px;font-weight:700;background:var(--indigo);color:#fff;border-radius:4px;padding:1px 5px">NEW</span></div>
  <div class="mi"><svg><use href="#i-info"/></svg> About CopyNest</div>
  <div class="mi"> Quit <span class="k">⌘Q</span></div>
</div>
'''
B.append('<section class="surface" id="s1">'
         + head('1', 'Menu bar &amp; menu', 'Shipped + extend', 'partial')
         + meta(
             "The always-there entry point. A status-item glyph that shows what CopyNest is doing, and a click target for the common commands.",
             "The right side of the macOS menu bar. The popover drops under the icon.",
             "Not user-configurable. The icon state is driven by app activity; the menu contents are fixed.")
         + '<p class="mockcap">Your pick: icon states, plus menu <b>variant B (rich popover)</b> carrying <b>variant A</b>&rsquo;s items — the count header and command list. Pause, Lock, and Settings sit only in the quick row, with a screenshot auto-capture switch just beneath them.</p>'
         + '<div style="display:flex;gap:22px;flex-wrap:wrap;justify-content:center;align-items:flex-start">'
         + menu_states + menu_pop + '</div>'
         + spec([
             '<b>Icon states</b> from <code>MenuBarController.updateState</code>: idle (plain), capturing (~150&nbsp;ms green pulse on commit), locked (gray lock badge while idle-locked), sync busy (rotating arrow while CloudKit pushes). Compose with layered SF Symbol images.',
             'Swap the plain <code>NSMenu</code> for a <b>popover</b> (NSPopover or borderless NSWindow hosting SwiftUI) anchored to the status item.',
             'Top of the popover: the <b>last clip</b> with a one-tap <b>Paste</b>, then a quick row (Pause · Lock · Settings).',
             '<b>Screenshot auto-capture switch:</b> a toggle row under the quick buttons, bound to <code>AppSettings.screenshotAutoCaptureEnabled</code> (the same flag as <code>Settings &rarr; Capture</code>). Flipping it writes through the settings plumbing so <code>ScreenshotWatcher</code> starts or stops live; it shows the current on/off state.',
             'Below it, variant A&rsquo;s list with no repeats: the <b>count header</b>, Open history (⌥⌘V), the iCloud status + last-sync line, About, and Quit (⌘Q). Lock, Pause, and Settings live only in the quick row above.',
             '<b>Update state:</b> after an update the icon shows a badge and the menu gains a <b>What&rsquo;s New</b> item, both clearing once the notes are viewed (see #13).',
             '<b>Notice state:</b> an amber badge + <b>1 item not captured</b> row for an advisory, a red badge + <b>Action needed: folder access</b> row for a permission notice (see #15). Permission outranks advisory in the badge.',
         ], '<code>MenuBar/MenuBarController.swift</code> (popover host + icon-state rendering; today a static <code>doc.on.clipboard</code> NSMenu).')
         + '</section>')

# ---- 2 HISTORY PANEL ---------------------------------------------------------
# quick-number + chip rows for the comfortable default
def crow(chip, body, meta_html, sel=False, actions=False, qn=None, mono=False):
    qn_html = f'<span class="qnum">{qn}</span>' if qn else ''
    cls = "row sel" if sel else "row"
    pv = f'<div class="preview{" mono" if mono else ""}">{body}</div>'
    act = INLINE_ACTIONS if actions else ''
    return (f'<div class="{cls}">{qn_html}<div class="tchip {chip[0]}"><svg><use href="#i-{chip[1]}"/></svg></div>'
            f'<div class="body">{pv}<div class="meta">{meta_html}</div></div>{act}</div>')


hero_md = '''
<div class="panel is-wide">
  ''' + search_header() + PILLS + '''
  <div style="display:flex">
    <div class="rows" style="width:340px;flex:none;border-right:.5px solid var(--sep)">
      <div class="row sel"><span class="qnum">1</span><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter retry storm…</div><div class="meta">Slack<span class="dot"></span>2 min ago</div></div>''' + INLINE_ACTIONS + '''</div>
      <div class="row"><span class="qnum">2</span><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/virtualvfix/CopyNest/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div><div class="size">48 B</div></div>
      <div class="row"><span class="qnum">3</span><div class="tchip code"><svg><use href="#i-code"/></svg></div><div class="body"><div class="preview mono">git rebase -i HEAD~5</div><div class="meta">Terminal<span class="dot"></span>1 d</div></div></div>
      <div class="row"><span class="qnum">4</span><div class="tchip image"><svg><use href="#i-photo"/></svg></div><div class="body"><div class="preview">IMG_2841.png</div><div class="meta">Screenshot<span class="dot"></span>11 min</div></div></div>
    </div>
    <div class="detail">
      <div class="dhead"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div><div style="font-weight:600;font-size:13px">Text snippet</div><div style="font-size:11px;color:var(--label-2)">from Slack</div></div></div>
      <div class="dbody"><div class="quote">Hey team. Pushed the fix for the rate-limiter retry storm. PR is up:
github.com/virtualvfix/CopyNest/pull/42
Reviews welcome before EOD.</div></div>
      <div class="dactions"><button class="btn prom"><svg class="icon-sm"><use href="#i-return"/></svg> Paste</button><button class="btn">Paste as text</button><button class="btn"><svg class="icon-sm"><use href="#i-sparkle"/></svg> Transform ▾</button></div>
    </div>
  </div>
  <div class="p-foot min"><div class="keys"><span><span class="kbd"><svg class="icon-sm"><use href="#i-return"/></svg></span> paste · <span class="kbd">⌥↩</span> as text · <span class="kbd">⌘P</span> pin · <span class="kbd">⌫</span> delete</span><span class="more"><span class="kbd">⌘.</span> more</span></div></div>
</div>
'''

single_col = '''
<div class="panel" style="width:420px">
  ''' + search_header() + PILLS + '''
  <div class="rows">
    <div class="row sel"><span class="qnum">1</span><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter retry storm…</div><div class="meta">Slack<span class="dot"></span>2 min ago</div></div>''' + INLINE_ACTIONS + '''</div>
    <div class="row"><span class="qnum">2</span><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/virtualvfix/CopyNest/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div><div class="size">48 B</div></div>
    <div class="row"><span class="qnum">3</span><div class="tchip code"><svg><use href="#i-code"/></svg></div><div class="body"><div class="preview mono">git rebase -i HEAD~5</div><div class="meta">Terminal<span class="dot"></span>1 d</div></div></div>
  </div>
  <div class="p-foot min"><div class="keys"><span><span class="kbd">Space</span> peek · <span class="kbd"><svg class="icon-sm"><use href="#i-return"/></svg></span> paste</span><span class="more"><span class="kbd">⌘.</span> more</span></div></div>
</div>
'''

layout_switch = variants(
    vbar('hp-layout', 'Preview pane', [
        ('on', 'On · master-detail', '<b>Preview On.</b> The detail updates on the right as you arrow through history. Full content and provenance stay in view, no mode switch. Costs about 200pt of width.', True),
        ('off', 'Off · single column', '<b>Preview Off.</b> The tightest layout, closest to v0.1. Press Space to peek the selected item without leaving the list.', False),
    ], note='View setting')
    + pane('hp-layout', 'on', hero_md)
    + pane('hp-layout', 'off', single_col))

# density panes
dens_compact = ('<div class="panel" style="width:400px"><div class="rows">'
                + crow(('text', 'text'), 'Hey team. Pushed the fix for the rate-limiter retry storm…', 'Slack · 2 min', sel=True).replace('class="row sel"', 'class="row sel compact"')
                + crow(('link', 'link'), 'github.com/virtualvfix/CopyNest/pull/42', 'Firefox · 4 min').replace('class="row"', 'class="row compact"')
                + crow(('code', 'code'), 'git rebase -i HEAD~5', 'Terminal · 1 d', mono=True).replace('class="row"', 'class="row compact"')
                + crow(('credential', 'key'), '<span class="dots">••••••••••••</span>', '1Password · 42 s').replace('class="row"', 'class="row compact"')
                + '</div></div>')

dens_comfortable = ('<div class="panel" style="width:400px"><div class="rows">'
                    + crow(('text', 'text'), 'Hey team. Pushed the fix for the rate-limiter retry storm…', 'Slack<span class="dot"></span>2 min', sel=True)
                    + crow(('link', 'link'), 'github.com/virtualvfix/CopyNest/pull/42', 'Firefox<span class="dot"></span>4 min')
                    + crow(('code', 'code'), 'git rebase -i HEAD~5', 'Terminal<span class="dot"></span>1 d', mono=True)
                    + '</div></div>')

dens_rich = '''
<div class="panel" style="width:400px"><div class="rows">
  <div class="row sel" style="padding:13px"><div class="thumb"><svg class="icon"><use href="#i-photo"/></svg></div><div class="body"><div class="preview">IMG_2841.png</div><div class="meta">Screenshot<span class="dot"></span>1024 × 768<span class="dot"></span>11 min</div></div></div>
  <div class="row" style="padding:13px"><div class="tchip text" style="width:36px;height:36px"><svg style="width:18px;height:18px"><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter retry storm. PR is up for review.</div><div class="meta">Slack<span class="dot"></span>324 B<span class="dot"></span>2 min</div></div></div>
  <div class="row" style="padding:13px"><div class="swatch" style="background:#0a84ff"></div><div class="body"><div class="preview mono">#0A84FF</div><div class="meta">Figma<span class="dot"></span>3 h</div></div></div>
</div></div>
'''

density_switch = variants(
    vbar('hp-density', 'Row density', [
        ('comfortable', 'Comfortable', '<b>Comfortable.</b> Two lines: content plus source, time, and TTL. The Mail and Messages density. Best scan-ability without feeling sparse. Default.', True),
        ('compact', 'Compact', '<b>Compact.</b> One line per row, no wrap. Fits the most rows for big histories, at the cost of the metadata line.', False),
        ('rich', 'Rich', '<b>Rich.</b> Larger thumbnails and roomier hit targets. Good for image-heavy work; fewer rows on screen.', False),
    ], note='View setting')
    + pane('hp-density', 'comfortable', dens_comfortable)
    + pane('hp-density', 'compact', dens_compact)
    + pane('hp-density', 'rich', dens_rich))

# type indicator panes
type_chip = ('<div class="panel" style="width:400px"><div class="rows">'
             + crow(('text', 'text'), 'Hey team. Pushed the fix for the rate-limiter…', 'Slack<span class="dot"></span>2 min', sel=True)
             + crow(('link', 'link'), 'github.com/virtualvfix/CopyNest/pull/42', 'Firefox<span class="dot"></span>4 min')
             + crow(('code', 'code'), 'git rebase -i HEAD~5', 'Terminal<span class="dot"></span>1 d', mono=True)
             + crow(('credential', 'key'), '<span class="dots">••••••••••••</span>', '1Password<span class="dot"></span>42 s')
             + '</div></div>')

def barrow(bar, body, meta_html, sel=False, mono=False):
    cls = "row sel" if sel else "row"
    pv = f'<div class="preview{" mono" if mono else ""}">{body}</div>'
    return (f'<div class="{cls}"><div class="tbar {bar}"></div>'
            f'<div class="body">{pv}<div class="meta">{meta_html}</div></div></div>')

type_bar = ('<div class="panel" style="width:400px"><div class="rows">'
            + barrow('text', 'Hey team. Pushed the fix for the rate-limiter…', 'Slack<span class="dot"></span>2 min', sel=True)
            + barrow('link', 'github.com/virtualvfix/CopyNest/pull/42', 'Firefox<span class="dot"></span>4 min')
            + barrow('code', 'git rebase -i HEAD~5', 'Terminal<span class="dot"></span>1 d', mono=True)
            + barrow('credential', '<span class="dots">••••••••••••</span>', '1Password<span class="dot"></span>42 s')
            + '</div></div>')

type_switch = variants(
    vbar('hp-type', 'Type indicator', [
        ('chip', 'Icon chip', '<b>Icon chip.</b> A colored rounded square with an SF Symbol — the macOS list idiom. Color and glyph give two cues at once. Default.', True),
        ('bar', 'Color bar', '<b>Color bar.</b> A thin color stripe on the leading edge. Very quiet and space-efficient; leans on color alone, so it is the lighter-weight choice.', False),
    ], note='View setting')
    + pane('hp-type', 'chip', type_chip)
    + pane('hp-type', 'bar', type_bar))

# fast-access mode panes
mode_inline = '''
<div class="panel" style="width:420px">
  ''' + search_header() + '''
  <div class="sec-head"><svg><use href="#i-pin"/></svg> Pinned <span class="count">2</span></div>
  <div class="rows">
    <div class="row"><span class="qnum">1</span><div class="tchip code"><svg><use href="#i-code"/></svg></div><div class="body"><div class="preview mono">ssh deploy@prod-01</div><div class="meta">pinned<span class="dot"></span>Terminal</div></div></div>
    <div class="row"><span class="qnum">2</span><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">linear.app/copynest/board</div><div class="meta">pinned<span class="dot"></span>Safari</div></div></div>
  </div>
  <div class="sec-head" style="color:var(--label-2)">Recent</div>
  <div class="rows">
    <div class="row sel"><span class="qnum">3</span><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div>''' + INLINE_ACTIONS + '''</div>
    <div class="row"><span class="qnum">4</span><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/virtualvfix/CopyNest/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div><div class="size">48 B</div></div>
  </div>
  <div class="p-foot min"><div class="keys"><span>Selected row reveals <b>Paste · Pin · Secure · Delete</b></span><span class="more"><span class="kbd">⌘.</span> more</span></div></div>
</div>
'''
mode_strip = '''
<div class="panel" style="width:480px">
  <div class="sec-head" style="text-transform:none;font-size:12px;color:var(--label-2)">Recent clips<span class="count" style="margin-left:auto">⌥⌘V again for the full list</span></div>
  <div class="strip">
    <div class="strip-card sel"><span class="qkey">1</span><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="sp">Hey team. Pushed the fix…</div><div class="sm-meta">Slack · 2 m</div></div>
    <div class="strip-card"><span class="qkey">2</span><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="sp">github.com/…/pull/42</div><div class="sm-meta">Firefox · 4 m</div></div>
    <div class="strip-card"><span class="qkey">3</span><div class="tchip code"><svg><use href="#i-code"/></svg></div><div class="sp mono">git rebase -i HEAD~5</div><div class="sm-meta">Terminal · 1 d</div></div>
    <div class="strip-card"><span class="qkey">4</span><div class="tchip image"><svg><use href="#i-photo"/></svg></div><div class="sp">IMG_2841.png</div><div class="sm-meta">Shot · 11 m</div></div>
  </div>
</div>
'''
mode_switch = variants(
    vbar('hp-mode', 'Fast-access mode', [
        ('inline', 'Inline actions', '<b>Inline actions (Fast access D).</b> The selected row reveals Paste · Pin · Delete; everything else stays in ⌘. Mouse users skip the menu for the common case.', True),
        ('strip', 'Quick strip', '<b>Quick strip (Fast access C).</b> An ultra-compact bar of the last few clips. Open, glance, click. ⌥⌘V again expands to the full panel.', False),
    ], note='View setting')
    + pane('hp-mode', 'inline', mode_inline)
    + pane('hp-mode', 'strip', mode_strip))

B.append('<section class="surface" id="s2">'
         + head('2', 'History panel', 'Shipped + extend', 'partial')
         + meta(
             "The core of the product: a searchable list of what you copied, open from anywhere, paste any item back. The high-frequency path is open &rarr; grab a top clip &rarr; paste.",
             "A floating, non-activating panel summoned with <b>⌥⌘V</b>. 520pt wide single-column, ~720pt with the preview pane.",
             "<b>View settings</b> control preview pane, row density, type indicator, the fast-access mode, and paste-on-select. The category filter (pills) is fixed.")
         + '<div class="sublabel">Layout · preview pane on or off</div>' + layout_switch
         + cfg('With the preview pane <b>off</b>, the <b>Paste on select</b> View setting makes a single click paste the row and close the panel. Pin and Delete inline buttons stay exceptions; the inline Paste button pastes and closes too.')
         + '<div class="sublabel">Row density · compact, comfortable, or rich</div>' + density_switch
         + '<div class="sublabel">Type indicator · icon chip or color bar</div>' + type_switch
         + '<div class="sublabel">Fast-access mode · inline actions or quick strip</div>' + mode_switch
         + cfg('All four switchers above are the same controls that live in <b>View settings</b>. Quick-paste numbers (<code>1</code>–<code>9</code>) and the minimal one-line footer are baked into every layout, not toggles.')
         + spec([
             '<span class="vtag">View setting</span><b>Preview pane:</b> single column or master-detail, toggled live. Off gives a Space-triggered peek (see #5).',
             '<span class="vtag">View setting</span><b>Row density:</b> compact, comfortable (default), or rich. Drives the <code>HistoryRowView</code> layout.',
             '<span class="vtag">View setting</span><b>Type indicator:</b> icon chip (default) or leading color bar. Keep the per-<code>PrimaryType</code> color map either way.',
             '<span class="vtag">View setting</span><b>Inline actions / quick strip:</b> the two fast-access modes from #3.',
             '<span class="vtag">View setting</span><b>Paste on select:</b> with the preview pane off, a click on the row body pastes and closes the panel. Pin and Delete inline buttons are the exception; the inline Paste button also pastes and closes. A click only ever selects while preview is on.',
             '<b>Category filter:</b> the shipped pill row with live counts. No change.',
             '<b>Move to Secure (inline):</b> a shield button reclassifies the row to the Secrets category <b>in place</b> — it keeps its slot (never jumps to the top) and the content masks. If the active filter is neither All nor Secrets, the panel switches to Secrets so the row stays visible. Hidden on rows that are already secret. Mirrors the ⌘. menu item (#6).',
             '<b>Quick numbers:</b> draw <code>1</code>–<code>9</code> on the first nine rows; bind ⌘1–9 (and bare 1–9 when search is empty) to paste that row. A local key monitor while the panel is key.',
             'Smart-paste, arrow-key nav, pinned section, and the contextual footer carry over from the shipped panel.',
         ], '<code>Panel/HistoryPanelView.swift</code>, <code>HistoryRowView.swift</code>, <code>HistoryPanelViewModel.swift</code>, <code>Components/CategoryPill.swift</code>. Preview body needs the v0.2 <code>preview</code> decryption.')
         + '</section>')

# ---- 3 FAST ACCESS -----------------------------------------------------------
usage = '''
<div class="usage">
  <div class="usage-row"><div class="ul">Grab one of the top few clips<small>open, pick, paste</small></div><div class="usage-bar"><div class="usage-fill" style="width:70%"></div></div><div class="uv">~70%</div></div>
  <div class="usage-row"><div class="ul">Search, then paste<small>type a word, hit return</small></div><div class="usage-bar"><div class="usage-fill" style="width:18%"></div></div><div class="uv">~18%</div></div>
  <div class="usage-row"><div class="ul">Reuse a pinned clip<small>the keepers</small></div><div class="usage-bar"><div class="usage-fill" style="width:7%"></div></div><div class="uv">~7%</div></div>
  <div class="usage-row"><div class="ul">Everything else<small>tag, edit, set TTL, save…</small></div><div class="usage-bar"><div class="usage-fill dim" style="width:5%"></div></div><div class="uv">~5%</div></div>
</div>
'''
place = '''
<div class="place">
  <div class="place-col fast">
    <h4><svg class="icon-sm"><use href="#i-bolt"/></svg> Always visible</h4>
    <ul>
      <li><svg class="icon-sm"><use href="#i-check"/></svg> Recent clips, newest first</li>
      <li><svg class="icon-sm"><use href="#i-check"/></svg> Quick numbers 1–9</li>
      <li><svg class="icon-sm"><use href="#i-check"/></svg> Search</li>
      <li><svg class="icon-sm"><use href="#i-check"/></svg> Inline Paste · Pin · Secure · Delete</li>
    </ul>
  </div>
  <div class="place-col buried">
    <h4><svg class="icon-sm"><use href="#i-sliders"/></svg> One keypress away (⌘.)</h4>
    <ul>
      <li><svg class="icon-sm"><use href="#i-tag"/></svg> Add tag, set TTL</li>
      <li><svg class="icon-sm"><use href="#i-pencil"/></svg> Edit before paste</li>
      <li><svg class="icon-sm"><use href="#i-save"/></svg> Save to file, open URL</li>
      <li><svg class="icon-sm"><use href="#i-ban"/></svg> Never capture from an app</li>
    </ul>
  </div>
</div>
'''
B.append('<section class="surface" id="s3">'
         + head('3', 'Fast access &amp; minimalism', 'Planned', 'planned')
         + meta(
             "Serve the top of the usage curve and nothing below it. Most of the time the user wants one of the newest few clips, so the panel makes that instant and buries the rest.",
             "The same ⌥⌘V panel. No new window; these are tuning rules for the high-frequency path.",
             "Two of these optimizations are <b>View settings</b>: inline actions (D) and quick-strip mode (C). Quick numbers (A) and minimal chrome (B) ship in the default panel.")
         + '<div class="sublabel">What people actually do</div>' + usage
         + '<div class="sublabel">Where each action lives</div>' + place
         + cfg('Your call: <b>inline actions (D)</b> and <b>quick-strip (C)</b> become View options, demoed in #2. <b>Quick numbers (A)</b> and <b>minimal chrome (B)</b> are folded into the default panel rather than toggles, since they cost nothing and only speed things up. Say the word if you would rather expose those two as switches too.')
         + spec([
             '<b>Quick numbers (A):</b> a slim <code>1</code>–<code>9</code> index on the first nine rows; ⌘1–9 and bare 1–9 paste that row. Highest-value change.',
             '<b>Minimal chrome (B):</b> fold the filter into the search header and collapse the footer to one line + ⌘. Frees about two rows of height.',
             '<span class="vtag">View setting</span><b>Inline actions (D):</b> Paste · Pin · Delete on the selected/hovered row.',
             '<span class="vtag">View setting</span><b>Quick strip (C):</b> an alternate ultra-minimal open mode showing the last N clips horizontally.',
             '<b>Pinned section:</b> group pinned rows under a small header above Recent; number top to bottom across both.',
         ], '<code>Panel/HistoryPanelView.swift</code> (key handling + layout), <code>HistoryRowView.swift</code>, <code>HistoryPanelViewModel.swift</code>.')
         + '</section>')

# ---- 4 SEARCH ----------------------------------------------------------------
search_live = '''
<div class="panel" style="width:360px">
  <div class="p-search"><div class="field"><svg class="icon-sm"><use href="#i-search"/></svg><span style="color:var(--label)">rate-limit</span><span class="caret"></span></div><div class="p-close"><svg class="icon-sm"><use href="#i-x"/></svg></div></div>
  <div class="cats"><span class="pill" aria-selected="true">All <span class="cnt">3</span></span><span class="pill">Text <span class="cnt">2</span></span><span class="pill">Code <span class="cnt">1</span></span></div>
  <div class="rows">
    <div class="row sel"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">…fix for the <span class="hl">rate-limit</span>er retry storm…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div></div>
    <div class="row"><div class="tchip code"><svg><use href="#i-code"/></svg></div><div class="body"><div class="preview mono"><span class="hl">RATE_LIMIT</span>_PER_MIN = 60</div><div class="meta">VS Code<span class="dot"></span>3 h</div></div></div>
  </div>
</div>
'''
search_empty = '''
<div class="panel" style="width:360px">
  <div class="p-search"><div class="field"><svg class="icon-sm"><use href="#i-search"/></svg><span style="color:var(--label)">xyzzy</span><span class="caret"></span></div><div class="p-close"><svg class="icon-sm"><use href="#i-x"/></svg></div></div>
  <div class="empty"><svg><use href="#i-search"/></svg><h3>No matches for “xyzzy”</h3><div style="font-size:12px">Try a different term, or clear the search.</div></div>
</div>
'''
B.append('<section class="surface" id="s4">'
         + head('4', 'Search', 'Partial', 'partial')
         + meta(
             "Narrow a long history fast. Type a word; the list filters live and the matched text is highlighted. About one in five sessions starts with a search.",
             "The search field at the top of the panel. Category pills re-count to match the query.",
             "Not configurable. Both states ship: live results and the empty state.")
         + '<p class="mockcap">Both states approved: live filtering with match highlight, and the no-results empty state.</p>'
         + '<div style="display:flex;gap:18px;flex-wrap:wrap;justify-content:center">' + search_live + search_empty + '</div>'
         + spec([
             'Live, debounced filtering (120&nbsp;ms) over <b>content + source app + tags</b>, with matched ranges highlighted via <code>AttributedString</code>.',
             'Category pills switch to <b>live counts</b> for the current query.',
             '<b>No-results</b> empty state with an icon, message, and a way to clear the search.',
             'Target: FTS5 over decrypted text and OCR&rsquo;d image text, subsecond on 5000 items. Today search matches the source-app name only.',
         ], '<code>Panel/HistoryPanelViewModel.swift</code> (refilter), <code>Storage/HistoryQuery.swift</code> (FTS5, planned).')
         + '</section>')

# ---- 5 PREVIEW ---------------------------------------------------------------
prev_text = '''
<div class="panel is-wide">
  ''' + search_header() + '''
  <div style="display:flex">
    <div class="rows" style="width:300px;flex:none;border-right:.5px solid var(--sep)">
      <div class="row sel"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div></div>
      <div class="row"><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/…/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div></div>
    </div>
    <div class="detail">
      <div class="dhead"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div><div style="font-weight:600;font-size:13px">Text snippet</div><div style="font-size:11px;color:var(--label-2)">from Slack</div></div></div>
      <div class="dbody"><div class="quote">Hey team. Pushed the fix for the rate-limiter retry storm. PR is up:
github.com/virtualvfix/CopyNest/pull/42
Reviews welcome before EOD.</div></div>
      <dl class="dmeta"><dt>Formats</dt><dd>plain, rtf</dd><dt>Source</dt><dd>Slack</dd><dt>Captured</dt><dd>2 min ago</dd><dt>Expires</dt><dd>in 7 days</dd></dl>
      <div class="dactions"><button class="btn prom"><svg class="icon-sm"><use href="#i-return"/></svg> Paste</button><button class="btn">Paste as text</button><button class="btn"><svg class="icon-sm"><use href="#i-sparkle"/></svg> Transform ▾</button></div>
    </div>
  </div>
</div>
'''
prev_image = '''
<div class="panel is-wide">
  ''' + search_header() + '''
  <div style="display:flex">
    <div class="rows" style="width:300px;flex:none;border-right:.5px solid var(--sep)">
      <div class="row"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div></div>
      <div class="row sel"><div class="tchip image"><svg><use href="#i-photo"/></svg></div><div class="body"><div class="preview">IMG_2841.png</div><div class="meta">Screenshot<span class="dot"></span>11 min</div></div></div>
    </div>
    <div class="detail">
      <div class="dhead"><div class="thumb"><svg class="icon-sm"><use href="#i-photo"/></svg></div><div><div style="font-weight:600;font-size:13px">IMG_2841.png</div><div style="font-size:11px;color:var(--label-2)">from Screenshot</div></div></div>
      <div class="dbody"><div style="width:100%;height:150px;border-radius:8px;background:linear-gradient(135deg,#3a3a42,#26262c);border:.5px solid var(--sep);display:grid;place-items:center;color:var(--label-3)"><svg style="width:34px;height:34px"><use href="#i-photo"/></svg></div></div>
      <dl class="dmeta"><dt>Dimensions</dt><dd>1024 × 768</dd><dt>Format</dt><dd>PNG</dd><dt>Size</dt><dd>412 KB</dd><dt>EXIF</dt><dd>stripped on capture</dd></dl>
      <div class="dactions"><button class="btn prom"><svg class="icon-sm"><use href="#i-return"/></svg> Paste</button><button class="btn"><svg class="icon-sm"><use href="#i-save"/></svg> Save…</button></div>
    </div>
  </div>
</div>
'''
prev_switch = variants(
    vbar('prev', 'Selected item', [
        ('text', 'Text', '<b>Text.</b> The full snippet, the formats it carries, source, capture time, and expiry. Paste straight from the detail.', True),
        ('image', 'Image', '<b>Image.</b> A larger thumbnail with dimensions, format, and size. EXIF is stripped on capture, and the pane says so.', False),
    ])
    + pane('prev', 'text', prev_text)
    + pane('prev', 'image', prev_image))
B.append('<section class="surface" id="s5">'
         + head('5', 'Preview / peek', 'Planned', 'planned')
         + meta(
             "Read or confirm an item before pasting it. The detail shows the whole thing plus where it came from and when it expires.",
             "The right pane of the master-detail panel, or a Space-triggered overlay when the preview pane is off.",
             "Shown when <b>Preview pane = On</b> (#2). With preview off, Space peeks the selected item inline.")
         + '<p class="mockcap">Both approved. Visible only when preview is enabled in View settings.</p>'
         + prev_switch
         + spec([
             'A detail pane bound to the selected row: full text for snippets, thumbnail + metadata for images (dimensions, format, size, <b>EXIF stripped</b>, captured time, TTL).',
             'Rendered as the master-detail pane when preview is On; as a Space overlay when preview is Off.',
             'Pane actions: Paste, Paste as text, Save to file (images), and <b>Transform ▾</b> to clean the clip before it pastes (see #12).',
         ], 'new <code>DetailPane</code> in <code>Panel/</code>; needs the decrypted <code>preview</code> / payload.')
         + '</section>')

# ---- 6 ROW ACTIONS -----------------------------------------------------------
row_menu = '''
<div class="menu" style="width:250px">
  <div class="mi hi"><svg><use href="#i-return"/></svg> Paste <span class="k">↩</span></div>
  <div class="mi"><svg><use href="#i-doc"/></svg> Paste as plain text <span class="k">⌥↩</span></div>
  <div class="mi"><svg><use href="#i-sparkle"/></svg> Paste with transform <span class="k">⌥⌘↩</span></div>
  <div class="mi"><svg><use href="#i-copy"/></svg> Copy (don’t paste)</div>
  <div class="sep"></div>
  <div class="mi"><svg><use href="#i-pin"/></svg> Pin <span class="k">⌘P</span></div>
  <div class="mi"><svg><use href="#i-tag"/></svg> Add tag…</div>
  <div class="mi"><svg><use href="#i-timer"/></svg> Set TTL…</div>
  <div class="mi"><svg><use href="#i-shield"/></svg> Move to Secure</div>
  <div class="sep"></div>
  <div class="mi"><svg><use href="#i-pencil"/></svg> Edit before paste… <span class="k">⌘E</span></div>
  <div class="mi"><svg><use href="#i-save"/></svg> Save to file…</div>
  <div class="mi"><svg><use href="#i-arrow-ur"/></svg> Open URL <span class="k">⌘↩</span></div>
  <div class="sep"></div>
  <div class="mi"><svg><use href="#i-ban"/></svg> Never capture from “Slack”</div>
  <div class="mi"><svg><use href="#i-info"/></svg> Show details</div>
  <div class="sep"></div>
  <div class="mi danger"><svg><use href="#i-trash"/></svg> Delete <span class="k">⌫</span></div>
</div>
'''
B.append('<section class="surface" id="s6">'
         + head('6', 'Row action menu', 'Planned', 'planned')
         + meta(
             "The full set of things you can do to one clip. The top four (Paste, Pin, Move to Secure, Delete) are also the inline actions; the long tail lives here.",
             "Right-click or ⌃-click a row, or press ⌘. on the focused row.",
             "Not configurable. &ldquo;Open URL&rdquo; only appears on link rows; security items honor the retention model.")
         + '<p class="mockcap">Approved as designed.</p>' + row_menu
         + spec([
             'A SwiftUI <code>.contextMenu</code> (right-click / ⌃click) plus a <b>⌘.</b> handler on the focused row.',
             'Each item maps to a view-model intent. Paste / Pin / Delete / Paste-as-text are shared with the footer keys and the inline actions.',
             '&ldquo;Open URL&rdquo; only on link rows; &ldquo;Move to Secure&rdquo; and &ldquo;Set TTL&rdquo; respect the security model.',
             '<b>Move to Secure</b> reclassifies the row to Secrets in place (keeps its position, masks the content, applies the credential TTL) and switches the filter to Secrets when needed so the row stays on screen. Also an inline row action (#2); hidden on rows that are already secret.',
         ], '<code>Panel/HistoryRowView.swift</code> + view-model intents (today only tap-to-select exists).')
         + '</section>')

# ---- 7 MASKED ----------------------------------------------------------------
masked = '''
<div class="panel" style="width:420px">
  ''' + search_header() + '''
  <div class="banner warn"><svg class="icon-sm"><use href="#i-warn"/></svg> Recording detected. Contents hidden.</div>
  <div class="rows">
    <div class="row sel"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><span class="redacted" style="width:190px"></span><div class="meta">text · 324 B · Slack · 2 min</div></div></div>
    <div class="row"><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><span class="redacted" style="width:140px"></span><div class="meta">link · Firefox · 4 min</div></div></div>
    <div class="row"><div class="tchip credential"><svg><use href="#i-key"/></svg></div><div class="body"><span class="redacted" style="width:110px"></span><div class="meta">credential · 1Password · 42 s</div></div></div>
  </div>
  <div class="p-foot min"><div class="keys"><span><svg class="icon-sm" style="vertical-align:-2px"><use href="#i-touchid"/></svg> Touch ID to reveal an item</span></div></div>
</div>
'''
B.append('<section class="surface" id="s7">'
         + head('7', 'Masked while recording', 'Planned', 'planned')
         + meta(
             "Keep clipboard contents off a shared or recorded screen. When a recorder is running, rows show their type and metadata but the content is blanked.",
             "The whole panel, automatically, whenever a screen recorder is active.",
             "On/off via <code>Security &rarr; Mask history while recording</code>. Reveal one item with Touch ID.")
         + '<p class="mockcap">Approved as designed. Auto-engages when a screen recorder is active.</p>' + masked
         + spec([
             'Observe <code>ScreenRecordingDetector</code> &rarr; set <code>isMaskedForRecording</code> (today hardcoded false; the detector is already built).',
             'Rows show type + size + source + TTL; the content becomes a redacted block. A warning banner sits on top; Touch ID reveals one item.',
             'Independent of <code>NSWindow.sharingType = .none</code> (already shipped), which keeps the panel out of recordings entirely.',
         ], '<code>Security/ScreenRecordingDetector.swift</code> + <code>HistoryPanelViewModel</code> + <code>HistoryRowView</code> (redaction already renders).')
         + '</section>')

# ---- 8 CREDENTIAL REVEAL -----------------------------------------------------
cred_masked = '''
<div class="panel" style="width:380px">
  <div class="mockcap" style="padding:8px 13px 0;text-align:left">Masked (default) — the eye reveals</div>
  <div class="rows"><div class="row sel"><div class="tchip credential"><svg><use href="#i-key"/></svg></div><div class="body"><div class="preview"><span class="dots">••••••••••••••••</span> <span style="color:var(--label-3);font-size:11px">24 chars</span></div><div class="meta">1Password<span class="dot"></span><span class="ttl"><svg class="icon-sm"><use href="#i-timer"/></svg>42 s</span></div></div>
    <div class="row-actions"><div class="ra-btn" title="Reveal"><svg class="icon-sm"><use href="#i-eye"/></svg></div><div class="ra-btn" title="Paste"><svg class="icon-sm"><use href="#i-return"/></svg></div></div>
  </div></div>
</div>
'''
cred_revealed = '''
<div class="panel" style="width:380px">
  <div class="mockcap" style="padding:8px 13px 0;text-align:left">Revealed (Touch ID passed) — the eye hides again</div>
  <div class="rows"><div class="row sel"><div class="tchip credential"><svg><use href="#i-key"/></svg></div><div class="body"><div class="preview mono">sk-9f3kQ2zR7mLpX8vT1nW4bH6c</div><div class="meta">1Password<span class="dot"></span>hidden when the panel closes</div></div>
    <div class="row-actions"><div class="ra-btn pinned" title="Hide"><svg class="icon-sm"><use href="#i-eye"/></svg></div><div class="ra-btn" title="Paste"><svg class="icon-sm"><use href="#i-return"/></svg></div></div>
  </div></div>
</div>
'''
B.append('<section class="surface" id="s8">'
         + head('8', 'Credential reveal', 'Partial', 'partial')
         + meta(
             "Let the user see a stored secret on purpose, without leaving it visible by default. Credential rows are masked until you ask.",
             "Any credential row in the panel.",
             "Your correction: an <b>inline reveal / hide button</b> on the row, matching the inline-actions pattern from #3, gated by Touch ID. ⌘R does the same.")
         + '<p class="mockcap">An inline eye toggles reveal and hide. First reveal asks for Touch ID; the plaintext re-masks when the panel closes.</p>'
         + '<div style="display:flex;gap:18px;flex-wrap:wrap;justify-content:center">' + cred_masked + cred_revealed + '</div>'
         + cfg('The reveal/hide control is the same <code>.row-actions</code> slot as Paste and Delete, so it follows the inline-actions behaviour you chose in #3 — visible on the selected or hovered row.')
         + spec([
             'Credential rows are masked by default (metadata only). Add an <b>inline eye button</b> that toggles reveal / hide, plus the <b>⌘R</b> shortcut.',
             'First reveal runs <code>LAContext.evaluatePolicy</code> (Touch ID), gated by <code>requireTouchIDForCredentials</code>.',
             'Revealed plaintext shows until the panel closes, then re-masks; the eye flips to a filled &ldquo;hide&rdquo; state while revealed.',
             'Respect the per-item TTL countdown; never persist the revealed state.',
         ], '<code>Panel/HistoryRowView.swift</code> (masking renders today), <code>LocalAuthentication</code>.')
         + '</section>')

# ---- 9 LOCK ------------------------------------------------------------------
lock = '''
<div class="panel" style="width:420px">
  <div class="lock" style="width:auto;padding:44px 40px 38px">
    <div class="ring"><svg style="width:30px;height:30px"><use href="#i-lock"/></svg></div>
    <h2>CopyNest is locked</h2>
    <p>Touch ID to view your history</p>
    <div class="touchid"><svg style="width:30px;height:30px"><use href="#i-touchid"/></svg></div>
    <p style="font-size:12px;color:var(--label-3);margin-top:6px">or enter your Mac password</p>
    <div style="display:flex;gap:8px"><input class="tf" type="password" value="········" style="width:180px"><button class="btn">Unlock</button></div>
  </div>
</div>
'''
B.append('<section class="surface" id="s9">'
         + head('9', 'Locked panel', 'Planned', 'planned')
         + meta(
             "Gate the whole history behind the user when the Mac is idle or on a panic keypress. Nothing decrypts until they authenticate.",
             "The panel opens straight into this locked state instead of the list.",
             "On via <code>Security &rarr; Require Touch ID to open</code> and the auto-lock timer. Panic hotkey ⌃⌥⌘L locks immediately.")
         + '<p class="mockcap">Approved as designed.</p>' + lock
         + spec([
             'When <code>requireTouchIDOnOpen</code> is set, the panel opens locked: Touch ID with a password fallback; decrypt and render on success.',
             '<code>lockNow()</code> (panic ⌃⌥⌘L) must wipe in-memory plaintext and the FTS index, not just hide the panel.',
         ], 'new <code>LockView</code>, <code>LocalAuthentication</code>; pairs with the security model §6.4.')
         + '</section>')

# ---- 10 ONBOARDING -----------------------------------------------------------
def onb_step(art, badge, title, lede, foot, dots, n, lst=None):
    badge_html = f'<span class="badge {badge[0]}"><svg><use href="#i-{badge[1]}"/></svg></span>' if badge else ''
    list_html = ''
    if lst:
        items = ''.join(f'<li><svg class="icon"><use href="#i-check-circle"/></svg> {x}</li>' for x in lst)
        list_html = f'<ul class="onb-list">{items}</ul>'
    dot_html = ''.join('<i class="on"></i>' if i < dots else '<i></i>' for i in range(4))
    return (f'<div class="win" style="width:440px"><div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">CopyNest</div></div>'
            f'<div class="onb center" style="width:auto;height:auto">'
            f'<div class="onb-art" style="height:124px"><div class="onb-hero"><svg><use href="#i-{art}"/></svg>{badge_html}</div></div>'
            f'<div class="onb-main" style="padding:22px 36px"><h2>{title}</h2><p class="lede">{lede}</p>{list_html}</div>'
            f'<div class="onb-foot" style="padding:14px 36px 20px">{foot}'
            f'<span class="grow"></span><div class="progress"><div class="dots">{dot_html}</div><span class="step-count">Step {n} of 4</span></div></div>'
            f'</div></div>')

onb_welcome = onb_step('clipboard', None, 'Welcome to CopyNest',
                       'A private clipboard history for your Mac. Press ⌥⌘V anywhere to open it.',
                       '<button class="btn prom">Continue</button>', 1, 1,
                       lst=['Encrypted on disk with a key only your Mac holds',
                            'Credentials are masked or skipped automatically',
                            'Syncs end-to-end encrypted to iPhone and iPad'])
onb_paste_perm = onb_step('clipboard', ('ok', 'check-circle'), 'Allow CopyNest to read your clipboard',
                          'macOS shows a permission prompt. Choose <b>Always Allow</b> to continue. CopyNest only reads the clipboard when you copy something, and the OS enforces that.',
                          '<button class="btn prom">Show prompt →</button>', 2, 2)
onb_onekey = onb_step('keyboard', ('bolt', 'bolt'), 'Enable one-key paste<span class="rec">(recommended)</span>',
                      'Pick an item and CopyNest pastes it into the app you were just using, like Windows ⊞-V. This needs the <b>Accessibility</b> permission, because it sends a ⌘V keystroke. That keystroke is all it uses.',
                      '<button class="btn plain">Skip for now</button><span class="grow"></span><button class="btn prom">Open System…</button>', 3, 3)
onb_sync = onb_step('icloud-lock', None, 'Sync to iPhone, iPad, and other Macs',
                    'End-to-end encrypted through your iCloud account. The contents stay unreadable to CopyNest, to Apple, and to anyone but you. A sync passphrase is set next and never leaves your device unwrapped.',
                    '<button class="btn plain">Not now</button><span class="grow"></span><button class="btn prom">Set up Sync</button>', 4, 4)

# fix double grow for steps 3 & 4 (they already include a grow before the prom button)
onb_onekey = onb_onekey.replace('<button class="btn prom">Open System…</button><span class="grow"></span>', '<button class="btn prom">Open System…</button>')
onb_sync = onb_sync.replace('<button class="btn prom">Set up Sync</button><span class="grow"></span>', '<button class="btn prom">Set up Sync</button>')

onb_switch = variants(
    vbar('onb', 'Step', [
        ('welcome', '1 · Welcome', '<b>Step 1.</b> Set the promise: a private clipboard history, opened with ⌥⌘V, security stated up front.', True),
        ('pasteboard', '2 · Pasteboard', '<b>Step 2.</b> Earn the clipboard-read permission honestly. CopyNest only reads when you copy, enforced by the OS.', False),
        ('paste', '3 · One-key paste', '<b>Step 3.</b> Offer one-key paste (Accessibility) as an opt-in, and be precise about why it is needed.', False),
        ('sync', '4 · Sync', '<b>Step 4.</b> End-to-end encrypted sync across devices, with the passphrase set in a following step.', False),
    ])
    + pane('onb', 'welcome', onb_welcome)
    + pane('onb', 'pasteboard', onb_paste_perm)
    + pane('onb', 'paste', onb_onekey)
    + pane('onb', 'sync', onb_sync))
B.append('<section class="surface" id="s10">'
         + head('10', 'Onboarding', 'Shipped', 'shipped')
         + meta(
             "Earn trust and the two permissions in four short steps. State the security promise first, then ask for clipboard read, offer one-key paste, and offer sync.",
             "First launch only. A 440pt card.",
             "Not configurable. Your pick: the <b>centered</b> card layout (A). The four steps are approved as designed.")
         + '<p class="mockcap">Card layout A (centered). Flip through all four steps.</p>'
         + onb_switch
         + spec([
             'Use the <b>centered</b> card for all four steps: Welcome, Pasteboard permission (mandatory), One-key paste / Accessibility (recommended), iCloud sync (skippable).',
             'Step dots + counter; the primary action centered; the Accessibility and Sync steps keep a quiet &ldquo;Skip for now&rdquo; / &ldquo;Not now&rdquo; path.',
         ], '<code>Onboarding/OnboardingView.swift</code> (shipped; switch the hero block to centered).')
         + '</section>')

# ---- 11 SETTINGS -------------------------------------------------------------
def side(active):
    def item(key, icon_html, label):
        sel = ' aria-selected="true"' if key == active else ''
        return f'<div class="item"{sel}>{icon_html}<span class="lbl">{label}</span></div>'
    gen = '<span class="sicon gen"><svg><use href="#i-gear"/></svg></span>'
    vw = '<span class="sicon" style="background:linear-gradient(160deg,#7a78f0,#5e5ce6)"><svg><use href="#i-sliders"/></svg></span>'
    cap = '<span class="sicon cap"><svg><use href="#i-clipboard"/></svg></span>'
    sec = '<span class="sicon sec"><svg><use href="#i-lock"/></svg></span>'
    syn = '<span class="sicon sync"><svg><use href="#i-icloud"/></svg></span>'
    keys = '<span class="sicon keys"><svg><use href="#i-keyboard"/></svg></span>'
    return ('<nav class="s-side">'
            + item('general', gen, 'General') + item('view', vw, 'View')
            + item('capture', cap, 'Capture') + item('security', sec, 'Security')
            + item('sync', syn, 'Sync') + item('keyboard', keys, 'Keyboard') + '</nav>')


def swin(active, content):
    return ('<div class="win settings"><div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">Settings</div></div>'
            f'<div class="settings-body">{side(active)}<div class="s-content">{content}</div></div></div>')


set_general = swin('general', '''
  <h2>General</h2><div class="sub">Startup, paste behavior, and defaults.</div>
  <div class="group-label">Startup</div>
  <div class="group">
    <div class="frow dim"><div class="lab">Launch CopyNest at login</div><div class="spacer"></div><div class="switch on"></div></div>
    <div class="frow dim"><div class="lab">Show menu-bar icon</div><div class="spacer"></div><div class="switch on"></div></div>
    <div class="frow dim"><div class="lab">Start panel in search-focused mode</div><div class="spacer"></div><div class="switch on"></div></div>
  </div>
  <div class="group-foot">Not yet configurable. Wired up in a later build.</div>
  <div class="group-label">When I pick an item</div>
  <div class="group">
    <div class="frow"><div class="radio on"><i></i><span>Auto-paste into the active app</span></div></div>
    <div class="frow"><div class="radio"><i></i><span>Copy to clipboard, I’ll press ⌘V</span></div></div>
    <div class="frow"><svg class="icon-sm" style="color:var(--green)"><use href="#i-check-circle"/></svg><div class="lab">Auto-paste requires Accessibility. Status: Granted</div><div class="spacer"></div><button class="btn sm">Open System Settings…</button></div>
  </div>
  <div class="group-label">Default category</div>
  <div class="group"><div class="frow"><div class="lab">Default category for unrecognized copies</div><div class="spacer"></div><div class="popup">Text<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div></div>
''')

set_view = swin('view', '''
  <h2>View</h2><div class="sub">How the history panel looks and behaves. Changes apply live.</div>
  <div class="group">
    <div class="frow"><div class="lab">Preview pane<span class="hint">Off = single column with Space peek · On = master-detail</span></div><div class="spacer"></div><div class="seg"><button>Off</button><button aria-selected="true">On</button></div></div>
    <div class="frow"><div class="lab">Paste on select<span class="hint">Preview off only: a click pastes the row and closes the panel</span></div><div class="spacer"></div><div class="switch"></div></div>
    <div class="frow"><div class="lab">Row density</div><div class="spacer"></div><div class="seg"><button>Compact</button><button aria-selected="true">Comfortable</button><button>Rich</button></div></div>
    <div class="frow"><div class="lab">Type indicator</div><div class="spacer"></div><div class="seg"><button aria-selected="true">Icon chip</button><button>Color bar</button></div></div>
    <div class="frow"><div class="lab">Inline row actions<span class="hint">Show Paste · Pin · Delete on the selected row</span></div><div class="spacer"></div><div class="switch on"></div></div>
    <div class="frow"><div class="lab">Quick-strip mode<span class="hint">Open as a compact last-clips bar; ⌥⌘V again expands</span></div><div class="spacer"></div><div class="switch"></div></div>
  </div>
  <div class="group-foot">New tab. Collects every option marked configurable across this doc.</div>
''')

set_capture = swin('capture', '''
  <h2>Capture</h2><div class="sub">What CopyNest records, and what it skips.</div>
  <div class="group-label">History size</div>
  <div class="group"><div class="frow"><div class="lab">Maximum items</div><div class="spacer"></div><div class="slider" style="width:200px"><div class="track"><div class="fill" style="width:35%"></div><div class="knob" style="left:35%"></div></div></div></div></div>
  <div class="group-foot">500 items. Pinned items don’t count toward this limit.</div>
  <div class="group-label">Images</div>
  <div class="group"><div class="frow"><div class="lab">Maximum image size</div><div class="spacer"></div><div class="popup">10 MB<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div></div>
  <div class="group-foot">Larger images are skipped.</div>
  <div class="group-label">Screenshots</div>
  <div class="group">
    <div class="frow"><div class="lab">Auto-capture screenshots saved to disk</div><div class="spacer"></div><div class="switch on"></div></div>
    <div class="frow"><svg class="icon"><use href="#i-folder"/></svg><div class="lab">~/Desktop</div><div class="spacer"></div><button class="btn sm"><svg class="icon-sm"><use href="#i-minus-circle"/></svg></button></div>
    <div class="frow"><svg class="icon"><use href="#i-folder"/></svg><div class="lab">~/Downloads/Shots</div><div class="spacer"></div><button class="btn sm"><svg class="icon-sm"><use href="#i-minus-circle"/></svg></button></div>
    <div class="frow"><button class="btn"><svg class="icon-sm"><use href="#i-plus"/></svg> Add folder…</button></div>
  </div>
  <div class="group-foot">When on, a new image saved into a watched folder is relayed into history automatically, tagged with the app that made it. You grant each folder once through the system panel; CopyNest holds a security-scoped bookmark and stays inside the sandbox. It reads files already on disk, so it needs no Screen Recording permission. Clipboard screenshots (⌘⇧⌃4) are already captured by the normal path.</div>
  <div class="group-label">Never capture from these apps</div>
  <div class="group">
    <div class="frow"><svg class="icon" style="color:var(--orange)"><use href="#i-key"/></svg><div class="lab">1Password</div><div class="spacer"></div><button class="btn sm"><svg class="icon-sm"><use href="#i-minus-circle"/></svg></button></div>
    <div class="frow"><svg class="icon" style="color:var(--orange)"><use href="#i-key"/></svg><div class="lab">Bitwarden</div><div class="spacer"></div><button class="btn sm"><svg class="icon-sm"><use href="#i-minus-circle"/></svg></button></div>
    <div class="frow"><svg class="icon" style="color:var(--orange)"><use href="#i-key"/></svg><div class="lab">Apple Passwords</div><div class="spacer"></div><button class="btn sm"><svg class="icon-sm"><use href="#i-minus-circle"/></svg></button></div>
  </div>
''')

set_security = swin('security', '''
  <h2>Security</h2><div class="sub">Locking, masking, retention, and recovery.</div>
  <div class="group">
    <div class="frow"><div class="lab">Auto-lock after</div><div class="spacer"></div><div class="popup">5 minutes<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div>
    <div class="frow"><div class="lab">Require Touch ID to open the panel</div><div class="spacer"></div><div class="switch"></div></div>
    <div class="frow"><div class="lab">Require Touch ID to reveal credential rows</div><div class="spacer"></div><div class="switch on"></div></div>
    <div class="frow"><div class="lab">Mask history while screen recording is active</div><div class="spacer"></div><div class="switch on"></div></div>
  </div>
  <div class="group-label">Panic</div>
  <div class="group"><div class="frow"><div class="lab">Panic hotkey<span class="hint">Instantly wipes in-memory contents and re-locks</span></div><div class="spacer"></div><span class="kbd">⌃⌥⌘L</span><button class="btn sm">Change…</button></div></div>
  <div class="group-label">Per-category retention (TTL)</div>
  <div class="group">
    <div class="frow"><div class="lab">Text</div><div class="spacer"></div><div class="popup">7 days<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div>
    <div class="frow"><div class="lab">Links</div><div class="spacer"></div><div class="popup">30 days<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div>
    <div class="frow"><div class="lab">Images</div><div class="spacer"></div><div class="popup">24 hours<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div>
    <div class="frow"><div class="lab">Credentials<span class="hint">masked in list</span></div><div class="spacer"></div><div class="popup">60 sec<span class="chev"><svg class="icon-sm"><use href="#i-updown"/></svg></span></div></div>
  </div>
  <div class="btnrow">
    <button class="btn"><svg class="icon-sm"><use href="#i-key"/></svg> Rotate encryption key…</button>
    <button class="btn danger"><svg class="icon-sm"><use href="#i-trash"/></svg> Wipe all history…</button>
  </div>
''')

set_sync = swin('sync', '''
  <h2>iCloud Sync</h2><div class="sub">Zero-knowledge, end-to-end encrypted. Keys never leave your devices.</div>
  <div class="group"><div class="frow"><svg class="icon" style="color:var(--teal)"><use href="#i-icloud-lock"/></svg><div class="lab">Sync via iCloud (end-to-end encrypted)</div><div class="spacer"></div><div class="switch on"></div></div></div>
  <div class="group-label">Devices</div>
  <div class="group">
    <div class="frow"><svg class="icon"><use href="#i-laptop"/></svg><div class="lab">MacBook Pro 16″</div><div class="spacer"></div><span class="secondary">This Mac · primary</span></div>
    <div class="frow"><svg class="icon"><use href="#i-phone"/></svg><div class="lab">iPhone 17 Pro</div><div class="spacer"></div><span class="secondary">5 min ago</span></div>
    <div class="frow"><svg class="icon"><use href="#i-phone"/></svg><div class="lab">iPad Air M4</div><div class="spacer"></div><span class="secondary">yesterday</span></div>
    <div class="frow"><button class="btn"><svg class="icon-sm"><use href="#i-plus"/></svg> Add another device…</button></div>
  </div>
  <div class="group-label">Categories to sync</div>
  <div class="group">
    <div class="frow"><div class="lab">Text</div><div class="spacer"></div><div class="check on"><svg><use href="#i-check"/></svg></div></div>
    <div class="frow"><div class="lab">Links</div><div class="spacer"></div><div class="check on"><svg><use href="#i-check"/></svg></div></div>
    <div class="frow"><div class="lab">Images</div><div class="spacer"></div><div class="check on"><svg><use href="#i-check"/></svg></div></div>
    <div class="frow"><div class="lab">Credentials</div><div class="spacer"></div><div class="check"></div></div>
  </div>
  <div class="group-label">Passphrase</div>
  <div class="group"><div class="frow"><div class="lab">Sync passphrase</div><div class="spacer"></div><span class="dots-pw">•••••••••••</span><button class="btn sm">Change…</button></div></div>
  <div class="group-foot">Credentials stay opted out of sync by default. CloudSyncService is a no-op placeholder today.</div>
''')

set_keyboard = swin('keyboard', '''
  <h2>Keyboard</h2><div class="sub">Global shortcuts and the in-panel key reference.</div>
  <div class="group-label">Global shortcuts</div>
  <div class="group">
    <div class="frow"><div class="lab">Open history panel</div><div class="spacer"></div><span class="kbd">⌥⌘V</span><button class="btn sm">Record new…</button></div>
    <div class="frow"><div class="lab">Lock now (panic)</div><div class="spacer"></div><span class="kbd">⌃⌥⌘L</span><button class="btn sm">Record new…</button></div>
    <div class="frow"><div class="lab">Toggle plain-text mode</div><div class="spacer"></div><span class="kbd">⌥⌘T</span><button class="btn sm">Record new…</button></div>
    <div class="frow"><div class="lab">Paste with last transform</div><div class="spacer"></div><span class="kbd">⌥⌘↩</span><button class="btn sm">Record new…</button></div>
  </div>
  <div class="group-label">In the panel (reference)</div>
  <div class="group">
    <div class="frow"><div class="kref"><span class="kbd"><svg class="icon-sm"><use href="#i-return"/></svg></span></div><div class="lab">Paste selected item</div></div>
    <div class="frow"><div class="kref"><span class="kbd">⌥↩</span></div><div class="lab">Paste as plain text</div></div>
    <div class="frow"><div class="kref"><span class="kbd">Space</span></div><div class="lab">Show preview</div></div>
    <div class="frow"><div class="kref"><span class="kbd">⌘P</span></div><div class="lab">Pin / unpin</div></div>
    <div class="frow"><div class="kref"><span class="kbd">⌘R</span></div><div class="lab">Reveal credential</div></div>
    <div class="frow"><div class="kref"><span class="kbd">⌘1–9</span></div><div class="lab">Paste Nth item</div></div>
    <div class="frow"><div class="kref"><span class="kbd">⌥⌘↩</span></div><div class="lab">Paste with transform</div></div>
  </div>
  <div class="group-foot">Reference only today; rebinding and the system-wide hotkey are planned.</div>
''')

tab_switch = variants(
    vbar('tab', 'Section', [
        ('general', 'General', '<b>General.</b> Startup, paste behavior, and the default category for unrecognized copies.', True),
        ('view', 'View', '<b>View.</b> The new tab: preview pane, density, indicator, inline actions, and quick-strip mode.', False),
        ('capture', 'Capture', '<b>Capture.</b> History size, image limits, screenshot folders, and the never-capture app list.', False),
        ('security', 'Security', '<b>Security.</b> Auto-lock, Touch ID gates, masked recording, the panic hotkey, and per-category retention.', False),
        ('sync', 'Sync', '<b>Sync.</b> End-to-end encrypted iCloud sync, paired devices, per-category opt-in, and the passphrase.', False),
        ('keyboard', 'Keyboard', '<b>Keyboard.</b> Global shortcuts and the in-panel key reference.', False),
    ])
    + pane('tab', 'general', set_general) + pane('tab', 'view', set_view)
    + pane('tab', 'capture', set_capture) + pane('tab', 'security', set_security)
    + pane('tab', 'sync', set_sync) + pane('tab', 'keyboard', set_keyboard))
B.append('<section class="surface" id="s11">'
         + head('11', 'Settings', 'Shipped + extend', 'partial')
         + meta(
             "Every preference in one window, organized so the security-relevant choices are easy to find. Six sections including the new View tab.",
             "A standard app window opened with ⌘, ; 720pt with the sidebar.",
             "Your pick: <b>sidebar navigation</b> (B). The five existing tabs are approved as designed; the <b>View</b> tab is added between General and Capture.")
         + '<p class="mockcap">Sidebar nav. Browse all six sections.</p>'
         + tab_switch
         + spec([
             'Replace the <code>TabView</code> chrome with a <b>sidebar</b> (<code>NavigationSplitView</code>); reuse all five existing tab bodies as-is.',
             'Add the new <b>View</b> tab between General and Capture (the View-settings spec at the top of this doc).',
             'Each section is a <code>Form</code> with <code>.formStyle(.grouped)</code>, so the grouped-box look comes for free.',
             'Security stays the spec: credentials default to a 60-second TTL and stay opted out of sync.',
             '<b>Screenshot relay (Capture, shipped):</b> with <code>screenshotAutoCaptureEnabled</code> on, <code>ScreenshotWatcher</code> tails each user-granted folder over FSEvents and copies new image files into history, attributed to the saving app via its <code>kMDItemCFBundleIdentifier</code> xattr. Access is a security-scoped bookmark from <code>NSOpenPanel</code> — entitlements <code>files.user-selected.read-only</code> + <code>files.bookmarks.app-scope</code>, all sandboxed. It reads files, not the screen, so no Screen Recording permission.',
         ], '<code>Settings/SettingsView.swift</code> (swap nav + add View tab), <code>Models/Settings.swift</code> (new View fields), <code>Capture/ScreenshotWatcher.swift</code> + <code>Security/FolderAccess.swift</code> + <code>Settings/WatchedFoldersList.swift</code> (screenshot relay, shipped).')
         + '</section>')

# ---- 12 PASTE TRANSFORM ------------------------------------------------------
xform_before = '''<div class="xform-card"><div class="xh"><span class="tchip code"><svg><use href="#i-code"/></svg></span> Copied from Claude <span class="xbadge">raw</span></div><pre>def   parse( data ):
        return   data . strip( )</pre></div>'''
xform_after = '''<div class="xform-card"><div class="xh"><span class="tchip code"><svg><use href="#i-code"/></svg></span> Pasted <span class="xbadge ok">clean</span></div><pre>def parse(data):
    return data.strip()</pre></div>'''
xform_ba = ('<div class="xform-row">' + xform_before
            + '<div class="xarrow"><svg><use href="#i-sparkle"/></svg> transform</div>'
            + xform_after + '</div>')

xform_menu = '''<div class="menu" style="width:268px">
  <div class="mhead">Paste with transform</div>
  <div class="mi hi"><svg><use href="#i-sparkle"/></svg> Trim &amp; collapse whitespace <span class="k">⌥⌘↩</span></div>
  <div class="mi"><svg><use href="#i-code"/></svg> Claude console → original <span class="tag pin">auto</span></div>
  <div class="mi"><svg><use href="#i-doc"/></svg> Strip formatting (plain)</div>
  <div class="mi"><svg><use href="#i-sparkle"/></svg> Pretty-print JSON</div>
  <div class="sep"></div>
  <div class="mi"><svg><use href="#i-sliders"/></svg> Manage transforms…</div>
</div>'''

xform_inline = '''<div class="panel" style="width:340px"><div class="rows">
  <div class="row sel"><div class="tchip code"><svg><use href="#i-code"/></svg></div><div class="body"><div class="preview mono">def   parse( data ):</div><div class="meta">Claude<span class="dot"></span>just now</div></div>
    <div class="row-actions"><div class="ra-btn" title="Paste with transform" style="background:var(--accent);color:#fff;border-color:transparent"><svg class="icon-sm"><use href="#i-sparkle"/></svg></div><div class="ra-btn" title="Paste"><svg class="icon-sm"><use href="#i-return"/></svg></div></div>
  </div>
</div></div>'''

xform_manager = '''<div class="win" style="width:620px">
  <div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">Transforms</div></div>
  <div class="s-content" style="padding:20px 24px">
    <h2 style="font-size:17px;margin-bottom:4px">Transforms</h2>
    <div class="sub">Small scripts that clean a clip before it pastes. Each runs in a sandbox with no file, network, or system access.</div>
    <div class="group">
      <div class="frow"><span class="sicon" style="background:linear-gradient(160deg,#d07bff,#bf5af2)"><svg><use href="#i-sparkle"/></svg></span><div class="lab">Trim &amp; collapse whitespace<span class="hint">Manual · ⌥⌘↩</span></div><div class="spacer"></div><div class="switch on"></div></div>
      <div class="frow"><span class="sicon" style="background:linear-gradient(160deg,#3a9bff,#0a84ff)"><svg><use href="#i-code"/></svg></span><div class="lab">Claude console → original<span class="hint">Auto · when source app is Claude</span></div><div class="spacer"></div><div class="switch on"></div></div>
      <div class="frow"><span class="sicon" style="background:linear-gradient(160deg,#9a9aa0,#6e6e73)"><svg><use href="#i-doc"/></svg></span><div class="lab">Strip rich formatting<span class="hint">Manual</span></div><div class="spacer"></div><div class="switch"></div></div>
    </div>
    <div class="btnrow"><button class="btn"><svg class="icon-sm"><use href="#i-plus"/></svg> New transform…</button><button class="btn">Import…</button></div>
    <div class="group-label">Claude console → original · script</div>
    <div class="code-card"><span class="cm">// input: the clip's text · return: the text to paste</span>
<span class="kw">export default</span> (text) =&gt;
  text.replace(/[ \\t]+/g, <span class="str">" "</span>)
      .replace(/ *\\n */g, <span class="str">"\\n"</span>)
      .trim();</div>
    <div class="group-foot">Runs in JavaScriptCore, in-process. No entitlement and no shell. Skips credential items; the stored clip stays the original.</div>
  </div>
</div>'''

B.append('<section class="surface" id="s12">'
         + head('12', 'Paste transform', 'New · proposed', 'planned')
         + meta(
             "Run a small, safe script on a clip just before it pastes, to clean or reshape it. Copy code out of a web console and a transform can strip the spaces and tabs it injected, so it pastes exactly as it was written.",
             "A <b>Transform ▾</b> action in the preview pane, an inline wand on the row, and the <b>⌥⌘↩</b> hotkey. Scripts live in a Transforms list.",
             "Off until you add one. Each transform is enabled by hand and can auto-apply when the clip&rsquo;s source app matches — the Claude rule below.")
         + '<p class="mockcap">The headline case: code copied from the Claude console pastes back in its original shape.</p>'
         + xform_ba
         + '<div class="sublabel">How you trigger it · inline wand, preview action, or ⌥⌘↩</div>'
         + '<div style="display:flex;gap:18px;flex-wrap:wrap;justify-content:center;align-items:flex-start">' + xform_inline + xform_menu + '</div>'
         + cfg('<b>No new permission.</b> Transforms run in-process in JavaScriptCore (or as built-in Swift), with no file, network, or process access, so nothing leaves the sandbox. Shell and external scripts are deliberately unsupported: the App Sandbox blocks spawning them, and it would break the security model. History keeps the <b>original</b> — a transform only touches what gets pasted.')
         + '<div class="sublabel">Managing transforms</div>'
         + xform_manager
         + spec([
             '<b>Trigger points:</b> a <code>Transform ▾</code> button in the preview pane (#5), an inline wand on the selected row (#2), the <b>⌥⌘↩</b> hotkey, and a <code>Paste with transform</code> item in the row menu (#6).',
             '<b>Engine:</b> JavaScriptCore <code>JSContext</code> for user and shared scripts, plus built-in Swift transforms (trim whitespace, strip rich text, smart→straight quotes, JSON pretty/minify, base64, URL decode). Pure string in, string out.',
             '<b>Sandbox:</b> the context gets no <code>require</code>, filesystem, network, or <code>process</code>. A watchdog (~200&nbsp;ms) interrupts a runaway script. No entitlement needed; no shell-out (the sandbox forbids it).',
             '<span class="vtag">Option</span><b>Auto-apply by source app:</b> match on the captured <code>sourceBundleID</code> so a rule fires for clips from a given app. Plain ↩ still pastes the original unless a rule opts into &ldquo;apply on every paste&rdquo;.',
             '<b>Security:</b> transforms run on decrypted text at paste time only; the output never persists. Credential and concealed items are skipped by default. Imported scripts show their source and start disabled until you enable them.',
         ], 'new <code>Transform/TransformEngine.swift</code> (JSCore + built-ins) + <code>Transform/TransformStore.swift</code>, a Transforms manager in <code>Settings/</code>; reads the existing <code>sourceBundleID</code> from <code>CaptureCoordinator</code>, paste path in <code>Panel/HistoryPanelViewModel.swift</code>.')
         + '</section>')

# ---- 13 UPDATE NOTES ---------------------------------------------------------
upd_window = '''<div class="win" style="width:460px">
  <div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">CopyNest</div></div>
  <div class="updnote">
    <div class="upd-hero"><div class="onb-hero" style="width:58px;height:58px;border-radius:15px"><svg style="width:30px;height:30px"><use href="#i-sparkle"/></svg></div><div><h2>What&rsquo;s New</h2><div class="upd-ver">Version 0.3 · June 2026</div></div></div>
    <div class="upd-body">
      <div class="upd-sec">New features</div>
      <div class="upd-item feat"><span class="upd-ic"><svg><use href="#i-sparkle"/></svg></span><div><b>Paste transform</b><p>Clean a clip with a safe script before it pastes — strip console whitespace, pretty-print JSON, and more.</p></div></div>
      <div class="upd-item feat"><span class="upd-ic"><svg><use href="#i-return"/></svg></span><div><b>Paste on select</b><p>With the preview off, a click pastes the row and closes the panel.</p></div></div>
      <div class="upd-item feat"><span class="upd-ic"><svg><use href="#i-bolt"/></svg></span><div><b>Quick-strip mode</b><p>Open as a compact last-clips bar; ⌥⌘V again expands to the full panel.</p></div></div>
      <div class="upd-sec">Fixes &amp; improvements</div>
      <div class="upd-item fix"><span class="upd-ic"><svg><use href="#i-check"/></svg></span><div class="fixline">Screenshot relay no longer double-captures a fast burst.</div></div>
      <div class="upd-item fix"><span class="upd-ic"><svg><use href="#i-check"/></svg></span><div class="fixline">Lower idle CPU while polling the pasteboard.</div></div>
      <div class="upd-item fix"><span class="upd-ic"><svg><use href="#i-check"/></svg></span><div class="fixline">Credential rows re-mask the instant the panel closes.</div></div>
    </div>
    <div class="upd-foot"><label class="upd-check"><div class="check"></div> Never show update notes again</label><span class="grow"></span><button class="btn prom">Continue</button></div>
  </div>
</div>'''

upd_popover = '''<div class="menu" style="width:320px;padding:0;overflow:hidden">
  <div class="upd-hero" style="padding:16px 16px 12px"><div class="onb-hero" style="width:42px;height:42px;border-radius:11px"><svg style="width:22px;height:22px"><use href="#i-sparkle"/></svg></div><div><div style="font-weight:700;font-size:15px">What&rsquo;s New</div><div class="upd-ver">Version 0.3</div></div></div>
  <div class="upd-body" style="padding:0 16px;max-height:230px">
    <div class="upd-sec">New features</div>
    <div class="upd-item feat"><span class="upd-ic"><svg><use href="#i-sparkle"/></svg></span><div><b>Paste transform</b><p>A safe script cleans a clip before it pastes.</p></div></div>
    <div class="upd-item feat"><span class="upd-ic"><svg><use href="#i-return"/></svg></span><div><b>Paste on select</b><p>Click to paste when the preview is off.</p></div></div>
    <div class="upd-sec">Fixes</div>
    <div class="upd-item fix"><span class="upd-ic"><svg><use href="#i-check"/></svg></span><div class="fixline">Screenshot relay no longer double-captures.</div></div>
    <div class="upd-item fix"><span class="upd-ic"><svg><use href="#i-check"/></svg></span><div class="fixline">Lower idle CPU on the pasteboard poll.</div></div>
  </div>
  <div class="upd-foot" style="padding:12px 16px"><label class="upd-check"><div class="check"></div> Never show again</label><span class="grow"></span><button class="btn sm">Done</button></div>
</div>'''

upd_banner = '''<div class="panel" style="width:420px">
  ''' + search_header() + '''
  <div class="banner" style="background:rgba(94,92,230,.16);color:#c7c5ff;border-bottom:.5px solid rgba(94,92,230,.32)"><svg class="icon-sm" style="color:var(--indigo)"><use href="#i-sparkle"/></svg> Updated to 0.3 — 3 new features<span style="margin-left:auto;display:flex;gap:13px;align-items:center"><span style="text-decoration:underline;cursor:pointer">What&rsquo;s new</span><svg class="icon-sm" style="cursor:pointer;color:var(--label-2)"><use href="#i-x"/></svg></span></div>
  <div class="rows">
    <div class="row sel"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div></div>
    <div class="row"><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/virtualvfix/CopyNest/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div></div>
  </div>
</div>'''

upd_switch = variants(
    vbar('upd', 'Layout', [
        ('window', 'A · Window', '<b>A · Window.</b> A focused window after an update. Room for the feature highlights on top and the fixes below. The clearest read, and the default.', True),
        ('popover', 'B · Popover', '<b>B · Popover.</b> A compact card under the menu-bar icon. Lighter than a window; fits when you open What&rsquo;s New by hand.', False),
        ('banner', 'C · Panel banner', '<b>C · Panel banner.</b> A slim, dismissible bar in the history panel that links to the full notes. The least interrupting — it waits until you open the panel.', False),
    ])
    + pane('upd', 'window', upd_window)
    + pane('upd', 'popover', upd_popover)
    + pane('upd', 'banner', upd_banner))

upd_access = '''<div style="display:flex;gap:26px;flex-wrap:wrap;justify-content:center;align-items:center">
  <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span style="position:absolute;right:2px;top:3px;width:14px;height:14px;border-radius:50%;background:var(--indigo);border:1.5px solid #1a1a1e;display:grid;place-items:center"><svg style="width:9px;height:9px;color:#fff"><use href="#i-sparkle"/></svg></span></span><div class="mockcap" style="margin-top:5px">Badged icon</div></div>
  <div class="menu" style="width:250px">
    <div class="mi"><svg><use href="#i-search"/></svg> Open history… <span class="k">⌥⌘V</span></div>
    <div class="mi hi"><svg><use href="#i-sparkle"/></svg> What&rsquo;s New in 0.3…<span style="margin-left:auto;font-size:9.5px;font-weight:700;background:#fff;color:var(--indigo);border-radius:4px;padding:1px 5px">NEW</span></div>
    <div class="mi"><svg><use href="#i-info"/></svg> About CopyNest</div>
  </div>
</div>'''

B.append('<section class="surface" id="s13">'
         + head('13', 'Update notes', 'New · proposed', 'planned')
         + meta(
             "Tell the user what changed after an update. New features first, then fixes, so the headline lands before the housekeeping.",
             "Pops up once after an update. Always reachable later from the menu bar: a <b>What&rsquo;s New</b> item and a badge on the icon.",
             "A <b>Never show update notes again</b> checkbox stops the auto-popup. The menu item and the icon badge stay, so the notes are never lost.")
         + '<p class="mockcap">Three ways to show the same notes. New features sit above fixes in every one.</p>'
         + upd_switch
         + cfg('The checkbox only turns off the <b>auto-popup</b>. <b>What&rsquo;s New</b> stays in the menu and the icon keeps its badge until the latest notes are seen, so a user who opted out can still open them whenever.')
         + '<div class="sublabel">Always reachable · badged icon + menu item</div>'
         + upd_access
         + spec([
             '<b>Trigger:</b> on launch, compare a stored <code>lastSeenVersion</code> to the current <code>CFBundleShortVersionString</code>. If it advanced and the auto-popup is on, show the notes once, then store the new version.',
             '<b>Order:</b> New features section first, then Fixes &amp; improvements. Notes ship in the app bundle (a small JSON/markdown), so there is no fetch and <b>no new permission</b>. A remote changelog would reuse the existing <code>network.client</code> entitlement.',
             '<span class="vtag">Option</span><b>Never show update notes again:</b> a <code>showUpdateNotesOnLaunch: Bool</code> setting. Off only suppresses the auto-popup, nothing else.',
             '<b>Always reachable:</b> a <b>What&rsquo;s New…</b> menu item (#1) and a badge on the status icon, both clearing once the current notes are viewed.',
             '<b>Variants:</b> the window (A) is the default; the popover (B) is the manual-open form from the menu; the panel banner (C) is the quiet in-panel entry point.',
         ], 'new <code>Updates/WhatsNewView.swift</code> + <code>Updates/ReleaseNotes.swift</code> (bundled notes + version check), <code>Models/Settings.swift</code> (<code>showUpdateNotesOnLaunch</code>), menu item + icon badge in <code>MenuBar/MenuBarController.swift</code>.')
         + '</section>')

# ---- 14 ABOUT ----------------------------------------------------------------
about_window = '''<div class="win" style="width:380px">
  <div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title"></div></div>
  <div class="about">
    <div class="about-icon"><svg><use href="#i-clipboard"/></svg></div>
    <h2>CopyNest</h2>
    <div class="about-ver">Version 0.3 (build 42)</div>
    <p class="about-tag">A private clipboard history for your Mac.</p>
    <div class="about-acr"><b>C</b>opy <b>O</b>nce · <b>P</b>aste <b>Y</b>our <b>N</b>e<b>e</b>ds · <b>S</b>ecure and <b>T</b>rust</div>
    <div class="about-sec"><svg><use href="#i-lock"/></svg> Encrypted on device · the key lives in your Keychain · nothing leaves unencrypted</div>
    <div class="about-links">
      <button class="btn"><svg class="icon-sm"><use href="#i-arrow-ur"/></svg> Website</button>
      <button class="btn"><svg class="icon-sm"><use href="#i-code"/></svg> Source</button>
      <button class="btn"><svg class="icon-sm"><use href="#i-doc"/></svg> License</button>
    </div>
    <div class="about-links2">
      <button class="btn plain"><svg class="icon-sm"><use href="#i-sparkle"/></svg> What&rsquo;s New</button>
      <button class="btn plain"><svg class="icon-sm"><use href="#i-sync"/></svg> Check for Updates…</button>
      <button class="btn plain">Acknowledgements</button>
    </div>
    <div class="about-copy">© 2026 CopyNest · GNU GPL v3</div>
  </div>
</div>'''

ack_window = '''<div class="win" style="width:360px">
  <div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">Acknowledgements</div></div>
  <div class="s-content" style="padding:18px 20px">
    <h2 style="font-size:16px;margin-bottom:4px">Open-source components</h2>
    <div class="sub">CopyNest is GPL v3. These libraries ship inside it.</div>
    <div class="group">
      <div class="frow"><svg class="icon"><use href="#i-doc"/></svg><div class="lab">GRDB.swift<span class="hint">encrypted SQLite history store</span></div><div class="spacer"></div><span class="secondary">MIT</span></div>
      <div class="frow"><svg class="icon"><use href="#i-keyboard"/></svg><div class="lab">KeyboardShortcuts<span class="hint">global ⌥⌘V hotkey</span></div><div class="spacer"></div><span class="secondary">MIT</span></div>
    </div>
    <div class="group-foot">Full license texts are bundled in the app and linked from the source repository.</div>
  </div>
</div>'''

B.append('<section class="surface" id="s14">'
         + head('14', 'About', 'Planned', 'planned')
         + meta(
             "The app&rsquo;s identity card: what CopyNest is, the version you&rsquo;re on, who made it, and the license it ships under. The trust pitch in one place.",
             "Opens from the menu (<b>About CopyNest</b>) and the standard app menu. A modest fixed window.",
             "Nothing to set. Buttons link out to the site, source, and license, and into What&rsquo;s New (#13) and the update check.")
         + '<p class="mockcap">A standard macOS About panel, tuned to the security story. The name spells out the promise; the lock line states the model in one breath.</p>'
         + about_window
         + '<div class="sublabel">Acknowledgements sheet · GPL + bundled licenses</div>'
         + ack_window
         + spec([
             'A compact, centered About panel: app icon, name, <b>version + build</b> (from <code>CFBundleShortVersionString</code> / <code>CFBundleVersion</code>), tagline, the name acronym, a one-line security statement, and the copyright + license.',
             'Buttons: <b>Website</b>, <b>Source</b> (the GPL repo), <b>License</b> (the GPL v3 text), <b>What&rsquo;s New</b> (opens #13), <b>Check for Updates…</b>, and <b>Acknowledgements</b> (the third-party license sheet).',
             '<b>Acknowledgements</b> lists the SPM dependencies (GRDB, KeyboardShortcuts) with their licenses; full texts bundled for GPL compliance.',
             'Replaces the default <code>orderFrontStandardAboutPanel</code> with a custom SwiftUI window so the layout and security line match the rest of the app.',
         ], 'new <code>About/AboutView.swift</code> + <code>About/Acknowledgements.swift</code>; opened from <code>MenuBar/MenuBarController.swift</code> (the existing About item) and the app menu.')
         + '</section>')

# ---- 15 USER NOTIFICATIONS ---------------------------------------------------
ntf_surfaces = '''<div style="display:flex;gap:26px;flex-wrap:wrap;justify-content:center;align-items:flex-start">
  <div style="display:flex;gap:14px">
    <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span style="position:absolute;right:2px;top:3px;width:14px;height:14px;border-radius:50%;background:var(--orange);border:1.5px solid #1a1a1e;display:grid;place-items:center"><svg style="width:9px;height:9px;color:#1e1e22"><use href="#i-warn"/></svg></span></span><div class="mockcap" style="margin-top:5px">Advisory</div></div>
    <div style="text-align:center"><span style="display:inline-grid;place-items:center;position:relative;width:34px;height:34px;border-radius:8px;background:rgba(30,30,34,.6);border:.5px solid var(--sep)"><svg class="icon"><use href="#i-clipboard"/></svg><span style="position:absolute;right:2px;top:3px;width:14px;height:14px;border-radius:50%;background:var(--red);border:1.5px solid #1a1a1e;display:grid;place-items:center"><svg style="width:9px;height:9px;color:#fff"><use href="#i-warn"/></svg></span></span><div class="mockcap" style="margin-top:5px">Action needed</div></div>
  </div>
  <div class="menu" style="width:266px">
    <div class="mi"><svg><use href="#i-search"/></svg> Open history… <span class="k">⌥⌘V</span></div>
    <div class="sep"></div>
    <div class="mi"><svg style="color:var(--orange)"><use href="#i-warn"/></svg> 1 item not captured…<span style="margin-left:auto;font-size:9.5px;font-weight:700;background:var(--orange);color:#1e1e22;border-radius:4px;padding:1px 5px">NEW</span></div>
    <div class="mi"><svg style="color:var(--red)"><use href="#i-shield"/></svg> Action needed: folder access<span style="margin-left:auto;font-size:9.5px;font-weight:700;background:var(--red);color:#fff;border-radius:4px;padding:1px 6px">!</span></div>
  </div>
</div>'''

ntf_adv_pop = '''<div class="menu ntf-card" style="width:330px;padding:0">
  <div class="ntf-hero"><span class="ntf-ic warn"><svg><use href="#i-warn"/></svg></span><div><h3>Screenshot not saved</h3><div class="ntf-sub">Over the 10 MB capture limit</div></div></div>
  <div class="ntf-body"><div class="ntf-line">A <b>14.2 MB</b> image from <b>Shottr</b> was skipped to keep history light. Anything under the limit is captured as usual — raise it in <b>Settings ▸ Capture</b>.</div></div>
  <div class="ntf-foot"><label class="ntf-check"><div class="check"></div> Don&rsquo;t show this again</label><span class="grow"></span><button class="btn plain sm">Later</button><button class="btn prom sm">Got it</button></div>
</div>'''

ntf_adv_banner = '''<div class="panel" style="width:380px">
  ''' + search_header() + '''
  <div class="banner warn"><svg class="icon-sm"><use href="#i-warn"/></svg> Screenshot not saved — over the 10 MB cap<span style="margin-left:auto;display:flex;gap:13px;align-items:center"><span style="text-decoration:underline;cursor:pointer">Details</span><svg class="icon-sm" style="cursor:pointer;color:var(--label-2)"><use href="#i-x"/></svg></span></div>
  <div class="rows">
    <div class="row sel"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div></div>
    <div class="row"><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/virtualvfix/CopyNest/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div></div>
  </div>
</div>'''

ntf_perm_pop = '''<div class="menu ntf-card" style="width:330px;padding:0">
  <div class="ntf-hero"><span class="ntf-ic alert"><svg><use href="#i-folder"/></svg></span><div><h3>Folder access needed</h3><div class="ntf-sub">Screenshot relay paused</div></div></div>
  <div class="ntf-body"><div class="ntf-line">CopyNest can&rsquo;t read <b>~/Pictures/Screenshots</b>, so new screenshots there aren&rsquo;t captured. This happens when a folder moves or its permission resets.</div></div>
  <div class="ntf-foot"><button class="btn plain sm">Later</button><span class="grow"></span><div class="ntf-actions"><button class="btn sm">Stop watching</button><button class="btn prom sm">Grant Access…</button></div></div>
</div>'''

ntf_perm_banner = '''<div class="panel" style="width:380px">
  ''' + search_header() + '''
  <div class="banner" style="background:rgba(255,69,58,.16);color:#ff9a92;border-bottom:.5px solid rgba(255,69,58,.32)"><svg class="icon-sm" style="color:var(--red)"><use href="#i-folder"/></svg> Grant access to <b style="color:#ffd0cc">Screenshots</b> to resume capture<span style="margin-left:auto;display:flex;gap:12px;align-items:center"><span style="text-decoration:underline;cursor:pointer">Grant…</span><span style="cursor:pointer;color:var(--label-2)">Stop watching</span></span></div>
  <div class="rows">
    <div class="row sel"><div class="tchip text"><svg><use href="#i-text"/></svg></div><div class="body"><div class="preview">Hey team. Pushed the fix for the rate-limiter…</div><div class="meta">Slack<span class="dot"></span>2 min</div></div></div>
    <div class="row"><div class="tchip link"><svg><use href="#i-link"/></svg></div><div class="body"><div class="preview">github.com/virtualvfix/CopyNest/pull/42</div><div class="meta">Firefox<span class="dot"></span>4 min</div></div></div>
  </div>
</div>'''

B.append('<section class="surface" id="s15">'
         + head('15', 'User notifications', 'New · proposed', 'planned')
         + meta(
             "Tell the user when CopyNest skipped something or needs a decision, without ever showing clipboard contents. Two kinds: an <b>advisory</b> (something was skipped — you can mute it) and a <b>permission</b> notice (act, or a feature you turned on stays broken — never mutable).",
             "Four ways, by urgency: a badge on the menu-bar icon, a row in the menu, a banner in the history panel, and a popover card under the icon. The chosen forms are the <b>popover</b> and the <b>panel banner</b>.",
             "Advisory notices carry <b>Don&rsquo;t show this again</b>, which writes the notice&rsquo;s kind into a <code>suppressedNotices</code> set. Permission notices never can: hiding one would silently disable the feature.")
         + '<p class="mockcap">Where a notice surfaces — the amber advisory badge, the red action-needed badge, and the matching menu rows.</p>'
         + ntf_surfaces
         + '<div class="sublabel">Advisory · the 10 MB screenshot skip — popover + panel banner</div>'
         + '<div style="display:flex;gap:18px;flex-wrap:wrap;justify-content:center;align-items:flex-start">' + ntf_adv_pop + ntf_adv_banner + '</div>'
         + '<div class="sublabel">Permission · watched-folder access lost — popover + panel banner</div>'
         + '<div style="display:flex;gap:18px;flex-wrap:wrap;justify-content:center;align-items:flex-start">' + ntf_perm_pop + ntf_perm_banner + '</div>'
         + cfg('<b>The rule:</b> advisory notices are suppressible and auto-clear once read; permission notices are never suppressible and persist until resolved. Only advisory kinds may enter <code>suppressedNotices</code> — a permission kind is rejected, so a missing-access prompt can never be silenced into a broken feature. A notice carries metadata only (type, size, source app, folder name); it <b>never</b> shows clipboard content and the detection text is never logged.')
         + spec([
             '<b>Trigger — advisory:</b> the <code>CaptureCoordinator</code> skip for an image over <code>maxImageBytes</code> (10&nbsp;MB) already returns <code>.oversizedImage</code> through the <code>onSkip</code> hook; wire that hook to a <code>NoticeCenter</code> instead of dropping it. The <code>ScreenshotWatcher</code> size check posts the same notice.',
             '<b>Trigger — permission:</b> when <code>ScreenshotWatcher</code> can&rsquo;t resolve or start a watched folder&rsquo;s security-scoped bookmark (stale or denied), post a permission notice instead of swallowing the failure (today an empty <code>catch</code>).',
             '<b>Decision is pure:</b> a <code>NoticeDecision</code> answers &ldquo;present this kind given <code>suppressedNotices</code>?&rdquo; and sets the badge precedence (permission outranks advisory), mirroring <code>UpdateNotesDecision</code> so it unit-tests the same way.',
             '<span class="vtag">Option</span><b>Don&rsquo;t show this again:</b> writes the advisory kind into <code>AppSettings.suppressedNotices: Set&lt;NoticeKind&gt;</code> (the established field-addition pattern). A General-tab <b>Show all notifications again</b> reset clears it; permission kinds are guard-rejected from the set.',
             '<b>Actions — permission:</b> Grant Access… re-runs <code>FolderAccess.presentPicker()</code> and re-bookmarks the folder; Stop watching removes it from the watched list; Later defers, and it returns next launch. The card reuses <code>WhatsNewView</code> styling under the menu-bar popover; the banner reuses the masked-recording banner slot.',
         ], 'new <code>CopyNestCore/Notifications/{UserNotice,NoticeCenter,NoticeDecision}.swift</code> + <code>CopyNestUI/Notifications/UserNoticeView.swift</code> (popover) + a banner in <code>Panel/HistoryPanelView.swift</code>; <code>Models/Settings.swift</code> (<code>suppressedNotices</code>); the skip hook in <code>Capture/CaptureCoordinator.swift</code> + <code>Capture/ScreenshotWatcher.swift</code>; badge + rows in <code>MenuBar/MenuBarController.swift</code> + <code>MenuBarIconState.swift</code>; re-grant via <code>Security/FolderAccess.swift</code> + <code>Settings/WatchedFoldersList.swift</code>.')
         + '</section>')

logs_timeline = r'''
<svg xmlns="http://www.w3.org/2000/svg" style="display:none" aria-hidden="true"><symbol id="i-list" viewBox="0 0 24 24"><path d="M9 7h10M9 12h10M9 17h10" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/><circle cx="5" cy="7" r="1.1" fill="currentColor"/><circle cx="5" cy="12" r="1.1" fill="currentColor"/><circle cx="5" cy="17" r="1.1" fill="currentColor"/></symbol></svg>
<div class="win settings">
  <div class="win-bar"><div class="traffic"><i class="r"></i><i class="y"></i><i class="g"></i></div><div class="win-title">Settings</div></div>
  <div class="settings-body">
    <nav class="s-side">
      <div class="item"><span class="sicon gen"><svg><use href="#i-gear"/></svg></span><span class="lbl">General</span></div>
      <div class="item"><span class="sicon" style="background:linear-gradient(160deg,#7a78f0,#5e5ce6)"><svg><use href="#i-sliders"/></svg></span><span class="lbl">View</span></div>
      <div class="item"><span class="sicon cap"><svg><use href="#i-clipboard"/></svg></span><span class="lbl">Capture</span></div>
      <div class="item"><span class="sicon sec"><svg><use href="#i-lock"/></svg></span><span class="lbl">Security</span></div>
      <div class="item"><span class="sicon sync"><svg><use href="#i-icloud"/></svg></span><span class="lbl">Sync</span></div>
      <div class="item"><span class="sicon keys"><svg><use href="#i-keyboard"/></svg></span><span class="lbl">Keyboard</span></div>
      <div class="item" aria-selected="true"><span class="sicon logs"><svg><use href="#i-list"/></svg></span><span class="lbl">Logs</span></div>
    </nav>
    <div class="s-content logs">
      <div class="logs-head"><h2>Logs</h2><div class="sub">Notices, the action you took, and app events. Metadata only — clipboard contents never appear here.</div></div>
      <div class="logs-toolbar">
        <div class="field"><svg class="icon-sm"><use href="#i-search"/></svg><input placeholder="Search messages…" readonly></div>
        <div class="seg"><button aria-selected="true">All</button><button>Notices</button><button>App</button></div>
        <div class="seg"><button aria-selected="true">All</button><button>Info</button><button>Warn</button><button>Error</button></div>
      </div>
      <div class="loglist">
        <div class="lrow"><div class="when">2:42 PM</div><div class="lvl info">Info</div><div class="lbody"><div class="lmsg"><span class="lcat">capture</span>Copied 4 bytes from VS Code · text.</div></div></div>
        <div class="lrow"><div class="when">2:40 PM</div><div class="lvl info">Info</div><div class="lbody"><div class="lmsg"><span class="lcat">capture</span>Detected new screenshot image.png in ~/Desktop.</div></div></div>
        <div class="lrow"><div class="when">2:35 PM</div><div class="lvl debug">Debug</div><div class="lbody"><div class="lmsg"><span class="lcat">capture</span>Skipped copy from 1Password · concealed marker.</div></div></div>
        <div class="lrow"><div class="when">2:31 PM</div><div class="lvl info">Info</div><div class="lbody"><div class="lmsg"><span class="lcat">capture</span>Purged 12 expired clips on the panel-open cadence.</div></div></div>
        <div class="lrow"><div class="when">2:28 PM</div><div class="lvl info">Info</div><div class="lbody"><div class="lmsg"><span class="lcat">settings</span>Setting changed: history limit 200 to 500.</div></div></div>
        <div class="lrow notice"><div class="when">2:18 PM</div><div class="lvl warn">Warn</div><div class="lbody">
          <div class="ln-head"><span class="ln-ic alert"><svg><use href="#i-folder"/></svg></span><span class="ln-title">Folder access needed</span><span class="nstate active">Active</span></div>
          <div class="ln-msg">CopyNest can't read <b>~/Pictures/Screenshots</b>, so new screenshots there aren't captured.</div>
          <div class="lactions"><button class="btn sm prom">Grant Access…</button><button class="btn sm">Stop watching</button><button class="btn sm">Turn off folder watching</button></div>
        </div></div>
        <div class="lrow notice"><div class="when">1:47 PM</div><div class="lvl info">Info</div><div class="lbody">
          <div class="ln-head"><span class="ln-ic warn"><svg><use href="#i-warn"/></svg></span><span class="ln-title">Screenshots not saved</span><span class="cbadge">×3</span><span class="nstate snoozed">Snoozed</span></div>
          <div class="ln-msg">An image from <b>Shottr</b> was over the 10 MB capture limit and wasn't saved.</div>
          <div class="lactions"><button class="btn sm">Don't show again</button><button class="btn sm done"><svg><use href="#i-check"/></svg> Raised limit</button><button class="btn sm">Disable capture</button><span class="chose"><svg><use href="#i-check"/></svg> You raised the limit · 1:49 PM</span></div>
        </div></div>
        <div class="lrow"><div class="when">1:30 PM</div><div class="lvl warn">Warn</div><div class="lbody"><div class="lmsg"><span class="lcat">folder</span>Re-resolved a stale security-scoped bookmark for Downloads.</div></div></div>
        <div class="lrow notice"><div class="when">11:02 AM</div><div class="lvl warn">Warn</div><div class="lbody">
          <div class="ln-head"><span class="ln-ic alert"><svg><use href="#i-folder"/></svg></span><span class="ln-title">Folder access needed</span><span class="nstate resolved">Resolved</span></div>
          <div class="ln-msg">CopyNest couldn't read <b>~/Desktop</b>. You removed it from the watch list.</div>
          <div class="lactions"><button class="btn sm off">Grant Access…</button><button class="btn sm done"><svg><use href="#i-check"/></svg> Stopped watching</button><button class="btn sm off">Turn off folder watching</button><span class="chose"><svg><use href="#i-check"/></svg> You stopped watching · 11:03 AM</span></div>
        </div></div>
        <div class="lrow"><div class="when">10:58 AM</div><div class="lvl err">Error</div><div class="lbody"><div class="lmsg"><span class="lcat">store</span>Store write failed (disk full). One clip was dropped.</div></div></div>
        <div class="lrow notice"><div class="when">10:20 AM</div><div class="lvl err">Error</div><div class="lbody">
          <div class="ln-head"><span class="ln-ic alert"><svg><use href="#i-x"/></svg></span><span class="ln-title">Screenshot not captured</span><span class="nstate closed">Closed</span></div>
          <div class="ln-msg">CopyNest couldn't read the image data, so it wasn't saved.</div>
          <div class="lactions"><button class="btn sm">Disable capture</button><span class="chose"><svg><use href="#i-x"/></svg> Closed (✕) · 10:21 AM (returns if it happens again)</span></div>
        </div></div>
        <div class="lrow"><div class="when">9:30 AM</div><div class="lvl info">Info</div><div class="lbody"><div class="lmsg"><span class="lcat">crypto</span>Master key unwrapped via the Secure Enclave.</div></div></div>
        <div class="lrow"><div class="when">9:30 AM</div><div class="lvl info">Info</div><div class="lbody"><div class="lmsg"><span class="lcat">app</span>Launched v0.3.1 (build 412) · debug.</div></div></div>
        <div class="lrow"><div class="when">9:30 AM</div><div class="lvl debug">Debug</div><div class="lbody"><div class="lmsg"><span class="lcat">app</span>Debug flags: screen-capture opt-in off · pasteboard-privacy preview on · test store off.</div></div></div>
      </div>
      <div class="logs-foot">
        <span class="buildchip debug">DEBUG</span>
        <span class="retain">Keeping last 2,000 entries · 90 days · all levels</span>
        <span class="grow"></span>
        <button class="btn sm"><svg class="icon-sm"><use href="#i-save"/></svg> Export…</button>
        <button class="btn sm danger"><svg class="icon-sm"><use href="#i-trash"/></svg> Clear all…</button>
      </div>
    </div>
  </div>
</div>
'''

B.append('<section class="surface" id="s16">'
         + head('16', 'Logs', 'New · proposed', 'planned')
         + meta(
             "A metadata-only history of every notice that fired, the action you took on it, and selected app events. Logged notices stay interactive: the actions you already used are disabled and the chosen one is shown, so the log doubles as an inbox you can still act from. No clipboard content ever appears here.",
             "A new <b>Logs</b> section in Settings, last in the sidebar. Backed by a <code>LogStore</code> in the same database as history; reachable any time, and it needs no screen-capture exclusion because it holds no clipboard content.",
             "Filter by level (Info / Warning / Error) and by source (notice vs app), search the metadata message, and clean up with <b>Clear all</b> / <b>Export…</b>. Retention is set by build: debug keeps more and logs every level; release keeps less and floors at Info.")
         + '<p class="mockcap">The chosen layout: a unified newest-first timeline. App events are one line; a notice expands with its actions (the used ones disabled) and the action you took.</p>'
         + logs_timeline
         + cfg('<b>Interactive, but honest about state.</b> A logged notice keeps the same action buttons as the live notification; an action you already used is disabled with a check and the chosen action is spelled out, and actions that no longer apply are dimmed. A lifecycle pill reads Active / Snoozed / Closed / Resolved. Every row is metadata only (kind, action, level, category, folder/app name, byte cap), never clipboard content, and Export writes the same metadata-only snapshot.')
         + spec([
             '<b>Store (feature-16):</b> a <code>LogStore</code> over a new <code>app_log</code> GRDB table (additive migration), plaintext at rest because every entry is metadata only. Append-only writes, newest-first reads, ring-buffer retention capped by count + age.',
             '<b>Build-variable retention + level floor:</b> debug keeps ~2,000 entries / 90 days at all levels; release keeps ~500 / 30 days and floors the level at <code>.info</code>. The footer chip (<code>DEBUG</code>/<code>RELEASE</code>) and retention line reflect the active policy; the level filter can&rsquo;t drop below the floor.',
             '<b>Notice recording:</b> <code>NoticeCenter</code> emits a <code>LogEntry</code> on post and on each transition (snooze / dismiss / suppress / resolve / a dispatched action) through an injected <code>onLog</code> sink, so Core stays decoupled. The lifecycle pill (Active / Snoozed / Closed / Resolved) is derived from those transitions; disabling a used action reuses the feature-15 action-as-data model.',
             '<b>App actions:</b> a thin <code>AppLog</code> shim records captures/pastes (metadata only: source, type, byte size, filenames, never the payload), skips, expiries, security events, and <b>every settings change</b>. Startup logs the app name + version on each launch; in DEBUG it is suffixed <code>&middot; debug</code> and followed by a line listing the active debug flags. No <code>OSLogStore</code> read-back.',
             '<span class="vtag">Layout</span><b>Timeline (picked):</b> one newest-first feed, app events one line, notices expand inline. Grouped (notices + console) and console+detail are the runner-up options in <code>gallery.html</code>.',
         ], 'new <code>CopyNestCore/Logging/{LogEntry,LogStore,AppLog}.swift</code> + a <code>LogsTab</code> and <code>SettingsSection.logs</code> in <code>Settings/SettingsView.swift</code>; the <code>onLog</code> sink wired in <code>AppDelegate</code> from <code>NoticeCenter</code> (feature-15), reusing the action-as-data model from feature-15 / ui-18. Plans: <code>docs/plan/feature-16-notice-log-store.md</code>, <code>docs/plan/ui-19-settings-logs.md</code>.')
         + '</section>')

B.append('<p class="note" style="margin-top:8px">Per-surface Swift mapping lives in <code>docs/ui/ui-tech-spec.md</code>. Variant rationale and the full option set are in <code>docs/ui/gallery.html</code>.</p>')

# ============================================================ assemble
body = '<main class="stage">\n' + "\n".join(B) + "\n</main>"

html = (
    '<!doctype html>\n<html lang="en">\n<head>\n'
    '<meta charset="utf-8">\n'
    '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
    '<title>CopyNest — UX design doc</title>\n'
    f'<style data-inlined="styles.css">\n{shared_css}\n</style>\n'
    f'<style data-merged="page-local">\n{PAGE_LOCAL}\n</style>\n'
    '</head>\n<body>\n'
    f'{body}\n'
    f'<script data-inlined="app.js">\n{app_js}\n</script>\n'
    '</body>\n</html>\n'
)

out = base / "ux-design.html"
out.write_text(html, encoding="utf-8")
print(f"wrote {out.name}: {len(html)} bytes, {len(B)} blocks")
