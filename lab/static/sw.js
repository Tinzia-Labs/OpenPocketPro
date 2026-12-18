// Online only. Never cache private recordings or API responses.
self.addEventListener('fetch', event => event.respondWith(fetch(event.request)))
