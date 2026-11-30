(async () => {
  const job = { ready: false, items: [], frames: [], failed: 0, auth: false };
  window.__courseReader = job;
  const parser = new DOMParser();
  const seen = new Set();
  const clean = node => (node?.textContent || '').replace(/\s+/g, ' ').trim();
  const timeout = () => AbortSignal.timeout(15000);
  function add(key, name, url, heading = false, locked = false) {
    if (seen.has(key)) return;
    seen.add(key);
    job.items.push({ key, name, url, heading, locked });
  }
  function check(doc) {
    if (doc.querySelector('input[type=password], form[action*="fanyalogin"]')) {
      job.auth = true;
      throw Error();
    }
  }
  async function courses() {
    const folders = new Set(['0']);
    for (const node of document.querySelectorAll('.file-list li[fileid]')) folders.add(node.getAttribute('fileid'));
    for (const id of folders) {
      const response = await fetch('courselistdata', { method: 'POST',
        body: new URLSearchParams({ courseType: '1', courseFolderId: id, query: '', superstarClass: '0' }),
        signal: timeout() });
      if (response.status === 401 || /^https:\/\/passport2\.chaoxing\.com\//i.test(response.url)) job.auth = true;
      if (!response.ok || job.auth) throw Error();
      const doc = parser.parseFromString(await response.text(), 'text/html');
      check(doc);
      const nodes = doc.querySelectorAll('div.course');
      if (!nodes.length && !/暂无课程|没有课程/.test(clean(doc.body))) throw Error();
      for (const node of nodes) {
        if (node.querySelector('.not-open-tip')) continue;
        const course = node.querySelector('.courseId')?.value;
        const clazz = node.querySelector('.clazzId')?.value;
        const link = node.querySelector('a[href*="cpi="]');
        const nameNode = node.querySelector('.course-name');
        const name = nameNode?.title || clean(nameNode);
        const cpi = link && new URL(link.getAttribute('href'), location.href).searchParams.get('cpi');
        if (!course || !clazz || !name || !cpi) throw Error();
        const url = new URL('/mooc2-ans/mycourse/studentcourse', location.origin);
        url.search = new URLSearchParams({courseid: course, clazzid: clazz, cpi, ut: 's'});
        add(course + ':' + clazz, name, url.href);
      }
    }
  }
  function chapters() {
    const args = new URL(location.href).searchParams;
    const units = document.querySelectorAll('.chapter_unit');
    for (const [i, unit] of Array.from(units).entries()) {
      const heading = clean(unit.querySelector('.chapter_unit_title, .chapterUnit, h2, h3'));
      if (heading) add('group-' + i, heading, '', true);
      for (const node of unit.querySelectorAll('li > div[id^=cur]')) {
        const id = /^cur(\d+)$/.exec(node.id)?.[1];
        const name = clean(node.querySelector('a.clicktitle'));
        if (!id || !name) throw Error();
        const url = new URL('https://mooc1.chaoxing.com/mooc-ans/knowledge/cards');
        url.search = new URLSearchParams({courseid: args.get('courseid'), clazzid: args.get('clazzid'),
          cpi: args.get('cpi'), knowledgeid: id, ut: 's', mooc2: '1', num: '0'});
        const locked = /未解锁|待解锁|需.*解锁|解锁后|未开放/.test(clean(node.querySelector('.bntHoverTips')));
        const anchor = node.querySelector('a.clicktitle');
        const href = new URL(anchor.getAttribute('href') || '#', location.href);
        const linkedChapter = href.protocol === 'https:' && /(^|\.)chaoxing\.com$/i.test(href.hostname) &&
          /studentstudy|knowledge\/cards/.test(href.pathname);
        add(id, name, linkedChapter ? href.href : url.href, false, locked);
      }
    }
    if (!job.items.some(item => !item.heading) && !/暂无章节|尚未发布章节/.test(clean(document.body))) throw Error();
  }
  try {
    check(document);
    if (location.pathname.endsWith('/interaction')) await courses();
    else if (location.pathname.endsWith('/studentcourse')) chapters();
    else throw Error();
  } catch { job.failed++; }
  finally { job.ready = true; }
})();

