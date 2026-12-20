(function () {
  // Try every account index of this Chrome profile; keep the feed whose title
  // names the wanted mailbox (exact email, or any mailbox on the domain when no
  // email is configured). Gmail's Trusted Types CSP forbids DOMParser, so
  // everything is regex over the raw XML.
  // The index that matched is kept on the page (window.__fcIdxHit), so the next
  // poll from the same tab fetches one feed instead of six.
  var email = (window.__fcEmail || '').toLowerCase();
  var domain = (window.__fcDomain || '').toLowerCase();
  function wanted(addr) {
    addr = addr.trim().toLowerCase();
    if (email) return addr === email;
    return domain ? addr.slice(-(domain.length + 1)) === '@' + domain : true;
  }
  function feed(i) {
    return fetch('https://mail.google.com/mail/u/' + i + '/feed/atom', { credentials: 'include', cache: 'no-store' })
      .then(function (r) { return r.ok ? r.text() : ''; })
      .catch(function () { return ''; });
  }
  function matches(txt) {
    var m = txt.match(/<title>Gmail - Inbox for ([^<]*)<\/title>/);
    return !!(m && wanted(m[1]));
  }
  function scanAll() {
    var idx = [0, 1, 2, 3, 4, 5];
    return Promise.all(idx.map(feed)).then(function (txts) {
      for (var i = 0; i < txts.length; i++) {
        if (matches(txts[i])) { window.__fcIdxHit = i; window.__fcFeed = txts[i]; return; }
      }
      window.__fcFeed = 'ERR:no login for ' + (email || '@' + domain) + ' in this Chrome profile';
    });
  }
  window.__fcFeed = 'pending';
  var known = (typeof window.__fcIdxHit === 'number' && window.__fcIdxWho === email + '|' + domain);
  window.__fcIdxWho = email + '|' + domain;
  var job = known
    ? feed(window.__fcIdxHit).then(function (t) {
        if (matches(t)) { window.__fcFeed = t; return; }
        return scanAll();
      })
    : scanAll();
  job.catch(function (e) { window.__fcFeed = 'ERR:' + e; });
  return 'started';
})()
