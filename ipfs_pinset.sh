#!/usr/bin/env bash
# ipfs_pinset.sh
# Generates pins_table.md and index.html from your ipfs-cluster pins.
# Run: bash ipfs_pinset.sh
# Optional env overrides:
#   GATEWAY=http://127.0.0.1:8080   (IPFS gateway)
#   API=http://127.0.0.1:5001       (IPFS HTTP API)
#   TIMEOUT=15                      (seconds per request)
#   OUT_DIR=.                       (output directory)

GATEWAY="${GATEWAY:-http://127.0.0.1:8080}"
API="${API:-http://127.0.0.1:5001}"
TIMEOUT="${TIMEOUT:-15}"
OUT_DIR="${OUT_DIR:-.}"
TSV_TMP=$(mktemp /tmp/ipfs_pins_XXXXXX.tsv)
trap "rm -f $TSV_TMP" EXIT

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo " IPFS Cluster Pinset Exporter"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo " Gateway : $GATEWAY"
echo " API     : $API"
echo " Output  : $OUT_DIR"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# ── Connectivity checks ───────────────────────────────────────────────────────
echo -n "Checking gateway (port 8080)... "
if curl -sf --max-time 5 "${GATEWAY}" -o /dev/null 2>/dev/null; then
    echo "OK"
elif curl -sf --max-time 5 "http://127.0.0.1:8081" -o /dev/null 2>/dev/null; then
    echo "OK on 8081 — set GATEWAY=http://127.0.0.1:8081 for next run"
    GATEWAY="http://127.0.0.1:8081"
else
    echo "WARNING: gateway unreachable — descriptions will show as Unknown"
fi

echo -n "Checking API (port 5001, used for directory listing)... "
curl -sf --max-time 5 "${API}/api/v0/version" -o /dev/null && echo "OK" || echo "WARNING: API unreachable, directory listings may be limited"

# ── Parse all pins from cluster JSON into TSV (name/metadata/type from cluster) ──
# ipfs-cluster-ctl --enc json pin ls outputs one pretty-printed JSON object per pin,
# separated by newlines. We collect them all then parse in Python.

