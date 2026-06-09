# `ipfs_pinset.sh` – README  

## What is this script?  

A **bash** wrapper (plus a small Python helper) that gathers all pins from an active **IPFS Cluster**, fetches human‑readable descriptions, and emits two files:

| Output file | Purpose |
|-------------|---------|
| `pins_table.md` | Markdown table (suitable for READMEs, wikis, or static‑site generators). |
| `index.html`    | Fully‑styled HTML page with search/filtering for quick browsing. |

The script is meant to be run locally (or on a machine that can reach the IPFS Cluster) and produces a concise “pinned content” index.

---

## Quick start  

```bash
# Make it executable
chmod +x ipfs_pinset.sh

# Run – all defaults will be used (IPFS 127.0.0.1:8080 gateway, 5001 API)
./ipfs_pinset.sh
```

The script creates `pins_table.md` and `index.html` in the current directory.

---

## Expected output  

* **`pins_table.md`** – a markdown table with columns:

```
# | Pin Type | CID | Name | Category | Description / Title | Pinned |
```

  The “CID” column is clickable (`[cid]…]`) and contains a copy‑button.

* **`index.html`** – an interactive page that lets you:

  * search the table,
  * filter by type (IPFS, IPNS, Website, File, …),
  * copy any CID with the “Copy” button,
  * view the description in a readable format.

Both files are generated from a **single TSV** (`$TSV_TMP`) that holds:

```
CID<TAB>PIN_TYPE<TAB>IPNS_NAME<TAB>PIN_NAME<TAB>TIMESTAMP<tab>DESCRIPTION
```

---

## Required environment  

| Variable | Default value | Description |
|----------|---------------|-------------|
| `GATEWAY` | `http://127.0.0.1:8080` | IPFS HTTP gateway (used to fetch `/ipfs/<cid>` and `/index.html`). |
| `API`     | `http://127.0.0.1:5001` | IPFS HTTP API endpoint (directory listings, version query). |
| `TIMEOUT` | `15` | Seconds per `curl` request – increase if you have a slower network. |
| `OUT_DIR` | `.` | Output directory; defaults to the current folder. |

You can override any of them:

```bash
GATEWAY=http://my-gateway:8080 ./ipfs_pinset.sh
API=http://localhost:5001 TIMEOUT=30 OUT_DIR=/tmp/out ./ipfs_pinset.sh
```

---

## Dependencies  

* **`ipfs-cluster-ctl`** – command to list pins (`pin ls`).  
  Must be in `$PATH` and provide plain‑text output of the form `CID | name | PIN …`.

* **`curl`** – for network calls.

* **Python 3** – only used for small helper snippets (e.g., extracting titles, parsing TSV).  

No extra pip packages are required.

---

## Limitations & Gotchas  

1. **Single gateway/​API** – the script assumes one reliable gateway and API endpoint. If either is down or unreachable you’ll see warnings and the description for that pin will be “Unknown / unreachable”.  
2. **HTML parsing** – titles are extracted from `<title>` tags; if missing, a short text snippet or “Binary data” fallback may appear.  
3. **IPNS detection** – pins whose name starts with `/ipns/` or contains the word *ipns* (case‑insensitive) are treated as IPNS. Anything else is considered an IPFS pin.  
4. **Redirect handling** – if a pin redirects to another CID, it will be labelled “Redirect (old pin)”.  

---

## Customising the output  

The script writes everything into:

```
<OUT_DIR>/pins_table.md
<OUT_DIR>/index.html
```

You can rename or move them via environment variables (`IPFS_OUTD`) if you want a different folder.
