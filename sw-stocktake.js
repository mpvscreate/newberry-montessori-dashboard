// Newberry Stock take: opens from the saved copy at once and fetches a newer one behind it. Without a signal the saved copy keeps working.
const C="nbstock-1",PAGE="./newberry-stocktake.html";
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll([PAGE,"./manifest-stocktake.webmanifest","./icons/stocktake-192.png","./icons/stocktake-logo.webp"])))});
self.addEventListener("activate",e=>e.waitUntil(self.clients.claim()));
self.addEventListener("fetch",e=>{
  const r=e.request,u=new URL(r.url),own=u.origin===location.origin;
  if(r.method!=="GET"||(!own&&!/^(fonts\.(googleapis|gstatic)\.com|cdn\.jsdelivr\.net)$/.test(u.hostname)))return;
  const saved=()=>caches.open(C).then(c=>c.match(r,{ignoreSearch:own}));
  // fonts and the number reader never change at the same address, so the saved copy is always right
  const net=async()=>{const a=await fetch(r);if(a.ok||a.type==="opaque"){const k=a.clone(),p=caches.open(C).then(c=>c.put(own?u.origin+u.pathname:r,k)).catch(()=>{});if(own)await p;else e.waitUntil(p)}return a};
  if(!own)return e.respondWith(saved().then(s=>s||net()));
  // asked for the newest (pull to refresh, reload): the network, or the saved copy after 3 seconds
  if(/no-cache|no-store|reload/.test(r.cache))return e.respondWith(new Promise((ok,no)=>{
    const t=setTimeout(()=>saved().then(s=>s&&ok(s)),3000);
    net().then(a=>{clearTimeout(t);ok(a)},()=>{clearTimeout(t);saved().then(s=>ok(s||Response.error()))});
  }));
  // otherwise the saved copy at once, and a look for a newer one behind it
  const old=saved();
  e.respondWith(old.then(s=>s?s.clone():net()));
  e.waitUntil(old.then(async s=>{
    if(!s)return;
    const a=await fetch(u.origin+u.pathname,{cache:"no-cache"});if(!a.ok)return;
    const page=r.mode==="navigate",was=page&&await s.text(),now=page&&await a.clone().text();
    if(page&&(was===now||!now.includes("newberry-stocktake-v3-")))return;
    await(await caches.open(C)).put(u.origin+u.pathname,a);
    // antivirus programs add a script to the top of a page; only the app itself counts as new
    const app=t=>t.slice(t.indexOf("<style>")).replace(/\r/g,"").trim();
    if(page&&app(was)!==app(now)){const c=await self.clients.get(e.resultingClientId);if(c)c.postMessage("new")}
  }).catch(()=>{}));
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
