// Newberry Stock take: newest version when there is a signal, the saved copy when there is none or it is slow.
const C="nbstock-1",PAGE="./newberry-stocktake.html";
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll([PAGE,"./manifest-stocktake.webmanifest","./icons/stocktake-192.png","./icons/stocktake-logo.webp"])))});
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
// Reminders: the server sends a title, a text and how many counts are due (shown on the app icon)
self.addEventListener("push",e=>{
  let d={};try{d=e.data.json()}catch{}
  e.waitUntil(Promise.all([
    self.registration.showNotification(d.title||"Stock take",{body:d.body||"A count is due.",icon:"./icons/stocktake-192.png",tag:"stocktake-due"}),
    d.n&&self.navigator.setAppBadge?self.navigator.setAppBadge(d.n).catch(()=>{}):0]));
});
self.addEventListener("notificationclick",e=>{
  e.notification.close();
  e.waitUntil(self.clients.matchAll({type:"window",includeUncontrolled:true}).then(l=>{const w=l.find(c=>c.url.includes("newberry-stocktake"));return w?w.focus():self.clients.openWindow(PAGE)}));
});