# ── Description fetcher ───────────────────────────────────────────────────────
get_description() {
    local cid="$1"

    # 1. Website: index.html via gateway
    html=$(curl -sf --max-time $TIMEOUT "${GATEWAY}/ipfs/${cid}/index.html" 2>/dev/null)
    if [[ -n "$html" ]]; then
        title=$(echo "$html" | python3 -c "
import sys, re
html = sys.stdin.read()
m = re.search(r'<title[^>]*>(.*?)</title>', html, re.IGNORECASE | re.DOTALL)
print(m.group(1).strip().replace('\n',' ') if m else '')
" 2>/dev/null)
        [[ -n "$title" ]] && echo "Website: $title" && return
        echo "Website (no <title>)" && return
    fi

    # 2. Directory listing via API — check for README
    ls_json=$(curl -sf --max-time $TIMEOUT "${API}/api/v0/ls?arg=/ipfs/${cid}" 2>/dev/null)
    if [[ -n "$ls_json" ]]; then
        readme_cid=$(echo "$ls_json" | python3 -c "
import sys,json
d=json.load(sys.stdin)
for obj in d.get('Objects',[]):
    for link in obj.get('Links',[]):
        if 'readme' in link['Name'].lower():
            print(link['Hash']); exit()
" 2>/dev/null)
        if [[ -n "$readme_cid" ]]; then
            snippet=$(curl -sf --max-time $TIMEOUT "${GATEWAY}/ipfs/${readme_cid}" 2>/dev/null \
                | head -c 200 | tr '\n' ' ')
            [[ -n "$snippet" ]] && echo "Directory (README): ${snippet:0:120}…" && return
        fi
        names=$(echo "$ls_json" | python3 -c "
import sys,json
d=json.load(sys.stdin)
names=[l['Name'] for obj in d.get('Objects',[]) for l in obj.get('Links',[])]
print(', '.join(names[:8]))
" 2>/dev/null)
        [[ -n "$names" ]] && echo "Directory: $names" && return
    fi

    # 3. Raw content via gateway — extract title if HTML, else show text snippet
    raw=$(curl -sf --max-time $TIMEOUT "${GATEWAY}/ipfs/${cid}" 2>/dev/null | head -c 512)
    if [[ -n "$raw" ]]; then
        # Check for HTML title even without index.html path
        title=$(echo "$raw" | python3 -c "
import sys, re
html = sys.stdin.read()
# Skip redirect pages
if 'Moved Permanently' in html:
    print('__REDIRECT__'); exit()
m = re.search(r'<title[^>]*>(.*?)</title>', html, re.IGNORECASE | re.DOTALL)
print(m.group(1).strip().replace('\n',' ') if m else '')
" 2>/dev/null)
        [[ "$title" == "__REDIRECT__" ]] && echo "Redirect (old pin)" && return
        [[ -n "$title" ]] && echo "Website: $title" && return

        # Check for Netscape bookmark file
        echo "$raw" | grep -q "NETSCAPE-Bookmark-file" && echo "File: Netscape Bookmarks HTML export" && return

        # Plain text snippet
        printable=$(printf '%s' "$raw" | tr -cd '[:print:][:space:]' | wc -c)
        total=$(printf '%s' "$raw" | wc -c)
        if (( total > 0 && printable * 100 / total > 70 )); then
            snippet=$(printf '%s' "$raw" | tr '\n' ' ' | cut -c1-150)
            echo "Text: ${snippet}…" && return
        fi
        echo "Binary data (~${total} bytes)" && return
    fi

    echo "Unknown / unreachable"
}

# ── Gather pins ───────────────────────────────────────────────────────────────
echo ""
echo "Fetching pin list from ipfs-cluster-ctl..."

PIN_META_TMP=$(mktemp /tmp/ipfs_pin_meta_XXXXXX.tsv)
trap "rm -f $TSV_TMP $PIN_META_TMP" EXIT

# Parse plain text output: "CID | name | PIN | ... | Added: date"
# Write parser to a temp file to avoid heredoc argument-passing issues
META_PY=$(mktemp /tmp/ipfs_meta_XXXXXX.py)
trap "rm -f $TSV_TMP $PIN_META_TMP $META_PY" EXIT

cat > "$META_PY" << 'METAEOF'
import sys, re

out_file = sys.argv[1]
with open(out_file, "w") as f:
    f.write("CID\tPIN_TYPE\tIPNS_NAME\tPIN_NAME\tTIMESTAMP\n")
    count = 0
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        # Format: CID | name | PIN | Repl. Factor: N | ... | Added: YYYY-MM-DD HH:MM:SS
        parts = [p.strip() for p in line.split(" | ")]
        if len(parts) < 3:
            continue
        # Must have a valid CID-looking first field
        cid = parts[0]
        if not cid or len(cid) < 10:
            continue
        name = parts[1] if len(parts) > 1 else ""

        # Extract date from "Added: YYYY-MM-DD" field
        timestamp = ""
        for part in parts:
            m = re.search(r"Added:\s*(\d{4}-\d{2}-\d{2})", part)
            if m:
                timestamp = m.group(1)
                break

        # Detect IPNS: name starts with /ipns/ or contains word ipns
        ipns_val = ""
        if name.startswith("/ipns/"):
            ipns_val = name
        elif re.search(r"\bipns\b", name, re.IGNORECASE):
            ipns_val = name

        pin_type = "IPNS" if ipns_val else "IPFS"
        f.write(f"{cid}\t{pin_type}\t{ipns_val}\t{name}\t{timestamp}\n")
        count += 1

print(f"Parsed {count} pins from plain text output", file=sys.stderr)
METAEOF

ipfs-cluster-ctl pin ls 2>/dev/null | python3 "$META_PY" "$PIN_META_TMP" 

# Read PIN_META_TMP with Python to avoid bash IFS/array column-mangling,
# then fetch descriptions and write final TSV
TOTAL_PINS=$(tail -n +2 "$PIN_META_TMP" | wc -l | tr -d ' ')
echo "Found $TOTAL_PINS pins. Fetching descriptions..."
echo ""

echo -e "CID\tPIN_TYPE\tIPNS_NAME\tPIN_NAME\tTIMESTAMP\tDESCRIPTION" > "$TSV_TMP"

i=0
while IFS=$'\t' read -r meta_cid meta_ptype meta_ipns meta_name meta_ts; do
    [[ "$meta_cid" == "CID" ]] && continue
    [[ -z "$meta_cid" ]] && continue
    ((i++))

    desc=$(get_description "$meta_cid")
    printf "[%2d/%d] %s  [%s] name=(%s) ts=(%s)\n" \
        "$i" "$TOTAL_PINS" "${meta_cid:0:16}…" "$meta_ptype" "$meta_name" "$meta_ts" >&2
    printf "%s\t%s\t%s\t%s\t%s\t%s\n" \
        "$meta_cid" "$meta_ptype" "$meta_ipns" "$meta_name" "$meta_ts" "$desc" >> "$TSV_TMP"
done < "$PIN_META_TMP" 

echo ""
echo "All pins fetched. Generating outputs..."

# ── Python: generate MD + HTML from TSV ──────────────────────────────────────
# Write the Python script to a temp file so bash doesn't interpolate
# anything inside it (backslashes, f-strings, ${} etc.)
PY_TMP=$(mktemp /tmp/ipfs_gen_XXXXXX.py)
trap "rm -f $TSV_TMP $PIN_META_TMP $PY_TMP" EXIT

cat > "$PY_TMP" << 'PYEOF'
import csv, re, os, html as htmllib
from datetime import datetime, timezone
from pathlib import Path

TSV  = os.environ["IPFS_TSV"]
OUTD = Path(os.environ["IPFS_OUTD"])
OUTD.mkdir(parents=True, exist_ok=True)
GW   = "https://ipfs.io/ipfs"
NOW  = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")

rows = []
with open(TSV, newline="", encoding="utf-8") as f:
    for row in csv.DictReader(f, delimiter="\t"):
        cid       = row["CID"].strip()
        pt        = row["PIN_TYPE"].strip()
        ipns      = row["IPNS_NAME"].strip()
        pin_name  = row.get("PIN_NAME", "").strip()
        timestamp = row.get("TIMESTAMP", "").strip()
        desc      = row["DESCRIPTION"].strip()

        # Normalize "Text: <html with title>" -> "Website: title"
        if desc.startswith("Text:") and "<title" in desc.lower():
            m = re.search(r'<title[^>]*>(.*?)</title>', desc, re.IGNORECASE)
            if m:
                desc = "Website: " + m.group(1).strip()

        # Decode HTML entities
        desc = htmllib.unescape(desc)

        # Category
        if   desc.startswith("Website:"):    cat = "\U0001f310"   # 🌐
        elif desc.startswith("File:"):       cat = "\U0001f4c4"   # 📄
        elif desc.startswith("Directory"):   cat = "\U0001f4c1"   # 📁
        elif desc.startswith("Text:"):       cat = "\U0001f4dd"   # 📝
        elif desc == "Redirect (old pin)":   cat = "\u21a9\ufe0f" # ↩️
        elif desc.startswith("Binary"):      cat = "\U0001f522"   # 🔢
        else:                                cat = "\u2753"        # ❓

        rows.append({"cid": cid, "pin_type": pt, "ipns_name": ipns,
                     "pin_name": pin_name, "timestamp": timestamp,
                     "description": desc, "cat": cat})

total    = len(rows)
ipfs_cnt = sum(1 for r in rows if r["pin_type"] == "IPFS")
ipns_cnt = total - ipfs_cnt
web_cnt  = sum(1 for r in rows if r["description"].startswith("Website:"))

# ── Markdown ──────────────────────────────────────────────────────────────────
def sc(cid):
    return "`" + cid[:10] + "\u2026" + cid[-6:] + "`"

# Inline copy button — works in GitHub/GitLab/any renderer that allows inline HTML.
# Falls back gracefully to plain text in renderers that strip HTML.
def copy_btn(cid):
    return (
        '<button onclick="navigator.clipboard.writeText(\'' + cid + '\').then(function(){'
        'var b=this;b.textContent=\'✓\';setTimeout(function(){b.textContent=\'Copy CID\'},1500)'
        '}.bind(this))" '
        'style="font-size:0.75em;padding:1px 6px;border:1px solid #555;border-radius:4px;'
        'background:transparent;cursor:pointer;white-space:nowrap" '
        'title="' + cid + '">Copy CID</button>'
    )

md = [
    "# IPFS Cluster Pinset",
    "_Generated: " + NOW + " \u00b7 " + str(total) + " pins (" + str(ipfs_cnt) + " IPFS / " + str(ipns_cnt) + " IPNS)_",
    "",
    "| # | Pin Type | CID | Name | Category | Description | Pinned |",
    "|---|----------|-----|------|----------|-------------|--------|",
]
for i, r in enumerate(rows, 1):
    cid       = r["cid"]
    cid_cell  = "[" + sc(cid) + "](" + GW + "/" + cid + ") " + copy_btn(cid)
    pt        = "**" + r["pin_type"] + "**"
    desc      = r["description"]
    ipns_note = " \u00b7 IPNS: `" + r["ipns_name"] + "`" if r["ipns_name"] else ""
    cat_label = desc.split(": ", 1)[0] if ": " in desc else desc
    title     = desc.split(": ", 1)[1] if ": " in desc else desc
    pname     = r["pin_name"] or "\u2014"
    raw_ts    = r["timestamp"] or ""
    ts        = raw_ts[:10] if raw_ts else "\u2014"
    md.append("| " + str(i) + " | " + pt + " | " + cid_cell + " | " + pname +
              " | " + r["cat"] + " " + cat_label + " | " + title + ipns_note + " | " + ts + " |")

md.append("")
md.append("<!-- Copy buttons require a renderer that permits inline HTML (GitHub, GitLab, etc.) -->")
md.append("<!-- In plain text viewers the button will appear as raw HTML — the full CID is in the title attribute -->")
(OUTD / "pins_table.md").write_text("\n".join(md), encoding="utf-8")
print("✓ pins_table.md")

# ── HTML ──────────────────────────────────────────────────────────────────────
def e(s):
    return htmllib.escape(str(s))

CAT_STYLE = {
    "\U0001f310": ("rgba(99,179,237,.12)",  "#63b3ed", "Website"),
    "\U0001f4c4": ("rgba(154,230,180,.12)", "#9ae6b4", "File"),
    "\U0001f4c1": ("rgba(196,181,253,.12)", "#c4b5fd", "Directory"),
    "\U0001f4dd": ("rgba(246,224,94,.12)",  "#f6e05e", "Text"),
    "\u21a9\ufe0f": ("rgba(252,129,74,.12)", "#fc814a", "Redirect"),
    "\U0001f522": ("rgba(160,174,192,.12)", "#a0aec0", "Binary"),
    "\u2753":     ("rgba(160,174,192,.12)", "#a0aec0", "Unknown"),
}

def row_html(i, r):
    cid      = r["cid"]
    short    = cid[:10] + "\u2026" + cid[-6:]
    desc     = r["description"]
    cat      = r["cat"]
    bg, color, label = CAT_STYLE.get(cat, CAT_STYLE["\u2753"])
    ipns_val = r["ipns_name"] or ""
    pin_name = r["pin_name"] or ""
    raw_ts = r["timestamp"] or ""
    ts = raw_ts[:10] if raw_ts else ""
    if ipns_val:
        ipns_cell = '<span style="color:var(--ipns)">' + e(ipns_val) + '</span>'
    elif pin_name:
        ipns_cell = e(pin_name)
    else:
        ipns_cell = '<span class="na">\u2014</span>'
    ts_cell = e(ts) if ts else '<span class="na">\u2014</span>'
    bc    = "badge-ipns" if r["pin_type"] == "IPNS" else "badge-ipfs"
    title = desc.split(": ", 1)[1] if ": " in desc else desc
    return (
        '    <tr data-cat="' + e(label.lower()) + '" data-type="' + e(r["pin_type"].lower()) + '">\n'
        '      <td class="num">' + str(i) + '</td>\n'
        '      <td class="cid-cell"><div>\n'
        '        <a href="' + e(GW) + '/' + e(cid) + '" target="_blank" title="' + e(cid) + '" class="cid-link">' + e(short) + '</a>\n'
        '        <button class="copy-btn" data-cid="' + e(cid) + '" title="Copy full CID" onclick="copyCID(this)">Copy</button>\n'
        '      </div></td>\n'
        '      <td><span class="badge ' + bc + '">' + e(r["pin_type"]) + '</span></td>\n'
        '      <td><span class="cat-badge" style="background:' + bg + ';color:' + color + '">' + cat + ' ' + label + '</span></td>\n'
        '      <td class="desc">' + e(title) + '</td>\n'
        '      <td class="ipns">' + ipns_cell + '</td>\n'
        '      <td class="ts">' + ts_cell + '</td>\n'
        '    </tr>'
    )

rows_html = "\n".join(row_html(i, r) for i, r in enumerate(rows, 1))

html = """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>IPFS Cluster Pinset</title>
  <style>
    *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
    :root {
      --bg:#0d1117; --surface:#161b22; --surface2:#21262d;
      --border:#30363d; --text:#c9d1d9; --muted:#8b949e;
      --link:#58a6ff; --accent:#7c3aed; --ipfs:#38bdf8; --ipns:#fb923c;
    }
    body { background:var(--bg); color:var(--text); font:14px/1.6 'Inter',system-ui,sans-serif; padding:2rem 1rem; }
    header { max-width:1300px; margin:0 auto 1.5rem; }
    h1 { font-size:1.6rem; font-weight:700; margin-bottom:.3rem; }
    .subtitle { color:var(--muted); font-size:.85rem; }
    .stats { display:flex; gap:.75rem; margin-top:1rem; flex-wrap:wrap; }
    .stat { background:var(--surface); border:1px solid var(--border); border-radius:8px; padding:.4rem .9rem; font-size:.85rem; color:var(--muted); }
    .stat b { color:var(--text); }
    .toolbar { max-width:1300px; margin:0 auto 1rem; display:flex; gap:.75rem; flex-wrap:wrap; align-items:center; }
    .toolbar input { flex:1; min-width:200px; padding:.5rem .9rem; background:var(--surface); border:1px solid var(--border); border-radius:8px; color:var(--text); font-size:.9rem; outline:none; }
    .toolbar input:focus { border-color:var(--accent); }
    .filter-btns { display:flex; gap:.4rem; flex-wrap:wrap; }
    .fbtn { padding:.35rem .75rem; border-radius:6px; border:1px solid var(--border); background:var(--surface2); color:var(--muted); font-size:.78rem; cursor:pointer; transition:all .15s; }
    .fbtn:hover, .fbtn.active { border-color:var(--accent); color:#e2e8f0; background:rgba(124,58,237,.15); }
    .wrap { max-width:1300px; margin:0 auto; overflow-x:auto; border-radius:10px; border:1px solid var(--border); }
    table { width:100%; border-collapse:collapse; }
    thead th { background:var(--surface); padding:.6rem 1rem; text-align:left; font-size:.75rem; text-transform:uppercase; letter-spacing:.06em; color:var(--muted); border-bottom:1px solid var(--border); position:sticky; top:0; white-space:nowrap; }
    tbody tr { border-bottom:1px solid var(--border); transition:background .1s; }
    tbody tr:last-child { border-bottom:none; }
    tbody tr:hover { background:var(--surface); }
    td { padding:.55rem 1rem; vertical-align:middle; }
    td.num { color:var(--muted); width:3rem; text-align:right; font-size:.8rem; }
    td.cid-cell { white-space:nowrap; }
    td.cid-cell > div { display:flex; align-items:center; gap:.5rem; }
    a.cid-link { color:var(--link); text-decoration:none; font-family:'Fira Code','Cascadia Code',monospace; font-size:.82rem; }
    a.cid-link:hover { text-decoration:underline; }
    .copy-btn { padding:.15rem .5rem; border-radius:5px; border:1px solid var(--border); background:var(--surface2); color:var(--muted); font-size:.72rem; cursor:pointer; transition:all .2s; white-space:nowrap; flex-shrink:0; }
    .copy-btn:hover { border-color:var(--accent); color:#e2e8f0; background:rgba(124,58,237,.15); }
    .copy-btn.copied { border-color:#4ade80 !important; color:#4ade80 !important; background:rgba(74,222,128,.1) !important; }
    .badge { display:inline-block; padding:.15rem .5rem; border-radius:5px; font-size:.72rem; font-weight:700; letter-spacing:.05em; text-transform:uppercase; }
    .badge-ipfs { background:rgba(56,189,248,.12); color:var(--ipfs); border:1px solid rgba(56,189,248,.3); }
    .badge-ipns { background:rgba(251,146,60,.12); color:var(--ipns); border:1px solid rgba(251,146,60,.3); }
    .cat-badge { display:inline-block; padding:.12rem .5rem; border-radius:5px; font-size:.75rem; font-weight:500; white-space:nowrap; }
    td.desc { max-width:340px; color:#adbac7; font-size:.88rem; }
    td.ipns { font-family:monospace; font-size:.78rem; color:var(--muted); }
    td.ts { font-size:.78rem; color:var(--muted); white-space:nowrap; }
    .na { color:var(--border); }
    #no-results { display:none; text-align:center; padding:2rem; color:var(--muted); }
    footer { max-width:1300px; margin:1.5rem auto 0; color:var(--muted); font-size:.78rem; text-align:center; }
    footer a { color:var(--link); }
  </style>
</head>
<body>
<header>
  <h1>&#x2B21; IPFS Cluster Pinset</h1>
  <p class="subtitle">Generated """ + NOW + """</p>
  <div class="stats">
    <div class="stat">Total <b>""" + str(total) + """</b></div>
    <div class="stat" style="color:var(--ipfs)">IPFS <b>""" + str(ipfs_cnt) + """</b></div>
    <div class="stat" style="color:var(--ipns)">IPNS <b>""" + str(ipns_cnt) + """</b></div>
    <div class="stat" style="color:#63b3ed">Websites <b>""" + str(web_cnt) + """</b></div>
  </div>
</header>
<div class="toolbar">
  <input type="text" id="search" placeholder="Search CID, title, type\u2026" oninput="applyFilters()">
  <div class="filter-btns">
    <button class="fbtn active" onclick="setFilter('all',this)">All</button>
    <button class="fbtn" onclick="setFilter('website',this)">\U0001f310 Websites</button>
    <button class="fbtn" onclick="setFilter('file',this)">\U0001f4c4 Files</button>
    <button class="fbtn" onclick="setFilter('directory',this)">\U0001f4c1 Dirs</button>
    <button class="fbtn" onclick="setFilter('text',this)">\U0001f4dd Text</button>
    <button class="fbtn" onclick="setFilter('redirect',this)">\u21a9\ufe0f Redirects</button>
    <button class="fbtn" onclick="setFilter('ipns',this)">IPNS only</button>
  </div>
</div>
<div class="wrap">
  <table id="pinTable">
    <thead>
      <tr>
        <th style="text-align:right">#</th>
        <th>CID</th>
        <th>Pin Type</th>
        <th>Category</th>
        <th>Description / Title</th>
        <th>Name / IPNS Key</th>
        <th>Pinned</th>
      </tr>
    </thead>
    <tbody>
""" + rows_html + """
    </tbody>
  </table>
  <div id="no-results">No pins match your filter.</div>
</div>
<footer>
  Pinned via <a href="https://ipfscluster.io" target="_blank">IPFS Cluster</a> &middot;
  Gateway: <a href="https://ipfs.io" target="_blank">ipfs.io</a>
</footer>
<script>
function copyCID(btn) {
  var cid = btn.dataset.cid;
  navigator.clipboard.writeText(cid).then(function() {
    btn.textContent = '\u2713 Copied';
    btn.classList.add('copied');
    setTimeout(function() { btn.textContent = 'Copy'; btn.classList.remove('copied'); }, 2000);
  }).catch(function() {
    var ta = document.createElement('textarea');
    ta.value = cid; ta.style.position = 'fixed'; ta.style.opacity = '0';
    document.body.appendChild(ta); ta.select();
    document.execCommand('copy');
    document.body.removeChild(ta);
    btn.textContent = '\u2713 Copied';
    btn.classList.add('copied');
    setTimeout(function() { btn.textContent = 'Copy'; btn.classList.remove('copied'); }, 2000);
  });
}
var activeFilter = 'all';
function setFilter(f, btn) {
  activeFilter = f;
  document.querySelectorAll('.fbtn').forEach(function(b) { b.classList.remove('active'); });
  btn.classList.add('active');
  applyFilters();
}
function applyFilters() {
  var q = document.getElementById('search').value.toLowerCase();
  var visible = 0;
  document.querySelectorAll('#pinTable tbody tr').forEach(function(row) {
    var text = row.textContent.toLowerCase();
    var cat  = row.dataset.cat  || '';
    var type = row.dataset.type || '';
    var matchQ = !q || text.includes(q);
    var matchF = true;
    if (activeFilter === 'ipns')     matchF = type === 'ipns';
    else if (activeFilter !== 'all') matchF = cat === activeFilter;
    row.style.display = (matchQ && matchF) ? '' : 'none';
    if (matchQ && matchF) visible++;
  });
  document.getElementById('no-results').style.display = visible === 0 ? 'block' : 'none';
}
</script>
</body>
</html>"""

(OUTD / "index.html").write_text(html, encoding="utf-8")
print("✓ index.html")
print("\nDone! " + str(total) + " pins -> " + str(OUTD) + "/pins_table.md + " + str(OUTD) + "/index.html")
PYEOF

IPFS_TSV="$TSV_TMP" IPFS_OUTD="$OUT_DIR" python3 "$PY_TMP"
