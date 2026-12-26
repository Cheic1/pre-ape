// Interruttore: fino al 2026-12 l'app Flutter stava su "/" e poteva aver
// registrato qui il suo service worker. Ora "/" è il sito di presentazione e
// l'app sta in "/app/": questo worker svuota le cache, si disinstalla e
// ricarica le pagine aperte, così nessuno resta sulla vecchia app in cache.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) await caches.delete(key);
    await self.registration.unregister();
    for (const client of await self.clients.matchAll({ type: 'window' })) {
      client.navigate(client.url);
    }
  })());
});
