(() => {
  const toggle = document.getElementById('theme-toggle');
  const labelTheme = () => toggle.setAttribute('aria-label', document.documentElement.classList.contains('dark') ? 'Switch to light theme' : 'Switch to dark theme');
  labelTheme();
  toggle.addEventListener('click', () => {
    const dark = !document.documentElement.classList.contains('dark');
    document.documentElement.className = dark ? 'dark' : 'light';
    try { localStorage.setItem('fp-mojo-theme', dark ? 'dark' : 'light'); } catch (_) {}
    labelTheme();
  });

  const button = document.getElementById('nav-toggle');
  const closeNav = () => { document.body.classList.remove('nav-open'); button.setAttribute('aria-expanded', 'false'); };
  button.addEventListener('click', () => {
    const open = document.body.classList.toggle('nav-open');
    button.setAttribute('aria-expanded', String(open));
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape') { closeNav(); button.focus(); }
    if (event.key === '/' && !/INPUT|TEXTAREA|SELECT/.test(document.activeElement.tagName)) {
      event.preventDefault(); window.location.href = `${base_url}/search/`;
    }
  });

  document.querySelectorAll('pre').forEach(pre => {
    const code = pre.querySelector('code');
    // Program output is read, not pasted, so it gets no copy button.
    if (!code || !navigator.clipboard || pre.closest('.example-output')) return;
    const copy = document.createElement('button');
    copy.className = 'copy-code'; copy.textContent = 'Copy'; copy.setAttribute('aria-label', 'Copy code');
    copy.addEventListener('click', async () => {
      try { await navigator.clipboard.writeText(code.textContent); copy.textContent = 'Copied'; }
      catch (_) { copy.textContent = 'Select to copy'; }
      setTimeout(() => { copy.textContent = 'Copy'; }, 1800);
    });
    pre.parentElement.classList.add('code-container'); pre.parentElement.append(copy);
  });

  // Open an expandable API row automatically when jumping to its #anchor.
  function openTargetRow(scroll) {
    const raw = window.location.hash.slice(1);
    if (!raw) return;
    let id;
    try { id = decodeURIComponent(raw); } catch (_) { id = raw; }
    const el = document.getElementById(id);
    if (!el) return;
    const details = el.tagName === 'DETAILS' ? el : el.closest('details.api-row, details.api-examples');
    if (details) {
      details.open = true;
      if (details.classList.contains('api-row')) {
        details.classList.remove('api-row-flash');
        void details.offsetWidth;
        details.classList.add('api-row-flash');
      }
      if (scroll) details.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }
  }
  openTargetRow(false);
  window.addEventListener('hashchange', () => openTargetRow(true));
  document.addEventListener('click', event => {
    const link = event.target.closest('a[href^="#"]');
    if (!link) return;
    const targetId = link.getAttribute('href').slice(1);
    if (targetId && decodeURIComponent(window.location.hash.slice(1)) === targetId) {
      openTargetRow(true);
    }
  });

  // Per-page API filter toolbar and Expand/Collapse all control.
  const toolbar = document.querySelector('[data-api-toolbar]');
  if (toolbar) {
    const input = toolbar.querySelector('.api-filter');
    const count = toolbar.querySelector('.api-filter-count');
    const toggleAll = toolbar.querySelector('.api-toggle-all');
    const rows = Array.from(document.querySelectorAll('[data-api-item]'));
    const sections = Array.from(document.querySelectorAll('[data-api-section]'));
    const groups = Array.from(document.querySelectorAll('[data-api-group]'));
    const expandable = rows.filter(el => el.tagName === 'DETAILS');

    if (!expandable.length && toggleAll) toggleAll.hidden = true;

    const updateFilter = () => {
      const q = input.value.trim().toLowerCase();
      const terms = q ? q.split(/\s+/) : [];
      let visibleCount = 0;

      sections.forEach(sec => {
        const secRows = Array.from(sec.querySelectorAll('[data-api-item]'));
        const secSubgroups = Array.from(sec.querySelectorAll('[data-api-subgroup]'));
        const secHay = sec.dataset.apiSearch || '';
        const secMatch = !terms.length || terms.every(t => secHay.includes(t));
        let anyRowMatch = false;
        secRows.forEach(row => {
          const hay = row.dataset.apiSearch || '';
          const match = !terms.length || terms.every(t => hay.includes(t));
          row.hidden = !match;
          if (match) { anyRowMatch = true; visibleCount += 1; }
        });
        const showSec = secMatch || anyRowMatch;
        sec.hidden = !showSec;
        if (showSec && !secRows.length) visibleCount += 1;
        // If section heading itself matched (e.g. searching "Result"), show all its methods too.
        if (secMatch && terms.length && !anyRowMatch) {
          secRows.forEach(row => { row.hidden = false; visibleCount += 1; });
        }
        secSubgroups.forEach(sub => {
          const subRows = Array.from(sub.querySelectorAll('[data-api-item]'));
          sub.hidden = subRows.length > 0 && subRows.every(r => r.hidden);
        });
      });

      groups.forEach(grp => {
        const grpRows = Array.from(grp.querySelectorAll('[data-api-item]'));
        let shown = 0;
        grpRows.forEach(row => {
          const hay = row.dataset.apiSearch || '';
          const match = !terms.length || terms.every(t => hay.includes(t));
          row.hidden = !match;
          if (match) { shown += 1; visibleCount += 1; }
        });
        grp.hidden = shown === 0;
      });

      count.textContent = terms.length ? `${visibleCount} matching` : '';
    };

    input.addEventListener('input', updateFilter);

    if (toggleAll) {
      toggleAll.addEventListener('click', () => {
        const next = toggleAll.dataset.expanded !== 'true';
        expandable.forEach(d => { if (!d.hidden) d.open = next; });
        toggleAll.dataset.expanded = String(next);
        toggleAll.textContent = next ? 'Collapse all details' : 'Expand all details';
      });
    }
  }

  // Global API symbol finder on reference/index.md.
  const finder = document.getElementById('api-finder');
  if (finder) {
    const input = finder.querySelector('#api-finder-query');
    const chips = Array.from(finder.querySelectorAll('[data-pkg-filter]'));
    const status = finder.querySelector('#api-finder-status');
    const results = finder.querySelector('#api-finder-results');
    let symbols = [];
    let activePkg = 'all';

    function rankSymbol(sym, q) {
      const name = sym.name.toLowerCase();
      const qual = sym.qualified.toLowerCase();
      const shortName = name.includes('.') ? name.split('.').pop() : name;
      const summary = sym.summary.toLowerCase();
      if (shortName === q || name === q) return 0;
      if (shortName.startsWith(q) || name.startsWith(q)) return 1;
      if (shortName.includes(q) || name.includes(q)) return 2;
      if (qual.includes(q)) return 3;
      if (summary.includes(q)) return 4;
      return -1;
    }

    function renderFinder() {
      results.replaceChildren();
      const q = input.value.trim().toLowerCase();
      const pool = activePkg === 'all' ? symbols : symbols.filter(s => s.package === activePkg);
      if (!q && activePkg === 'all') {
        status.textContent = `${symbols.length} indexed types, methods, and functions. Start typing or pick a package.`;
        return;
      }
      const matched = [];
      for (const sym of pool) {
        if (!q) {
          if (sym.kind !== 'method') matched.push([sym.kind === 'function' ? 2 : 1, sym]);
        } else {
          const score = rankSymbol(sym, q);
          if (score >= 0) matched.push([score, sym]);
        }
      }
      matched.sort((a, b) => a[0] - b[0] || a[1].qualified.localeCompare(b[1].qualified));
      const shown = matched.slice(0, 40);
      status.textContent = matched.length
        ? `Showing ${shown.length} of ${matched.length} matching symbol${matched.length === 1 ? '' : 's'}.`
        : 'No matching symbols. Try another name, operation, or package.';
      for (const [, sym] of shown) {
        const row = document.createElement('a');
        row.className = 'api-finder-item';
        row.href = `${base_url}/${sym.url}`;
        const top = document.createElement('div');
        top.className = 'api-finder-top';
        const nameEl = document.createElement('code');
        nameEl.className = 'api-finder-name';
        nameEl.textContent = sym.qualified;
        const kindEl = document.createElement('span');
        kindEl.className = `api-kind api-kind-${sym.kind}`;
        kindEl.textContent = sym.kind;
        top.append(nameEl, kindEl);
        if (sym.hasExample) {
          const ex = document.createElement('span');
          ex.className = 'api-badge';
          ex.textContent = 'example';
          top.append(ex);
        }
        const sigEl = document.createElement('code');
        sigEl.className = 'api-finder-sig';
        sigEl.textContent = sym.signature;
        const sumEl = document.createElement('p');
        sumEl.className = 'api-finder-summary';
        sumEl.textContent = sym.summary;
        row.append(top, sigEl, sumEl);
        results.append(row);
      }
    }

    chips.forEach(chip => {
      chip.addEventListener('click', () => {
        activePkg = chip.dataset.pkgFilter;
        chips.forEach(c => c.classList.toggle('active', c === chip));
        renderFinder();
      });
    });
    input.addEventListener('input', renderFinder);

    fetch(`${base_url}/assets/api-index.json`)
      .then(r => { if (!r.ok) throw new Error(); return r.json(); })
      .then(data => { symbols = data; renderFinder(); })
      .catch(() => { status.textContent = 'Symbol finder requires serving the site over HTTP (pixi run -e docs docs-serve).'; });
  }
})();
