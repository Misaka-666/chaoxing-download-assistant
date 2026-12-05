(async () => {
  const job = { ready: false, items: [], frames: [], failed: 0, auth: false };
  window.__courseReader = job;
  const parser = new DOMParser();
  const seen = new Set();
  const clean = node => (node?.textContent || '').replace(/\s+/g, ' ').trim();
  const timeout = () => AbortSignal.timeout(15000);
  function add(item) {
    if (seen.has(item.key)) return;
    seen.add(item.key);
    job.items.push(item);
  }
  function field(node, selector) {
    const element = node.querySelector(selector);
    return element?.getAttribute('title')?.trim() || clean(element);
  }
  function coverUrl(node, link, base) {
    const cover = node.querySelector('.course-cover, .course-img, .course-image');
    const image = cover?.querySelector('img') || (cover?.matches('img') ? cover : null) ||
      link?.querySelector('img') || node.querySelector('img');
    const background = /url\(["']?([^"')]+)["']?\)/.exec(cover?.style.backgroundImage || '')?.[1];
    for (const candidate of [image?.getAttribute('data-original'), image?.getAttribute('data-src'),
      image?.getAttribute('src'), background]) {
      if (!candidate?.trim()) continue;
      try {
        const url = new URL(candidate, base);
        if (url.protocol === 'http:') url.protocol = 'https:';
        if (url.protocol === 'https:' && !url.username && !url.password && !url.port &&
          /(^|\.)(chaoxing|xueyinonline|cldisk)\.com$/i.test(url.hostname)) return url.href;
      } catch { /* Skip malformed optional images. */ }
    }
    return '';
  }
  function courseDetails(node, link, base) {
    const content = clean(node);
    const progress = /(?:任务点进度|已完成任务点)\s*[:：]?\s*(\d+)\s*[/／]\s*(\d+)/.exec(content);
    return {
      cover: coverUrl(node, link, base),
      description: field(node, '.course-info > p.color2[title], .course-school, .course-desc'),
      teacher: field(node, '.course-info > p.color3[title], .course-teacher, .teacher-name'),
      dates: field(node, '.course-time, .course-date, .course-start-time') ||
        /开课时间\s*[:：]\s*\d{4}[-/.]\d{1,2}[-/.]\d{1,2}(?:\s*[~～至–]\s*\d{4}[-/.]\d{1,2}[-/.]\d{1,2})?/.exec(content)?.[0] || '',
      ...courseProgress(progress?.[1], progress?.[2])
    };
  }
  function courseProgress(done, total) {
    if (!/^\d+$/.test(String(done)) || !/^\d+$/.test(String(total))) return {};
    const progressDone = Number(done);
    const progressTotal = Number(total);
    return Number.isSafeInteger(progressTotal) && progressTotal > 0 && progressDone <= progressTotal
      ? { progressDone, progressTotal } : {};
  }
  async function loadCourseProgress(courses) {
    if (!courses.size) return;
    const signal = AbortSignal.timeout(5000);
    const batch = Array.from(courses.values());
    for (let offset = 0; offset < batch.length && !signal.aborted; offset += 20) {
      const ids = batch.slice(offset, offset + 20);
      const params = new URLSearchParams({ clazzPersonStr: ids.map(row => row.info).join(',') });
      try {
        const response = await fetch('/mooc2-ans/mycourse/stu-job-info?' + params, { signal });
        if (!response.ok) continue;
        const data = await response.json();
        if (!data.status || !Array.isArray(data.jobArray)) continue;
        for (const progress of data.jobArray) {
          const row = courses.get(String(progress.clazzId));
          if (row) Object.assign(row.item, courseProgress(progress.jobFinishCount, progress.jobCount));
        }
      } catch { /* Progress is optional. Course navigation still works. */ }
    }
  }
  function check(doc) {
    if (doc.querySelector('input[type=password], form[action*="fanyalogin"]')) {
      job.auth = true;
      throw Error();
    }
  }
  async function courses() {
    const folders = new Set(['0']);
    const courseProgressRequests = new Map();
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
        const key = course + ':' + clazz;
        if (seen.has(key)) continue;
        const item = {key, name, url: url.href, heading: false, locked: false,
          ...courseDetails(node, link, response.url || location.href)};
        add(item);
        const info = node.getAttribute('info');
        if (info && item.progressTotal === undefined) courseProgressRequests.set(clazz, {info, item});
      }
    }
    await loadCourseProgress(courseProgressRequests);
  }
  function chapters() {
    const args = new URL(location.href).searchParams;
    const units = document.querySelectorAll('.chapter_unit');
    for (const [i, unit] of Array.from(units).entries()) {
      const heading = field(unit, ':scope > .chapter_item > .catalog_title .catalog_name [title]') ||
        field(unit, ':scope > .chapter_item > .catalog_title .catalog_name, .chapter_unit_title, .chapterUnit, h2, h3');
      const groupKey = heading ? 'group-' + i : '';
      if (heading) add({key: groupKey, name: heading, url: '', heading: true, locked: false});
      for (const node of unit.querySelectorAll('li > div[id^=cur]')) {
        const id = /^cur(\d+)$/.exec(node.id)?.[1];
        const anchor = node.querySelector('a.clicktitle');
        const label = anchor?.cloneNode(true);
        label?.querySelector('.catalog_sbar')?.remove();
        const name = clean(label) || clean(anchor);
        if (!id || !name) throw Error();
        const url = new URL('https://mooc1.chaoxing.com/mooc-ans/knowledge/cards');
        url.search = new URLSearchParams({courseid: args.get('courseid'), clazzid: args.get('clazzid'),
          cpi: args.get('cpi'), knowledgeid: id, ut: 's', mooc2: '1', num: '0'});
        const locked = /未解锁|待解锁|需.*解锁|解锁后|未开放/.test(clean(node.querySelector('.bntHoverTips')));
        const href = new URL(anchor.getAttribute('href') || '#', location.href);
        const linkedChapter = href.protocol === 'https:' && /(^|\.)chaoxing\.com$/i.test(href.hostname) &&
          /studentstudy|knowledge\/cards/.test(href.pathname);
        const count = clean(node.querySelector('.catalog_points_yi'));
        add({key: id, name, url: linkedChapter ? href.href : url.href, heading: false, locked, groupKey,
          taskDone: Boolean(node.querySelector('.catalog_task .icon_yiwanc, .catalog_task.icon_yiwanc')),
          taskCount: /^\d{1,3}$/.test(count) ? Number(count) : undefined});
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

