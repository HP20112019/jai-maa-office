// Connection settings. The publishable key is meant to be public; the database rules protect the data.
window.APP_CONFIG = {
  SUPABASE_URL: 'https://hqsbwwkooakgkxbnwlfp.supabase.co',
  SUPABASE_KEY: 'sb_publishable_xmV7senfh6-IPa7MgOFmyw_3KvpokzL',
  COMPANY: 'Jai Maa Enterprises'
};
// Brand layer: shared stylesheet, theme colour, favicon and install support.
(function(){try{
  var d=document,h=d.head;
  function add(tag,attrs){var e=d.createElement(tag);for(var k in attrs)e.setAttribute(k,attrs[k]);h.appendChild(e);}
  add('link',{rel:'stylesheet',href:'jm-brand.css'});
  add('link',{rel:'icon',type:'image/svg+xml',href:'jm-logo.svg'});
  if(!d.querySelector('meta[name=theme-color]'))add('meta',{name:'theme-color',content:'#1F3A5F'});
  if(!d.querySelector('link[rel=manifest]'))add('link',{rel:'manifest',href:'manifest.webmanifest'});
  if('serviceWorker' in navigator&&location.protocol!=='file:'){window.addEventListener('load',function(){navigator.serviceWorker.register('sw.js').catch(function(){});});}
}catch(e){}})();
