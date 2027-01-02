(() => {
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];

  /* 1. 首屏：黄线从左边的划线连到右边卡片的摘录；「连读」切到连读视图 */
  const hero = $('#hero');
  const thread = $('#thread');

  function drawThread() {
    const o = hero.getBoundingClientRect();
    // 划线折行时从最靠右的那一行出发，线才不会横穿正文
    const a = [...$('#from').getClientRects()].reduce((x, y) => (y.right > x.right ? y : x));
    const b = $('#to').getBoundingClientRect();
    const left = $('#from').closest('.pane').getBoundingClientRect();
    const right = $('#card').getBoundingClientRect();
    const stacked = right.top > left.bottom;
    const ay = a.bottom - 1 - o.top;
    const by = b.top + b.height / 2 - o.top;
    const x = (v) => v - o.left;
    thread.toggleAttribute('hidden', stacked);
    if (stacked) return;
    const mid = (x(left.right) + x(right.left)) / 2;
    $('path', thread).setAttribute('d',
      `M${x(a.right)},${ay} H${x(left.right)} C${mid},${ay} ${mid},${by} ${x(right.left)},${by} H${x(b.left)}`);
    $('circle', thread).setAttribute('cx', x(b.left) + 1.5);
    $('circle', thread).setAttribute('cy', by);
  }
  drawThread();
  new ResizeObserver(drawThread).observe(hero);

  function showChain(on) {
    hero.classList.toggle('is-chain', on);
    $('#view-chain').inert = !on;
    $('#view-card').inert = on;
    $('#view-chain').scrollTop = 0;
    $(on ? '#chain-close' : '#chain-open').focus({ preventScroll: true });
  }
  $('#chain-open').addEventListener('click', () => showChain(true));
  $('#chain-close').addEventListener('click', () => showChain(false));

  /* 2. 主窗口截图的浅色 / 深色，默认跟随系统 */
  const shot = $('#reader-shot');
  function setTheme(name) {
    const src = `assets/reader-${name}`;
    $('img', shot).src = `${src}.webp`;
    $('source', shot).srcset = `${src}-m.webp`;
    $$('[data-theme]', shot).forEach((b) => b.setAttribute('aria-pressed', b.dataset.theme === name));
  }
  $$('[data-theme]', shot).forEach((b) => b.addEventListener('click', () => setTheme(b.dataset.theme)));
  if (matchMedia('(prefers-color-scheme: dark)').matches) setTheme('dark');

  /* 3. 划线样式 */
  const notes = $('#notes');
  for (const kind of ['style', 'color']) {
    const btns = $$(`.tools [data-${kind}]`, notes);
    btns.forEach((b) => b.addEventListener('click', () => {
      btns.forEach((x) => x.setAttribute('aria-pressed', x === b));
      $$('mark', notes).forEach((m) => { m.dataset[kind] = b.dataset[kind]; });
    }));
  }

  /* 4. 按下真实键盘，对应的键帽跟着动 */
  const keys = new Map($$('#keys [data-key]').map((el) => [el.dataset.key, el]));
  const keyOf = (e) => (e.metaKey || e.ctrlKey || e.altKey ? null : keys.get(e.key.toLowerCase()));
  addEventListener('keydown', (e) => keyOf(e)?.classList.add('is-hit'));
  addEventListener('keyup', () => keys.forEach((el) => el.classList.remove('is-hit')));

  /* 5. 截图放大 */
  const box = $('#lightbox');
  $$('.zoom').forEach((b) => b.addEventListener('click', () => {
    const img = $('img', b);
    $('#lightbox-img').src = img.currentSrc.replace('-m.webp', '.webp'); // 手机上显示的是裁过的，放大看整张
    $('#lightbox-img').alt = img.alt;
    box.showModal();
  }));
  box.addEventListener('click', () => box.close());

  /* 6. 复制命令 */
  $$('.copy').forEach((btn) => btn.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(btn.previousElementSibling.textContent);
      btn.textContent = '已复制';
    } catch {
      btn.textContent = '请手动复制';
    }
    setTimeout(() => { btn.textContent = '复制'; }, 1600);
  }));
})();
