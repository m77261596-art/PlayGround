#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
STATIC_DIR="${STATIC_DIR:-$PROJECT_DIR/dist}"
METADATA_DIR="${OPENCODE_WEB_DIR:-/home/runner/work/_temp/omgithub-web}"

run() {
  printf '+ '
  printf '%q ' "$@"
  printf '\n'
  /usr/bin/time -p "$@"
}

[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { echo "Invalid PORT: $PORT" >&2; exit 1; }
case "$STATIC_DIR" in
  "$PROJECT_DIR"/*) ;;
  *) echo "STATIC_DIR must be inside PROJECT_DIR: $STATIC_DIR" >&2; exit 1 ;;
esac

if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ ! -d "$PROJECT_DIR/node_modules" ]]; then
    if [[ -f "$PROJECT_DIR/package-lock.json" ]]; then
      run npm ci --no-audit --no-fund
    else
      run npm install --no-audit --no-fund
    fi
  fi
  if run node -e 'const p=require(process.argv[1]); process.exit(p.scripts?.build ? 0 : 1)' "$PROJECT_DIR/package.json"; then
    run npm run build
  fi
fi

if [[ ! -f "$STATIC_DIR/index.html" ]]; then
  if [[ -f "$PROJECT_DIR/index.html" ]]; then
    run node --input-type=module - "$PROJECT_DIR" "$STATIC_DIR" <<'NODE'
import { cp, mkdir } from 'node:fs/promises'
const [source, output] = process.argv.slice(2)
await mkdir(output, { recursive: true })
for (const entry of await (await import('node:fs/promises')).readdir(source, { withFileTypes: true })) {
  if (['.git', '.agents', '.omgithub', 'node_modules', 'dist', 'build', 'out'].includes(entry.name)) continue
  await cp(`${source}/${entry.name}`, `${output}/${entry.name}`, { recursive: true, force: true })
}
NODE
  else
    echo "No static build found at $STATIC_DIR and no project index.html or package build is available." >&2
    exit 1
  fi
fi

run node - "$PROJECT_DIR" "$STATIC_DIR" "$METADATA_DIR" <<'NODE'
import { mkdir, writeFile } from 'node:fs/promises'
import { resolve } from 'node:path'
const [project, directory, metadataDir] = process.argv.slice(2)
const root = resolve(project)
const output = resolve(directory)
if (!output.startsWith(`${root}/`)) throw new Error(`Build output must be inside ${root}`)
await mkdir(metadataDir, { recursive: true })
await writeFile(`${metadataDir}/deployment-output.json`, JSON.stringify({ project: root, directory: output }))
NODE

run node --input-type=module - "$STATIC_DIR" "$PORT" <<'NODE'
import { createServer } from 'node:http'
import { readFile, stat } from 'node:fs/promises'
import { extname, resolve, sep } from 'node:path'
const root = resolve(process.argv[2])
const port = Number(process.argv[3])
const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.glb': 'model/gltf-binary', '.woff2': 'font/woff2' }
const server = createServer(async (req, res) => {
  try {
    const pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname)
    let file = resolve(root, `.${pathname}`)
    if (file !== root && !file.startsWith(`${root}${sep}`)) { res.writeHead(403).end('Forbidden'); return }
    try { if ((await stat(file)).isDirectory()) file = resolve(file, 'index.html') } catch {}
    const content = await readFile(file)
    res.writeHead(200, { 'Content-Type': types[extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-cache' })
    res.end(req.method === 'HEAD' ? undefined : content)
  } catch {
    res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' }).end('Not found')
  }
})
server.listen(port, '0.0.0.0', () => console.log(`Serving ${root} on http://0.0.0.0:${port}`))
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => server.close(() => process.exit(0)))
NODE
