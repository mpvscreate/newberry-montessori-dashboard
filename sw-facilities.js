// Newberry Facilities: newest version when there is a signal, the saved copy when there is none or it is slow.
const C="nbfacilities-1",PAGE="./newberry-facilities.html";
self.addEventListener("install",e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll([PAGE,"./icons/facilities-logo.webp"])))});
self.addEventListener("activate",e=>e.waitUntil(self.clients.claim()));
self.addEventListener("fetch",e=>{
  const r=e.request,u=new URL(r.url),own=u.origin===location.origin;
  if(r.method!=="GET"||(!own&&!/^fonts\.(googleapis|gstatic)\.com$/.test(u.hostname)))return;
  const saved=()=>caches.open(C).then(c=>c.match(r,{ignoreSearch:own}));
  const net=()=>fetch(r).then(a=>{if(a.ok||a.type==="opaque"){const k=a.clone();e.waitUntil(caches.open(C).then(c=>c.put(own?u.origin+u.pathname:r,k)))}return a});
  if(!own)return e.respondWith(saved().then(s=>s||net()));
  e.respondWith(new Promise(ok=>{
    const t=setTimeout(()=>saved().then(s=>s&&ok(s)),3000);
    net().then(a=>{clearTimeout(t);ok(a)},()=>{clearTimeout(t);saved().then(s=>ok(s||Response.error()))});
  }));
});
// Reminders: the server sends a title, a text and how many needs there are (shown on the app icon)
self.addEventListener("push",e=>{
  let d={};try{d=e.data.json()}catch{}
  e.waitUntil(Promise.all([
    self.registration.showNotification(d.title||"Facilities",{body:d.body||"A need is due.",icon:"./icons/facilities-192.png",tag:"facilities-due"}),
    d.n&&self.navigator.setAppBadge?self.navigator.setAppBadge(d.n).catch(()=>{}):0]));
});
self.addEventListener("notificationclick",e=>{
  e.notification.close();
  e.waitUntil(self.clients.matchAll({type:"window",includeUncontrolled:true}).then(async l=>{
    const w=l.find(c=>c.url.includes("newberry-facilities"));if(!w)return self.clients.openWindow(PAGE+"#/due");
    await w.focus();w.postMessage("due")}));
});
