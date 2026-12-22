// Newberry Stock take: newest version when there is a signal, the saved copy when there is none or it is slow.
const C="nbstock-1",PAGE="./newberry-stocktake.html";
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll([PAGE,"./manifest-stocktake.webmanifest","./icons/stocktake-192.png"])))});
self.addEventListener("activate",e=>e.waitUntil(self.clients.claim()));
self.addEventListener("fetch",e=>{
  const r=e.request,u=new URL(r.url),own=u.origin===location.origin;
  if(r.method!=="GET"||(!own&&!/^(fonts\.(googleapis|gstatic)\.com|cdn\.jsdelivr\.net)$/.test(u.hostname)))return;
  const saved=()=>caches.open(C).then(c=>c.match(r,{ignoreSearch:own}));
  // fonts and the number reader never change at the same address, so the saved copy is always right
  const net=()=>fetch(r).then(a=>{if(a.ok||a.type==="opaque"){const k=a.clone();e.waitUntil(caches.open(C).then(c=>c.put(own?u.origin+u.pathname:r,k)))}return a});
  if(!own)return e.respondWith(saved().then(s=>s||net()));
  e.respondWith(new Promise((ok,no)=>{
    const t=setTimeout(()=>saved().then(s=>s&&ok(s)),3000);
    net().then(a=>{clearTimeout(t);ok(a)},()=>{clearTimeout(t);saved().then(s=>ok(s||Response.error()))});
  }));
});
