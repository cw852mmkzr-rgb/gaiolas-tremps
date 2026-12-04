/* Service worker — Gestão Gaiolas NFC
   Só faz cache dos arquivos ESTÁTICOS do próprio site.
   NUNCA faz cache das chamadas ao Supabase (nem de nada fora deste domínio). */
const VERSAO = 'gaiolas-v6';
const ESTATICOS = [
  './', 'index.html', 'admin.html', 'folha.html', 'pcp.html', 'gerencia.html', 'telao.html', 'historico.html', 'perdas.html', 'relatorios.html', 'shared.js', 'shared.css', 'celular.js', 'manifest.json',
  'icones/icone.svg', 'icones/icone-192.png', 'icones/icone-512.png',
];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(VERSAO).then((c) => c.addAll(ESTATICOS)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((ks) => Promise.all(ks.filter((k) => k !== VERSAO).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;       // Supabase, CDNs: direto na rede
  // Rede primeiro (sempre a versão nova); cache só se estiver sem internet.
  e.respondWith(
    fetch(req)
      .then((r) => {
        if (r.ok && r.type === 'basic') {
          const copia = r.clone();
          caches.open(VERSAO).then((c) => c.put(req, copia));
        }
        return r;
      })
      .catch(() => caches.match(req, { ignoreSearch: true }).then((r) => r || caches.match('index.html')))
  );
});
