(async () => {
  const job = { ready: false, items: [], frames: [], failed: 0, auth: false };
  window.__courseReader = job;
  const ids = new Set();
  const pages = new Set();
  const official = u => u.protocol === 'https:' && /(^|\.)(chaoxing|xueyinonline)\.com$/i.test(u.hostname);
  let recognized = false;
  function walk(doc) {
    if (doc.querySelector('input[type=password]')) { job.auth = true; return; }
    if (doc.querySelector('.ans-cc, .ans-job, #iframe, .ans-attach-ct') ||
      Array.isArray(doc.defaultView?.mArg?.attachments)) recognized = true;
    for (const card of doc.defaultView?.mArg?.attachments || []) {
      const id = card.objectId || card.objectid || card.property?.objectid || card.property?.objectId;
      if (id) ids.add(String(id));
    }
    for (const node of doc.querySelectorAll('iframe')) {
      const id = node.getAttribute('objectid');
      if (id) { ids.add(id); recognized = true; }
      const u = new URL(node.getAttribute('src') || 'about:blank', doc.baseURI);
      let child;
      try { child = node.contentDocument; } catch {}
      if (child && child.URL !== 'about:blank') walk(child);
      else if (!id && official(u) && /knowledge|studentstudy|nodedetail|\/cards\b/i.test(u.pathname)) pages.add(u.href);
    }
    for (const link of doc.querySelectorAll('a[href*="knowledge/cards"]')) {
      const u = new URL(link.href, doc.baseURI);
      if (official(u) && u.searchParams.get('knowledgeid') === new URL(location.href).searchParams.get('knowledgeid'))
        pages.add(u.href);
    }
  }
  async function resolve(id) {
    try {
      const base = location.hostname.endsWith('xueyinonline.com') ? 'xueyinonline.com' : 'chaoxing.com';
      const endpoint = 'https://mooc1.' + base + '/ananas/status/' + encodeURIComponent(id) + '?flag=normal';
      const response = await fetch(endpoint, {cache: 'no-store', signal: AbortSignal.timeout(12000)});
      if (response.status === 401) { job.auth = true; return; }
      if (!response.ok) throw Error();
      if (/passport2\.chaoxing\.com/i.test(response.url)) { job.auth = true; return; }
      const data = await response.json();
      function address(raw) {
        if (typeof raw !== 'string' || !raw.trim()) return '';
        const value = raw.trim();
        const bareHost = /^(?:[\w-]+\.)+[a-z]{2,}(?::\d+)?\//i.test(value);
        let url;
        try { url = new URL(bareHost ? 'https://' + value : value, endpoint); } catch { return ''; }
        if (url.protocol === 'http:') url.protocol = 'https:';
        return url.protocol === 'https:' ? url.href : '';
      }
      const name = data.filename || '章节附件';
      const pdf = address(data.pdf);
      const originals = [...new Set([address(data.download), address(data.http)])].filter(u => u && u !== pdf);
      const preferSlides = /\.pptx?$/i.test(name) && originals.length > 0;
      const urls = preferSlides || !pdf ? originals : [pdf, ...originals];
      if (!urls.length) throw Error();
      job.items.push({key: id, url: urls[0], alternatives: urls.slice(1), originalName: name,
        pdfOption: preferSlides && pdf ? pdf : undefined,
        name: urls[0] === pdf ? name.replace(/\.[^.]+$/, '') + '.pdf' : name,
        heading: false, locked: false});
    } catch { job.failed++; }
  }
  try {
    walk(document);
    job.frames = Array.from(pages);
    if (!recognized && !pages.size && !job.auth) throw Error();
    const entries = Array.from(ids);
    for (let i = 0; i < entries.length; i += 6) await Promise.all(entries.slice(i, i + 6).map(resolve));
  } catch { job.failed++; }
  finally { job.ready = true; }
})();

