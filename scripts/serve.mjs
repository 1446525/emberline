// Tiny static file server shared by the dev server and preview server.
import http from 'node:http';
import { readFile, stat } from 'node:fs/promises';
import path from 'node:path';

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.wasm': 'application/wasm',
  '.map': 'application/json',
  '.txt': 'text/plain; charset=utf-8',
};

export function startStaticServer(rootDir, port = 3001, host = '0.0.0.0') {
  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://localhost');
      let rel = decodeURIComponent(url.pathname);
      if (rel === '/') rel = '/index.html';
      const filePath = path.normalize(path.join(rootDir, rel));
      if (!filePath.startsWith(rootDir)) {
        res.writeHead(403); res.end('Forbidden'); return;
      }
      let data;
      try {
        const st = await stat(filePath);
        if (st.isDirectory()) {
          data = await readFile(path.join(filePath, 'index.html'));
          rel = '/index.html';
        } else {
          data = await readFile(filePath);
        }
      } catch {
        // Single-page game: fall back to index.html for unknown non-file routes.
        if (!path.extname(rel)) {
          data = await readFile(path.join(rootDir, 'index.html'));
          rel = '/index.html';
        } else {
          res.writeHead(404); res.end('Not found'); return;
        }
      }
      const ext = path.extname(rel).toLowerCase();
      res.writeHead(200, {
        'Content-Type': MIME[ext] || 'application/octet-stream',
        'Cache-Control': 'no-store, no-cache, must-revalidate',
        'Access-Control-Allow-Origin': '*',
      });
      res.end(data);
    } catch (err) {
      res.writeHead(500); res.end('Server error: ' + String(err));
    }
  });
  return new Promise((resolve, reject) => {
    server.on('error', reject);
    server.listen(port, host, () => {
      console.log(`[serve] http://${host}:${port} -> ${rootDir}`);
      resolve(server);
    });
  });
}
