/* Service worker — Gestão Gaiolas NFC
   Só faz cache dos arquivos ESTÁTICOS do próprio site.
   NUNCA faz cache das chamadas ao Supabase (nem de nada fora deste domínio). */
const VERSAO = 'gaiolas-v26';
const ESTATICOS = [
  './', 'index.html', 'admin.html', 'folha.html', 'pcp.html', 'gerencia.html', 'telao.html', 'historico.html', 'perdas.html', 'relatorios.html', 'shared.js', 'shared.css', 'celular.js', 'manifest.json',
  'icones/icone.svg', 'icones/icone-192.png', 'icones/icone-512.png', 'icones/icone-maskable-512.png', 'icones/logo-tremps.svg',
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
  // cache:'no-cache' = sempre confere com o servidor (o GitHub Pages manda guardar 10 min,
  // e aí o celular ficava até 10 min com a versão velha depois de publicar).
  e.respondWith(
    fetch(req.url, { cache: 'no-cache', credentials: 'same-origin' })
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

// ---------------------------------------------------------------------
// Alarmes entre setores (notificação mesmo com o celular bloqueado)
// O banco manda { titulo, corpo, url, tag, alarme_id } pela Edge Function gaiolas-push.
// ---------------------------------------------------------------------
self.addEventListener('push', (e) => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { titulo: 'Gestão Gaiolas NFC', corpo: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.titulo || 'Alarme — Gestão Gaiolas NFC', {
    body: d.corpo || '',
    icon: 'icones/icone-192.png',
    badge: 'icones/icone-192.png',
    tag: d.tag || 'alarme',
    renotify: true,              // toca de novo a cada repetição
    requireInteraction: true,    // fica na tela até alguém tocar
    vibrate: [400, 150, 400, 150, 400, 150, 800],
    data: { url: d.url || './', alarme_id: d.alarme_id || null },
  }));
});

// Tocar na notificação abre (ou traz para frente) o app já na gaiola — e conta como "Vi"
self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const alvo = new URL((e.notification.data && e.notification.data.url) || './', self.location.origin).href;
  e.waitUntil((async () => {
    const abertas = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of abertas) {
      if (new URL(c.url).origin === self.location.origin) {
        await c.focus();
        c.postMessage({ tipo: 'abrir-alarme', url: alvo });
        return;
      }
    }
    await self.clients.openWindow(alvo);
  })());
});
