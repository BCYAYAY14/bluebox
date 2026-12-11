// Bluebox docs: the phone menu and the topic search. TOPICS comes from topics.js.
document.documentElement.classList.add('js');
(function () {
  const body = document.body;
  const menu = document.querySelector('.menu');
  if (menu) menu.addEventListener('click', () => {
    const open = body.classList.toggle('nav-open');
    menu.setAttribute('aria-expanded', open);
  });
  document.querySelectorAll('.side a').forEach(a => a.addEventListener('click', () => body.classList.remove('nav-open')));

  // FAQ: the "what's going wrong?" picker shows one group of questions.
  const picker = document.querySelector('.picker');
  if (picker) {
    const showing = document.querySelector('.showing');
    const pick = topic => {
      picker.querySelectorAll('button').forEach(b => b.setAttribute('aria-pressed', b.dataset.topic === topic));
      document.querySelectorAll('.faq-group').forEach(g => { g.hidden = !!topic && g.dataset.topic !== topic; });
      showing.classList.toggle('on', !!topic);
      if (topic) {
        showing.querySelector('span').textContent = picker.querySelector(`[data-topic="${topic}"] b`).textContent;
        const first = document.querySelector(`.faq-group[data-topic="${topic}"]`);
        first.scrollIntoView({ behavior: 'smooth', block: 'start' });
      }
    };
    picker.addEventListener('click', e => {
      const b = e.target.closest('button');
      if (b) pick(b.getAttribute('aria-pressed') === 'true' ? null : b.dataset.topic);
    });
    showing.querySelector('button').addEventListener('click', () => pick(null));
  }

  // Step-by-step checkers: one step at a time, "Fixed" or "Next".
  document.querySelectorAll('.checker').forEach(c => {
    const steps = [...c.querySelectorAll('.step')], bar = c.querySelector('.bar i');
    const fixed = c.querySelector('.done.fixed'), stuck = c.querySelector('.done.stuck');
    const show = i => {
      steps.forEach((s, j) => s.classList.toggle('on', j === i));
      fixed.classList.remove('on'); stuck.classList.remove('on');
      if (i >= steps.length) stuck.classList.add('on');
      bar.style.width = Math.min(100, (i / steps.length) * 100) + '%';
    };
    c.addEventListener('click', e => {
      const b = e.target.closest('button'); if (!b) return;
      const at = steps.findIndex(s => s.classList.contains('on'));
      if (b.dataset.do === 'next') show(at + 1);
      else if (b.dataset.do === 'back') show(Math.max(0, at - 1));
      else if (b.dataset.do === 'fixed') { steps.forEach(s => s.classList.remove('on')); fixed.classList.add('on'); bar.style.width = '100%'; }
      else if (b.dataset.do === 'again') show(0);
    });
    show(0);
  });

  const input = document.getElementById('q');
  const box = document.getElementById('results');
  if (!input || !box || typeof TOPICS === 'undefined') return;
  let picked = 0, shown = [];

  const fold = s => s.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '');
  function score(t, words) {
    const title = fold(t.t), all = title + ' ' + fold(t.p) + ' ' + fold(t.k || '');
    let s = 0;
    for (const w of words) {
      if (!all.includes(w)) return 0;
      s += title.startsWith(w) ? 4 : title.includes(w) ? 3 : 1;
    }
    return s + (t.q ? 0.5 : 0);
  }
  function render() {
    const words = fold(input.value).split(/\s+/).filter(Boolean);
    if (!words.length) { box.classList.remove('open'); return; }
    shown = TOPICS.map(t => [score(t, words), t]).filter(x => x[0] > 0)
      .sort((a, b) => b[0] - a[0]).slice(0, 12).map(x => x[1]);
    picked = 0;
    box.textContent = '';
    if (!shown.length) {
      const p = document.createElement('p');
      p.textContent = 'Nothing matches. Try the FAQ or All topics.';
      box.append(p);
    }
    shown.forEach((t, i) => {
      const a = document.createElement('a');
      a.href = t.u;
      a.textContent = t.t;
      const small = document.createElement('small');
      small.textContent = t.p;
      a.append(small);
      if (i === 0) a.className = 'sel';
      box.append(a);
    });
    box.classList.add('open');
  }
  function select(i) {
    const links = box.querySelectorAll('a');
    if (!links.length) return;
    picked = (i + links.length) % links.length;
    links.forEach((a, j) => a.classList.toggle('sel', j === picked));
    links[picked].scrollIntoView({ block: 'nearest' });
  }
  input.addEventListener('input', render);
  input.addEventListener('focus', render);
  input.addEventListener('keydown', e => {
    if (e.key === 'ArrowDown') { e.preventDefault(); select(picked + 1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); select(picked - 1); }
    else if (e.key === 'Enter' && shown[picked]) { e.preventDefault(); location.href = shown[picked].u; box.classList.remove('open'); input.blur(); }
    else if (e.key === 'Escape') { input.value = ''; box.classList.remove('open'); input.blur(); }
  });
  document.addEventListener('click', e => { if (!e.target.closest('.search')) box.classList.remove('open'); });
  document.addEventListener('keydown', e => {
    if (e.key === '/' && document.activeElement !== input && !/INPUT|TEXTAREA/.test(document.activeElement.tagName)) {
      e.preventDefault(); input.focus();
    }
  });

  // A FAQ link opens its answer.
  function openHash() {
    const el = location.hash && document.getElementById(decodeURIComponent(location.hash.slice(1)));
    if (!el) return;
    const group = el.closest('.faq-group');
    if (group && group.hidden) document.querySelector('.showing button').click();
    if (el.tagName === 'DETAILS') el.open = true;
  }
  window.addEventListener('hashchange', openHash);
  openHash();
})();

