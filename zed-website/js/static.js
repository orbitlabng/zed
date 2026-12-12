(function () {
  var c = window.ZED_SITE || {}, url = String(c.supabaseUrl || '').replace(/\/+$/, ''), key = c.supabaseAnonKey || '';
  var ready = /^https:\/\//i.test(url) && !/YOUR-PROJECT/i.test(url) && !!key && !/PASTE-YOUR/i.test(key);
  var map = { '/welcome': 'app.html#signup', '/login': 'app.html#login', '/download': 'app.html#download', '/privacy': 'legal.html#privacy', '/terms': 'legal.html#terms' };
  var mb = document.querySelector('.top .menu'), top = document.querySelector('.top');
  if (mb && top) mb.addEventListener('click', function () { var o = top.classList.toggle('open'); mb.setAttribute('aria-expanded', o ? 'true' : 'false'); });
  function notice(t) { var n = document.getElementById('zed-notice'); if (!n) { n = document.createElement('div'); n.id = 'zed-notice'; n.setAttribute('role', 'status'); n.style.cssText = 'position:fixed;top:72px;left:50%;transform:translateX(-50%);z-index:99;max-width:560px;background:#fff8ea;border:1px solid #e8cf9d;color:#6b4300;padding:12px 18px;border-radius:6px;box-shadow:0 8px 24px rgba(14,27,46,.18);font-size:.95rem'; document.body.appendChild(n); } n.textContent = t; clearTimeout(n._t); n._t = setTimeout(function () { n.remove(); }, 7000); }
  document.querySelectorAll('a[data-app]').forEach(function (a) {
    var p = a.getAttribute('data-app');
    if (p === '/privacy' || p === '/terms' || ready) { a.href = map[p]; return; }
    a.href = '#'; a.addEventListener('click', function (e) { e.preventDefault(); notice('Accounts are not available yet. Please check back soon.'); });
  });
  var nav = document.querySelector('.top nav'); if (nav && !nav.querySelector('a[href="try.html"]')) { var ta = document.createElement('a'); ta.href = 'try.html'; ta.textContent = 'Try Z free'; nav.insertBefore(ta, nav.querySelector('a[href="pricing.html"]')); }
  function apply(s) {
    var price = s.price != null && s.price !== '' ? '$' + s.price : c.priceText, email = s.founder_email || c.founderEmail;
    var slot = document.querySelector('[data-price-slot]'); if (slot && price) { slot.textContent = price; var m = document.createElement('small'); m.textContent = ' / month'; slot.appendChild(m); if (s.usd_ngn_rate && s.price) { var n = document.createElement('small'); n.textContent = ' ≈ ₦' + Math.round(s.price * s.usd_ngn_rate).toLocaleString(); slot.appendChild(n); } }
    var mf = document.getElementById('mailfounder'), fa = document.getElementById('founder-addr');
    if (mf) { if (email) { mf.style.display = ''; mf.href = 'mailto:' + email + '?subject=' + encodeURIComponent('ZED support'); if (fa) fa.textContent = email; } else { mf.style.display = 'none'; if (fa) fa.textContent = 'Contact details will be published here.'; } }
  }
  apply({});
  if (ready) fetch(url + '/rest/v1/rpc/public_settings', { method: 'POST', headers: { apikey: key, Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' }, body: '{}' })
    .then(function (r) { return r.json(); }).then(function (s) { if (s && typeof s === 'object') { var sl = document.querySelector('[data-price-slot]'); if (sl) sl.textContent = ''; apply(s); } }).catch(function () {});

  if (ready) fetch(url + '/rest/v1/rpc/public_reviews', { method: 'POST', headers: { apikey: key, Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' }, body: '{}' })
    .then(function (r) { return r.json(); }).then(function (l) {
      if (!Array.isArray(l) || !l.length || !/index\.html$|\/$/.test(location.pathname)) return;
      var host = document.querySelector('main') || document.body, sec = document.createElement('section'); sec.className = 'wrap mid'; sec.style.margin = '48px auto';
      var h = document.createElement('h2'); h.textContent = 'What customers say'; sec.appendChild(h);
      l.forEach(function (x) { var d = document.createElement('div'); d.className = 'panel'; d.style.margin = '10px 0'; var s = document.createElement('b'); s.textContent = '\u2605'.repeat(x.stars) + '\u2606'.repeat(5 - x.stars); var p = document.createElement('p'); p.textContent = x.body + ' \u2014 ' + x.name; d.appendChild(s); d.appendChild(p); sec.appendChild(d); });
      host.appendChild(sec);
    }).catch(function () {});
})();