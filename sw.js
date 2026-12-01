// Keeps the Office app opening when the connection is poor. Data requests to Supabase are never cached.
var CACHE='jm-office-v1';
var SHELL=['./','index.html','operations.html','stock.html','config.js','supabase.js','jm-brand.css','jm-logo.svg','manifest.webmanifest'];
self.addEventListener('install',function(e){e.waitUntil(caches.open(CACHE).then(function(c){return c.addAll(SHELL);}).then(function(){return self.skipWaiting();}));});
self.addEventListener('activate',function(e){e.waitUntil(caches.keys().then(function(keys){return Promise.all(keys.filter(function(k){return k!==CACHE;}).map(function(k){return caches.delete(k);}));}).then(function(){return self.clients.claim();}));});
self.addEventListener('fetch',function(e){var req=e.request,url=new URL(req.url);if(req.method!=='GET'||url.origin!==self.location.origin)return;
e.respondWith(fetch(req).then(function(res){if(res&&res.ok){var copy=res.clone();caches.open(CACHE).then(function(c){c.put(req,copy);});}return res;}).catch(function(){return caches.match(req).then(function(hit){return hit||caches.match('index.html');});}));});
