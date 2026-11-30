#!/usr/bin/env bash
set -euo pipefail

port="${PORT:-8000}"
# The bundle is the `mermaid` pin's store copy (see .tack/pins.toml), served straight out of the
# store: nothing is copied into the repo. Bump the pin's url by hand — it has no tag channel.
mermaid="${MERMAID_JS:?mermaid.min.js must be the pinned store copy — run nix run .#mdrender}"

if [ $# -gt 0 ]; then
  files=("$@")
else
  # Named repo docs only: globbing every tracked .md drags in per-feature USAGE.md files.
  files=(README.md DESIGN.md TEST_DESIGN.md)
fi

# .ank notes are working documents, not a preview.
docs=()
for f in "${files[@]}"; do
  case "$f" in
  .ank/* | */.ank/*) continue ;;
  esac
  [[ -f $f ]] || {
    echo "missing file: $f" >&2
    exit 1
  }
  docs+=("$f")
done
[[ ${#docs[@]} -gt 0 ]] || {
  echo "nothing to preview" >&2
  exit 1
}

echo "preview http://127.0.0.1:${port} (Ctrl-C to stop)"

# node:http rather than a static server: only the routes below answer, so there is no directory
# listing and nothing else in the repo is reachable. Every request re-renders, so an edit is live on
# reload, and fs.watchFile pushes that reload to pages that are open.
MDRENDER_PORT="$port" \
  MDRENDER_MERMAID="$mermaid" \
  MDRENDER_FILES="$(printf '%s\n' "${docs[@]}")" \
  node --input-type=module - <<'EOF'
import http from "node:http";
import fs from "node:fs";
import { execFileSync } from "node:child_process";

const HOST = "127.0.0.1";
const PORT = Number(process.env.MDRENDER_PORT || 8000);
const MERMAID_PATH = process.env.MDRENDER_MERMAID;
const ALLOWED_FILES = process.env.MDRENDER_FILES.split("\n").filter(Boolean);
const CMARK_ARGS = ["--unsafe", "-e", "table", "-e", "strikethrough", "-e", "autolink", "-e", "tasklist"];

const toHtmlRoute = (mdFile) => `/${mdFile.replace(/\.md$/, ".html")}`;

const escapeHtml = (str) =>
  str
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");

const send = (res, status, contentType, body) => {
  res.writeHead(status, { "Content-Type": `${contentType}; charset=utf-8` });
  res.end(body);
};

// Map both /<doc>.html and /<doc>.md to the allowlisted source file
const routes = new Map(
  ALLOWED_FILES.flatMap((file) => [
    [toHtmlRoute(file), file],
    [`/${file}`, file],
  ]),
);

const navHtml = ALLOWED_FILES.map(
  (file) => `<a href="${escapeHtml(toHtmlRoute(file))}">${escapeHtml(file)}</a>`,
).join(" · ");

const PAGE_STYLE = `
:root{color-scheme:light dark}
body{max-width:50rem;margin:2rem auto;padding:0 1rem;font:16px/1.6 system-ui,sans-serif}
nav{margin-bottom:1.5rem;padding-bottom:.5rem;border-bottom:1px solid #8884}
pre{overflow-x:auto;padding:.75rem;background:#8881}
div.mermaid{text-align:center}
table{border-collapse:collapse}
td,th{border:1px solid #8888;padding:.3rem .6rem}`;

const CLIENT_SCRIPT = `
document.querySelectorAll("pre > code.language-mermaid").forEach((code) => {
  const block = document.createElement("div");
  block.className = "mermaid";
  block.textContent = code.textContent;
  code.parentElement.replaceWith(block);
});
mermaid.initialize({
  startOnLoad: false,
  theme: matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "default"
});
mermaid.run();

const es = new EventSource("/events");
es.addEventListener("reload", () => location.reload());`;

// The root lists what this server serves — it is not a directory listing of the repo.
const indexPage = `<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>docs</title>
<style>${PAGE_STYLE}</style>
<main><ul>${ALLOWED_FILES.map(
  (file) => `<li><a href="${escapeHtml(toHtmlRoute(file))}">${escapeHtml(file)}</a></li>`,
).join("")}</ul></main>`;

const renderMarkdown = (mdFile) => {
  const html = execFileSync("cmark-gfm", [...CMARK_ARGS, mdFile], { encoding: "utf8" });
  // Relative .md links become .html ones: anchors kept, external schemes left alone.
  return html.replace(/href="([^":#]+)\.md(#[^"]*)?"/g, (_, target, hash = "") => `href="${target}.html${hash}`);
};

const renderPage = (mdFile) =>
  `<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(mdFile)}</title>
<style>${PAGE_STYLE}</style>
<nav>${navHtml}</nav>
<main>${renderMarkdown(mdFile)}</main>
<script src="/mermaid.min.js"></script>
<script>${CLIENT_SCRIPT}</script>`;

const createReloader = (files, intervalMs = 250, debounceMs = 75) => {
  const clients = new Set();
  let timer = null;

  const broadcast = () => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      for (const client of clients) client.write("event: reload\ndata: 1\n\n");
    }, debounceMs);
  };

  // fs.watchFile polls by stat, so it keeps working when an editor replaces the file by rename.
  for (const file of files) {
    fs.watchFile(file, { interval: intervalMs }, (curr, prev) => {
      if (curr.mtimeMs !== prev.mtimeMs || curr.size !== prev.size) broadcast();
    });
  }

  return (req, res) => {
    res.writeHead(200, {
      "Content-Type": "text/event-stream; charset=utf-8",
      "Cache-Control": "no-cache, no-transform",
      "Connection": "keep-alive",
    });
    res.write(": connected\n\n");
    clients.add(res);
    req.on("close", () => clients.delete(res));
  };
};

const handleEvents = createReloader(ALLOWED_FILES);

const server = http.createServer((req, res) => {
  // Raw path, no URL parsing: an unparseable request must not take the server down.
  const pathname = (req.url || "/").split("?")[0];

  if (pathname === "/events") return handleEvents(req, res);

  if (pathname === "/") return send(res, 200, "text/html", indexPage);

  if (pathname === "/mermaid.min.js") {
    res.writeHead(200, { "Content-Type": "application/javascript; charset=utf-8" });
    fs.createReadStream(MERMAID_PATH).pipe(res);
    return;
  }

  const mdFile = routes.get(pathname);
  if (!mdFile) return send(res, 404, "text/plain", "Not found\n");

  try {
    send(res, 200, "text/html", renderPage(mdFile));
  } catch (err) {
    send(res, 500, "text/plain", `Render failed: ${err.message}\n`);
  }
});

server.listen(PORT, HOST);
EOF
