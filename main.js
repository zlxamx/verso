(() => {
  /* 1. 主界面截图切换 + 动态说明 + 键盘左右键 */
  const tabs = [...document.querySelectorAll('.tabs button')];
  const shots = [...document.querySelectorAll('.shot')];
  const stageCaption = document.getElementById('stage-caption');
  const stagePanel = document.getElementById('panel-stage');
  let activeShot = 0;

  function selectShot(idx, focusTab = false) {
    activeShot = (idx + shots.length) % shots.length;
    tabs.forEach((btn, i) => {
      const on = i === activeShot;
      btn.setAttribute('aria-selected', on);
      btn.tabIndex = on ? 0 : -1;
      if (on && focusTab) btn.focus();
    });
    shots.forEach((img, i) => img.classList.toggle('is-on', i === activeShot));
    if (stagePanel) stagePanel.setAttribute('aria-labelledby', `tab-${activeShot}`);
    if (stageCaption && shots[activeShot]) {
      stageCaption.textContent = shots[activeShot].dataset.caption || '';
    }
  }

  tabs.forEach((btn, i) => {
    btn.addEventListener('click', () => selectShot(i));
    btn.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowRight') { e.preventDefault(); selectShot(i + 1, true); }
      if (e.key === 'ArrowLeft') { e.preventDefault(); selectShot(i - 1, true); }
    });
  });

  /* 2. 截图放大灯箱 */
  const lightbox = document.getElementById('lightbox');
  const lightboxImg = document.getElementById('lightbox-img');
  const lightboxCap = document.getElementById('lightbox-cap');
  const lightboxClose = document.getElementById('lightbox-close');
  const stageZoomBtn = document.getElementById('stage-zoom-btn');

  function openLightbox(img) {
    if (!lightbox || !lightboxImg || !img) return;
    lightboxImg.src = img.currentSrc || img.src;
    lightboxImg.alt = img.alt;
    if (lightboxCap) lightboxCap.textContent = img.dataset.caption || img.alt || '';
    lightbox.hidden = false;
    document.body.style.overflow = 'hidden';
    lightboxClose?.focus();
  }

  function closeLightbox() {
    if (!lightbox || lightbox.hidden) return;
    lightbox.hidden = true;
    document.body.style.overflow = '';
  }

  document.querySelectorAll('.zoomable').forEach((img) => {
    img.addEventListener('click', () => openLightbox(img));
  });
  stageZoomBtn?.addEventListener('click', () => openLightbox(shots[activeShot]));
  lightboxClose?.addEventListener('click', closeLightbox);
  lightbox?.addEventListener('click', (e) => {
    if (e.target === lightbox) closeLightbox();
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') closeLightbox();
  });

  /* 3. 交互式「双语对照 + 流式翻译」演示 */
  const demoBody = document.getElementById('demo-body');
  const demoStatus = document.getElementById('demo-status');
  const replayBtn = document.getElementById('demo-replay');
  const modeBtns = [...document.querySelectorAll('.seg button')];
  const zhNodes = [...document.querySelectorAll('.demo-para .demo-zh')];
  let streamTimer = null;

  function stopStream(restoreFull = true) {
    if (streamTimer) {
      clearTimeout(streamTimer);
      streamTimer = null;
    }
    zhNodes.forEach((n) => {
      n.classList.remove('is-streaming');
      if (restoreFull && n.dataset.full) n.textContent = n.dataset.full;
    });
    if (replayBtn) replayBtn.disabled = false;
  }

  function setDemoMode(mode) {
    if (!demoBody) return;
    demoBody.dataset.mode = mode;
    modeBtns.forEach((b) => {
      const on = b.dataset.mode === mode;
      b.classList.toggle('is-active', on);
      b.setAttribute('aria-pressed', on);
    });
    const labels = {
      bilingual: '双语对照 · 原文与译文逐段对齐，当前阅读位置保持锁定',
      translation: '只看译文 · 隐藏英文段落，屏幕仍停在你刚才读的那一段',
      original: '只看原文 · 随时核对英文原意，切回译文同样秒显'
    };
    if (demoStatus && !streamTimer) demoStatus.textContent = labels[mode] || '';
  }

  modeBtns.forEach((b) => b.addEventListener('click', () => setDemoMode(b.dataset.mode)));

  function runStreamDemo() {
    if (!zhNodes.length) return;
    stopStream(false);
    setDemoMode('bilingual');
    if (replayBtn) replayBtn.disabled = true;

    // 模拟视口优先：先译第 2 段（当前阅读位置），再译第 1 段，最后第 3 段
    const order = [1, 0, 2].filter((i) => zhNodes[i]);
    zhNodes.forEach((n) => { n.textContent = ''; });

    let step = 0;
    function streamNext() {
      if (step >= order.length) {
        streamTimer = null;
        if (replayBtn) replayBtn.disabled = false;
        if (demoStatus) demoStatus.textContent = '已完成并缓存在本地 SQLite · 下次打开直接显示，不再重复消耗 token';
        return;
      }
      const idx = order[step];
      const node = zhNodes[idx];
      const full = node.dataset.full || '';
      const label = idx === 1 ? '视口优先：正在翻译当前阅读段落…' : `正在流式补齐第 ${idx + 1} 段…`;
      if (demoStatus) demoStatus.textContent = label;
      node.classList.add('is-streaming');

      let pos = 0;
      function tick() {
        pos += 3;
        node.textContent = full.slice(0, pos);
        if (pos < full.length) {
          streamTimer = setTimeout(tick, 28);
        } else {
          node.classList.remove('is-streaming');
          step += 1;
          streamTimer = setTimeout(streamNext, 180);
        }
      }
      tick();
    }
    streamNext();
  }

  replayBtn?.addEventListener('click', runStreamDemo);

  /* 4. 交互式快捷键体验条（点击或直接按键盘） */
  const kbdItems = [...document.querySelectorAll('.kbd-item')];
  const kbdReadout = document.getElementById('kbd-readout');
  const kbdMap = new Map(kbdItems.map((el) => [el.dataset.key, el]));
  let kbdTimer = null;

  function triggerKeycap(key) {
    const el = kbdMap.get(key);
    if (!el) return;
    kbdItems.forEach((item) => item.classList.remove('is-hit'));
    el.classList.add('is-hit');
    if (kbdReadout) {
      const display = key.toUpperCase();
      kbdReadout.innerHTML = `按下 <kbd>${display}</kbd> → ${el.dataset.desc}`;
    }
    clearTimeout(kbdTimer);
    kbdTimer = setTimeout(() => el.classList.remove('is-hit'), 900);
  }

  kbdItems.forEach((el) => {
    el.addEventListener('click', () => triggerKeycap(el.dataset.key));
  });

  document.addEventListener('keydown', (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    if (lightbox && !lightbox.hidden) return;
    const tag = document.activeElement?.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return;
    const k = e.key.toLowerCase();
    if (kbdMap.has(k)) triggerKeycap(k);
  });

  /* 5. 安装方式切换 */
  const installTabs = [...document.querySelectorAll('.install-tabs button')];
  const installPanels = [...document.querySelectorAll('.install-panel')];

  installTabs.forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = btn.dataset.install;
      installTabs.forEach((b) => b.setAttribute('aria-selected', b === btn));
      installPanels.forEach((p) => {
        const on = p.dataset.installPanel === target;
        p.hidden = !on;
        p.classList.toggle('is-on', on);
      });
    });
  });

  /* 6. 一键复制命令 */
  document.querySelectorAll('.copy').forEach((btn) => {
    btn.addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(btn.dataset.copy);
        btn.textContent = '已复制';
        btn.classList.add('is-done');
        setTimeout(() => {
          btn.textContent = '复制';
          btn.classList.remove('is-done');
        }, 1600);
      } catch {
        btn.textContent = '请手动复制';
        setTimeout(() => { btn.textContent = '复制'; }, 1600);
      }
    });
  });

  /* 7. 导航栏当前分区高亮（Scroll-Spy） */
  const navLinks = [...document.querySelectorAll('#nav-links a')];
  const sections = navLinks
    .map((a) => document.querySelector(a.getAttribute('href')))
    .filter(Boolean);

  if ('IntersectionObserver' in window && sections.length) {
    const spy = new IntersectionObserver((entries) => {
      entries.forEach((entry) => {
        if (!entry.isIntersecting) return;
        const id = `#${entry.target.id}`;
        navLinks.forEach((a) => a.classList.toggle('is-current', a.getAttribute('href') === id));
      });
    }, { rootMargin: '-28% 0px -60% 0px' });
    sections.forEach((sec) => spy.observe(sec));
  }

  /* 8. 轻柔滚动入场 */
  const reveals = [...document.querySelectorAll('.reveal')];
  if ('IntersectionObserver' in window && reveals.length) {
    const io = new IntersectionObserver((entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-in');
          io.unobserve(entry.target);
        }
      });
    }, { threshold: 0.08 });
    reveals.forEach((el) => io.observe(el));
  } else {
    reveals.forEach((el) => el.classList.add('is-in'));
  }
})();
