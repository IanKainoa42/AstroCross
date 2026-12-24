#!/usr/bin/env bash
set -euo pipefail
id="$1" out="$2" w="$3" h="$4"
DIR="$(cd "$(dirname "$0")" && pwd)"
CHROME="${CHROME:-/usr/local/bin/google-chrome}"
HTML="$DIR/render-mockups.html"
tmp="$DIR/.shot-${id}.html"
PAGE_ID="$id" HTML_SRC="$HTML" TMP_HTML="$tmp" python3 <<'PY'
import os, re
from pathlib import Path
page_id = os.environ["PAGE_ID"]
src = Path(os.environ["HTML_SRC"]).read_text()
m = re.search(r"<style>(.*?)</style>", src, re.S)
style = m.group(1) if m else ""
pat = rf'<div class="page" id="{re.escape(page_id)}">.*?</div>\s*(?=<div class="page"|</body>)'
m2 = re.search(pat, src, re.S)
if not m2:
    raise SystemExit(f"page {page_id!r} not found")
body = m2.group(0)
html = f"""<!DOCTYPE html><html><head><meta charset="utf-8"/><style>
body {{ background: #04060f; margin: 0; padding: 12px; }}
.page {{ margin: 0 !important; }}
{style}
</style></head><body>{body}</body></html>"""
Path(os.environ["TMP_HTML"]).write_text(html)
PY
"$CHROME" --headless=new --disable-gpu --no-sandbox --disable-dev-shm-usage \
  --hide-scrollbars --virtual-time-budget=5000 \
  --window-size="${w},${h}" \
  --screenshot="$DIR/$out" \
  "file://$tmp"
rm -f "$tmp"
echo "wrote $out"