// The guided install, Settings paths you can open, and the "how Play picks" switches.
(function () {
  const store = {
    get(k, d) { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch { return d; } },
    set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} },
  };

  // Sections that moved to their own page: old links still land on them.
  const main = document.querySelector('main[data-moved]');
  if (main && location.hash) {
    const id = location.hash.slice(1);
    if (main.dataset.moved.split(',').includes(id)) { location.replace(main.dataset.movedTo + location.hash); return; }
  }

  // Install: one device's steps at a time, ticked off as you go. Without
  // JavaScript every device shows, one after another, as before.
  const guide = document.querySelector('.guide');
  if (guide) {
    const sections = [...guide.querySelectorAll('.device')];
    const chips = [...guide.querySelectorAll('.devices button')];
    const bar = guide.querySelector('.progress i'), count = guide.querySelector('.progress span');
    const done = new Set(store.get('bluebox-docs-done', []));
    const guess = () => {
      // iPadOS asks for desktop pages, so a Mac with a touch screen is an iPad.
      if (/iPhone|iPad|iPod/.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1)) return 'ios';
      if (/AppleTV|tvOS/.test(navigator.userAgent)) return 'tv';
      return 'mac';
    };
    let current;
    const progress = () => {
      const steps = [...guide.querySelectorAll(`.device[data-device="${current}"] .steps > li`)];
      const n = steps.filter(li => done.has(li.dataset.step)).length;
      bar.style.width = (steps.length ? n / steps.length * 100 : 0) + '%';
      count.textContent = n === steps.length ? 'All done' : `${n} of ${steps.length} done`;
    };
    const show = device => {
      current = device;
      sections.forEach(s => { s.hidden = s.dataset.device !== device; });
      chips.forEach(b => b.setAttribute('aria-pressed', b.dataset.device === device));
      store.set('bluebox-docs-device', device);
      progress();
    };
    guide.querySelectorAll('.steps > li').forEach(li => {
      li.classList.toggle('done', done.has(li.dataset.step));
      const acts = document.createElement('div');
      acts.className = 'acts';
      const tick = document.createElement('button');
      tick.type = 'button'; tick.className = 'tick';
      const label = () => { const on = done.has(li.dataset.step); tick.textContent = on ? 'Done' : 'Mark done'; tick.setAttribute('aria-pressed', on); };
      label();
      tick.addEventListener('click', () => {
        done.has(li.dataset.step) ? done.delete(li.dataset.step) : done.add(li.dataset.step);
        li.classList.toggle('done', done.has(li.dataset.step));
        store.set('bluebox-docs-done', [...done]);
        label(); progress();
      });
      acts.append(tick);
      const details = li.querySelector('.tx details');
      li.querySelector('.tx').insertBefore(acts, details);
    });
    chips.forEach(b => b.addEventListener('click', () => show(b.dataset.device)));
    // A link to a step (install.html#gatekeeper) opens that step's device.
    const anchored = location.hash && document.getElementById(decodeURIComponent(location.hash.slice(1)));
    const fromHash = anchored && anchored.closest('.device');
    show(fromHash ? fromHash.dataset.device : store.get('bluebox-docs-device', null) || guess());
    if (fromHash) anchored.scrollIntoView();
    window.addEventListener('hashchange', () => {
      const el = document.getElementById(decodeURIComponent(location.hash.slice(1)));
      const d = el && el.closest('.device');
      if (d && d.dataset.device !== current) { show(d.dataset.device); el.scrollIntoView(); }
    });
  }

  // Settings paths: tap one for a drawing of where it is in the app, with
  // Open in Bluebox (bluebox://settings?path=…) and Copy.
  const PERSONAL = ['Profiles', 'Languages', 'Subtitles', 'Features', 'Hidden Titles'];
  const GROUPS = [
    ['General', ['Appearance', 'Account & Sync', 'Notifications']],
    ['Watching', ['Playback', 'Picture']],
    ['Finding Things to Watch', ['Torrents & Debrid', 'Sources', 'Catalog & Ratings']],
    ['Data & Storage', ['Mobile Data', 'Downloads', 'Storage']],
    ['Privacy & More', ['Privacy & Features', 'Advanced', 'About']],
  ];
  const gear = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 5.2a2.8 2.8 0 1 0 0 5.6 2.8 2.8 0 0 0 0-5.6zm6.3 4-1.4-.3a5 5 0 0 1-.5 1.2l.8 1.2-1.4 1.4-1.2-.8a5 5 0 0 1-1.2.5l-.3 1.4H7.1l-.3-1.4a5 5 0 0 1-1.2-.5l-1.2.8L3 11.9l.8-1.2a5 5 0 0 1-.5-1.2L1.9 9.2V6.8l1.4-.3a5 5 0 0 1 .5-1.2L3 4.1 4.4 2.7l1.2.8a5 5 0 0 1 1.2-.5l.3-1.4h1.8l.3 1.4a5 5 0 0 1 1.2.5l1.2-.8 1.4 1.4-.8 1.2a5 5 0 0 1 .5 1.2l1.4.3z"/></svg>';
  const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  function drawing(parts) {
    const [page, ...rest] = parts;
    const box = el('div', 'm-where'); box.setAttribute('aria-hidden', 'true');
    const l = el('div', 'l');
    const list = (title, pages) => { l.append(el('small', '', title)); pages.forEach(p => l.append(el('div', p === page ? 'cur' : '', p))); };
    list('Only for you', PERSONAL);
    GROUPS.forEach(([t, ps]) => list(t, ps));
    const r = el('div', 'r');
    r.append(el('b', '', page));
    if (rest.length) {
      if (rest.length > 1) r.append(el('small', '', rest.slice(0, -1).join(' › ')));
      r.append(el('div', 'ph'));
      r.append(el('div', 'rw hl', rest[rest.length - 1]));
      r.append(el('div', 'ph'));
    } else {
      r.append(el('div', 'ph')); r.append(el('div', 'ph')); r.append(el('div', 'ph'));
    }
    box.append(l, r);
    return box;
  }
  document.querySelectorAll('.doc .path').forEach(span => {
    const text = span.textContent.trim();
    if (!text.startsWith('Settings ›')) return;  // System Settings, Supabase's dashboard and menus stay text
    const parts = text.split('›').map(s => s.trim()).slice(1);
    const button = el('button', 'path tap');
    button.type = 'button';
    button.setAttribute('aria-expanded', 'false');
    button.innerHTML = gear;
    button.append(text);
    button.title = 'Show where this is';
    span.replaceWith(button);
    let panel = null;
    button.addEventListener('click', () => {
      if (panel) { panel.remove(); panel = null; button.setAttribute('aria-expanded', 'false'); return; }
      panel = el('div', 'where');
      const side = el('div', 'side2');
      const open = el('a', 'btn blue', 'Open in Bluebox');
      open.href = 'bluebox://settings?path=' + encodeURIComponent(parts.join(' › '));
      const copy = el('button', 'btn', 'Copy path');
      copy.type = 'button';
      copy.addEventListener('click', async () => {
        try { await navigator.clipboard.writeText(text); copy.textContent = 'Copied'; } catch { copy.textContent = 'Couldn’t copy'; }
        setTimeout(() => { copy.textContent = 'Copy path'; }, 1800);
      });
      const row = el('div', 'btns'); row.style.margin = '0'; row.append(open, copy);
      side.append(row, el('small', '', 'Open in Bluebox works on the Mac, iPhone and iPad where Bluebox is installed. Or search for “' + parts[parts.length - 1] + '” in Settings.'));
      panel.append(drawing(parts), side);
      // After the paragraph or list item holding the path, so the text doesn't reflow around it.
      const host = button.closest('li, p, td') || button;
      host.append(panel);
      button.setAttribute('aria-expanded', 'true');
    });
  });

  // Sources › How Play picks a stream: switch on what you have.
  const picks = document.querySelector('.play-picks');
  if (picks) {
    const have = { dl: false, own: true, deb: true, add: true };
    const verdict = picks.querySelector('.verdict');
    const why = {
      dl: 'Plays your download. Nothing goes over the network, so it works on a plane.',
      own: 'Plays from your own server or folder. The add-ons aren’t asked at all.',
      deb: 'Asks your add-ons, then picks a release your debrid service already has: it starts at once over HTTPS, and torrent peers never see your IP address.',
      add: 'Asks your add-ons and streams the healthiest torrent at your preferred resolution. A torrent nobody is sharing falls through to the next release by itself.',
      none: 'Nothing can play it. A debrid service needs an add-on to find releases; its own library counts as one of your sources.',
    };
    const order = ['dl', 'own', 'add'];
    const paint = () => {
      const win = have.dl ? 'dl' : have.own ? 'own' : have.add ? 'add' : null;
      picks.querySelectorAll('.have button').forEach(b => b.setAttribute('aria-pressed', have[b.dataset.k]));
      picks.querySelectorAll('.flow .bx').forEach(bx => {
        bx.classList.toggle('win', bx.dataset.k === win);
        bx.classList.toggle('skip', !!win && order.indexOf(bx.dataset.k) > order.indexOf(win));
      });
      verdict.textContent = '▶ ' + why[win === 'add' && have.deb ? 'deb' : (win || 'none')];
    };
    picks.querySelectorAll('.have button').forEach(b => b.addEventListener('click', () => { have[b.dataset.k] = !have[b.dataset.k]; paint(); }));
    paint();
  }
})();
