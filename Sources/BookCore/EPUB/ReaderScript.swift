// 각 장(XHTML) 문서에 주입되는 스크립트.
// - CSS 다단(column)으로 페이지를 나누고 scrollLeft로 페이지를 넘긴다.
// - 위치는 body 텍스트 기준 문자 오프셋(UTF-16)으로 표현한다 → 글꼴/창 크기가 바뀌어도 유지됨.
// - 형광펜/검색 결과는 <mark>로 감싸 표시한다(텍스트 내용은 바뀌지 않으므로 오프셋 불변).
public enum ReaderScript {
    public static let source = #"""
(function () {
  if (window.bm) return;
  var bm = (window.bm = {});
  function post(m) { try { window.webkit.messageHandlers.bm.postMessage(m); } catch (e) {} }
  var TOUCH = 'ontouchstart' in window || navigator.maxTouchPoints > 0;
  // iPhone·iPad: 화면 폭에 맞춰 그리게 한다(없으면 980px로 그린 뒤 줄여 보인다).
  if (TOUCH) {
    var vp = document.querySelector('meta[name=viewport]');
    if (!vp) { vp = document.createElement('meta'); vp.name = 'viewport'; (document.head || document.documentElement).appendChild(vp); }
    vp.content = 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, shrink-to-fit=no, viewport-fit=cover';
  }

  var THEMES = {
    light: { bg: '#ffffff', fg: '#1d1d1f', link: '#0a5fd8', sel: 'rgba(0,122,255,.25)', a: 0.45 },
    sepia: { bg: '#f6efdf', fg: '#3f3122', link: '#8a5a12', sel: 'rgba(160,110,40,.25)', a: 0.45 },
    dark:  { bg: '#1e1e20', fg: '#d9d6cf', link: '#82b6ff', sel: 'rgba(120,170,255,.35)', a: 0.38 }
  };
  var HL = { yellow: '255,214,10', green: '102,217,102', blue: '90,174,255', pink: '255,115,166', purple: '178,133,255' };
  var S = { fontScale: 1, fontFamily: '', lineHeight: 0, margin: 48, theme: 'light', columns: 0, animate: true };
  var TOP = TOUCH ? 24 : 44, BOTTOM = TOUCH ? 28 : 36;
  var page = 0, anchor = 0, started = false;

  function root() { return document.scrollingElement || document.documentElement; }
  function W() { return window.innerWidth; }
  function cols() { return S.columns > 0 ? S.columns : (W() >= 1050 ? 2 : 1); }

  function styleEl() {
    var s = document.getElementById('bm-style');
    if (!s) {
      s = document.createElement('style');
      s.id = 'bm-style';
      (document.head || document.documentElement).appendChild(s);
    }
    return s;
  }

  function css() {
    var t = THEMES[S.theme] || THEMES.light;
    var M = Math.round(S.margin), n = cols(), H = window.innerHeight;
    // iOS WebKit은 column-count:1만으로는 쪽을 나누지 않으므로 단 폭도 적어 준다.
    var colW = Math.max(40, Math.floor((W() - 2 * M - (n - 1) * 2 * M) / n));
    var ff = S.fontFamily ? 'font-family:' + S.fontFamily + '!important;' : '';
    var lh = S.lineHeight > 0 ? 'line-height:' + S.lineHeight + '!important;' : '';
    var out = '';
    out += 'html{height:100vh!important;width:100vw!important;max-width:none!important;margin:0!important;padding:0!important;overflow:hidden!important;background:' + t.bg + '!important;font-size:' + (S.fontScale * 100).toFixed(1) + '%!important;-webkit-text-size-adjust:none!important;}';
    out += 'html:not(.bm-ready) body{visibility:hidden!important;}';
    out += 'body{box-sizing:border-box!important;height:100vh!important;width:100vw!important;min-width:0!important;max-width:none!important;margin:0!important;' +
           'padding:' + TOP + 'px ' + M + 'px ' + BOTTOM + 'px ' + M + 'px!important;' +
           'column-count:' + n + '!important;column-width:' + colW + 'px!important;column-gap:' + (2 * M) + 'px!important;column-fill:auto!important;column-rule:none!important;' +
           'background:' + t.bg + '!important;color:' + t.fg + '!important;overflow:visible!important;' + ff + lh + '}';
    if (ff) out += 'body *:not(code):not(pre):not(kbd):not(samp){' + ff + '}';
    if (lh) out += 'body p,body li,body div,body blockquote,body span,body dd,body dt,body td{' + lh + '}';
    if (S.theme !== 'light') {
      out += 'body *{color:inherit!important;background-color:transparent!important;border-color:' + t.fg + '40!important;}';
      out += 'body a,body a *{color:' + t.link + '!important;}';
    }
    out += 'img,svg,video,canvas,object{max-width:100%!important;max-height:' + (H - TOP - BOTTOM) + 'px!important;object-fit:contain;box-sizing:border-box;}';
    out += 'img,svg,figure,table{break-inside:avoid;-webkit-column-break-inside:avoid;}';
    out += 'pre{white-space:pre-wrap!important;}';
    out += 'mark.bm-hl{color:inherit!important;border-radius:2px;padding:0!important;}';
    for (var k in HL) out += 'mark.bm-hl[data-c="' + k + '"]{background:rgba(' + HL[k] + ',' + t.a + ')!important;}';
    out += 'mark.bm-hl.bm-note{border-bottom:2px dotted ' + t.fg + '99!important;}';
    out += 'mark.bm-search{background:rgba(255,140,0,.55)!important;color:inherit!important;border-radius:2px;box-shadow:0 0 0 2px rgba(255,140,0,.55);}';
    out += '::selection{background:' + t.sel + ';}';
    if (animOK()) out += 'html.bm-ready body{animation:bm-in .22s ease-out;}@keyframes bm-in{from{opacity:0}to{opacity:1}}';
    return out;
  }
  function applyCSS() { styleEl().textContent = css(); }

  // ---------- 텍스트 오프셋 ----------
  function walker() { return document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT); }
  function offsetOf(node, off) {
    var r = document.createRange();
    r.setStart(document.body, 0);
    try { r.setEnd(node, off); } catch (e) { return 0; }
    return r.toString().length;
  }
  function locate(target) {
    var w = walker(), acc = 0, n, last = null;
    while ((n = w.nextNode())) {
      var len = n.data.length;
      if (target < acc + len) return { node: n, offset: target - acc };
      acc += len; last = n;
    }
    return last ? { node: last, offset: last.data.length } : null;
  }
  function rectForOffset(off) {
    var loc = locate(off);
    if (!loc) return null;
    var r = document.createRange();
    var len = loc.node.data.length;
    for (var i = loc.offset; i < Math.min(len, loc.offset + 24); i++) {
      r.setStart(loc.node, i); r.setEnd(loc.node, i + 1);
      var rects = r.getClientRects();
      if (rects.length && (rects[0].width || rects[0].height)) return rects[0];
    }
    var el = loc.node.parentElement;
    return el ? el.getBoundingClientRect() : null;
  }

  // ---------- 페이지 ----------
  function pageCount() { return Math.max(1, Math.ceil((root().scrollWidth - 4) / W())); }
  function pageForRect(rect) {
    if (!rect) return 0;
    var x = rect.left + root().scrollLeft;
    return Math.max(0, Math.min(pageCount() - 1, Math.floor((x + 1) / W())));
  }
  function charLeft(n, i) {
    var r = document.createRange();
    r.setStart(n, i); r.setEnd(n, i + 1);
    var rc = r.getClientRects()[0];
    return rc ? rc.left : null;
  }
  function firstVisibleOffset() {
    var w = W();
    // 1) 빠른 경로: 페이지 왼쪽 위 지점의 캐럿
    var pts = [[S.margin + 2, TOP + 4], [S.margin + 24, TOP + 16]];
    for (var p = 0; p < pts.length; p++) {
      var cr = document.caretRangeFromPoint && document.caretRangeFromPoint(pts[p][0], pts[p][1]);
      if (cr && cr.startContainer.nodeType === 3 && document.body.contains(cr.startContainer)) {
        var lx = charLeft(cr.startContainer, Math.min(cr.startOffset, cr.startContainer.data.length - 1));
        if (lx !== null && lx >= -1 && lx < w) return offsetOf(cr.startContainer, cr.startOffset);
      }
    }
    // 2) 텍스트 노드를 훑어 이 페이지에 처음 보이는 글자를 찾는다
    var tw = walker(), acc = 0, n, r = document.createRange();
    while ((n = tw.nextNode())) {
      var len = n.data.length;
      if (len && /\S/.test(n.data)) {
        r.selectNodeContents(n);
        var b = r.getBoundingClientRect();
        if ((b.width || b.height) && b.right > 1) {
          if (b.left >= -1) return acc;
          var lo = 0, hi = len - 1;
          while (lo < hi) {
            var mid = (lo + hi) >> 1, l = charLeft(n, mid);
            if (l !== null && l >= -1) hi = mid; else lo = mid + 1;
          }
          return acc + lo;
        }
      }
      acc += len;
    }
    return acc;
  }
  // ---------- 애니메이션 ----------
  // scrollLeft는 즉시 목표 페이지로 옮기고, body에 반대 방향 transform을 준 뒤 0으로 transition 한다.
  // transform 전환은 GPU 합성 레이어에서 처리되므로 메인 스레드가 바빠도 끊기지 않는다.
  // 위치 계산(앵커)과 앱으로의 메시지는 애니메이션이 끝난 뒤에 한다.
  var anim = null;
  function animOK() {
    return S.animate && !(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches);
  }
  // user: 사용자가 직접 넘긴 쪽인지(앱이 막대를 숨길 때 쓴다).
  function report(user) { post({ type: 'page', page: page, pageCount: pageCount(), offset: anchor, user: !!user }); }
  function clearTransform() {
    var b = document.body;
    b.style.removeProperty('transition');
    b.style.removeProperty('transform');
    b.style.removeProperty('will-change');
  }
  function currentTx() {
    var t = getComputedStyle(document.body).transform;
    if (!t || t === 'none') return 0;
    var m = t.match(/matrix(3d)?\(([^)]+)\)/);
    if (!m) return 0;
    var v = m[2].split(',').map(parseFloat);
    return m[1] ? v[12] : v[4];
  }
  function detachAnim() {
    if (!anim) return;
    clearTimeout(anim.timer);
    document.body.removeEventListener('transitionend', anim.onEnd);
    anim = null;
  }
  function finishAnim() {
    if (!anim) return;
    detachAnim();
    clearTransform();
    anchor = firstVisibleOffset();
    report(true);
  }
  function stopAnim() { finishAnim(); }

  // 사용자가 페이지를 넘길 때
  function turnTo(p) {
    var n = pageCount();
    p = Math.max(0, Math.min(n - 1, p | 0));
    var el = root(), b = document.body, target = p * W();
    var visualFrom = el.scrollLeft - (anim ? currentTx() : 0);   // 넘기는 도중이면 지금 보이는 위치에서 이어간다
    detachAnim();
    page = p;
    var d = target - visualFrom;
    if (!animOK() || Math.abs(d) < 1) {
      clearTransform();
      el.scrollLeft = target;
      anchor = firstVisibleOffset();
      report(true);
      return;
    }
    b.style.setProperty('transition', 'none', 'important');
    b.style.setProperty('will-change', 'transform', 'important');
    b.style.setProperty('transform', 'translate3d(' + d + 'px,0,0)', 'important');
    el.scrollLeft = target;
    void b.offsetWidth;   // 시작 위치를 확정
    var dur = Math.round(Math.min(420, 300 + (Math.abs(d) / W() - 1) * 40));
    b.style.setProperty('transition', 'transform ' + dur + 'ms cubic-bezier(0.25, 0.8, 0.25, 1)', 'important');
    b.style.setProperty('transform', 'translate3d(0,0,0)', 'important');
    var a = (anim = {});
    a.onEnd = function (e) { if (e.target === b && e.propertyName === 'transform' && anim === a) finishAnim(); };
    b.addEventListener('transitionend', a.onEnd);
    a.timer = setTimeout(function () { if (anim === a) finishAnim(); }, dur + 250);
  }

  function setPage(p, keepAnchor) {
    stopAnim();
    var n = pageCount();
    page = Math.max(0, Math.min(n - 1, p | 0));
    root().scrollLeft = page * W();
    if (!keepAnchor) anchor = firstVisibleOffset();
    report();
  }
  function relayout() {
    if (!started) return;
    var atStart = page === 0, atEnd = page === pageCount() - 1 && page > 0;
    applyCSS();
    if (atStart) setPage(0, true);
    else if (atEnd && anchor === 0) setPage(pageCount() - 1);
    else setPage(pageForRect(rectForOffset(anchor)), true);
  }

  // ---------- 감싸기(<mark>) ----------
  function mk(cls) { var m = document.createElement('mark'); m.setAttribute('class', cls); return m; }
  function wrap(start, end, make) {
    if (!(end > start)) return;
    var w = walker(), acc = 0, n, targets = [];
    while ((n = w.nextNode())) {
      var len = n.data.length, s = acc, e = acc + len;
      acc = e;
      if (e <= start) continue;
      if (s >= end) break;
      targets.push([n, Math.max(0, start - s), Math.min(len, end - s)]);
    }
    targets.forEach(function (t) {
      var node = t[0], a = t[1], b = t[2];
      if (b <= a) return;
      var p = node.parentNode;
      if (!p || /^(script|style|title|head)$/i.test(p.nodeName)) return;
      if (!/\S/.test(node.data) && /^(table|tbody|thead|tr|ul|ol|dl|body|html|section|div)$/i.test(p.nodeName)) return;
      var target = node;
      if (a > 0) target = target.splitText(a);
      if (b - a < target.data.length) target.splitText(b - a);
      var m = make();
      p.insertBefore(m, target);
      m.appendChild(target);
    });
  }
  function unwrap(sel) {
    var list = document.querySelectorAll(sel);
    for (var i = 0; i < list.length; i++) {
      var m = list[i], p = m.parentNode;
      if (!p) continue;
      while (m.firstChild) p.insertBefore(m.firstChild, m);
      p.removeChild(m);
      p.normalize();
    }
  }

  // ---------- 공개 API ----------
  function targetPage(t) {
    t = t || {};
    switch (t.kind) {
      case 'end': return pageCount() - 1;
      case 'offset': return pageForRect(rectForOffset(t.offset));
      case 'fragment': {
        var el = document.getElementById(t.fragment);
        if (!el) { try { el = document.querySelector('[name="' + CSS.escape(t.fragment) + '"]'); } catch (e) {} }
        return el ? pageForRect(el.getBoundingClientRect()) : 0;
      }
      case 'search':
        unwrap('mark.bm-search');
        wrap(t.start, t.end, function () { return mk('bm-search'); });
        return pageForRect(rectForOffset(t.start));
      default: return 0;
    }
  }

  bm.navigate = function (t) {
    var p = targetPage(t);
    if (t && (t.kind === 'offset' || t.kind === 'search')) {
      anchor = t.kind === 'offset' ? t.offset : t.start;
      setPage(p, true);
    } else {
      setPage(p);
    }
  };

  bm.start = function (o) {
    o = o || {};
    S = Object.assign({}, S, o.settings || {});
    applyCSS();
    bm.setHighlights(o.highlights || []);
    started = true;
    bm.navigate(o.target);
    document.documentElement.classList.add('bm-ready');
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(relayout);
    Array.prototype.forEach.call(document.images, function (img) {
      if (!img.complete) img.addEventListener('load', relayout, { once: true });
    });
  };

  bm.applySettings = function (s) { S = Object.assign({}, S, s || {}); relayout(); };

  bm.setHighlights = function (list) {
    unwrap('mark.bm-hl');
    (list || []).forEach(function (h) {
      wrap(h.start, h.end, function () {
        var m = mk('bm-hl' + (h.note ? ' bm-note' : ''));
        m.setAttribute('data-id', h.id);
        m.setAttribute('data-c', h.color);
        if (h.note) m.setAttribute('title', h.note);
        return m;
      });
    });
  };

  bm.clearSearch = function () { unwrap('mark.bm-search'); };

  bm.selection = function () {
    var s = window.getSelection();
    if (!s || !s.rangeCount || s.isCollapsed) return null;
    var r = s.getRangeAt(0);
    if (!document.body.contains(r.commonAncestorContainer) && r.commonAncestorContainer !== document.body) return null;
    var start = offsetOf(r.startContainer, r.startOffset), end = offsetOf(r.endContainer, r.endOffset);
    var text = r.toString();
    // 앞뒤 공백 제외
    var lead = text.length - text.replace(/^\s+/, '').length;
    var trail = text.length - text.replace(/\s+$/, '').length;
    start += lead; end -= trail;
    if (end <= start) return null;
    return { start: start, end: end, text: text.trim() };
  };

  bm.clearSelection = function () { var s = window.getSelection(); if (s) s.removeAllRanges(); };
  bm.pagesFor = function (offs) { return (offs || []).map(function (o) { return pageForRect(rectForOffset(o)); }); };
  bm.snippet = function (o, n) { return (document.body.textContent || '').substr(o, n).replace(/\s+/g, ' ').trim(); };
  bm.next = function () { if (page < pageCount() - 1) turnTo(page + 1); else post({ type: 'nextChapter' }); };
  bm.prev = function () { if (page > 0) turnTo(page - 1); else post({ type: 'prevChapter' }); };
  bm.goToPage = function (p) { turnTo(p); };

  // 세 손가락 탭(찾아보기): 손가락 아래 낱말 하나만 골라 선택하고 위치를 돌려준다. 낱말이 없으면 null.
  bm.wordAt = function (x, y) {
    if (anim) return null;
    var r = document.caretRangeFromPoint ? document.caretRangeFromPoint(x, y) : null;
    if (!r || r.startContainer.nodeType !== 3) return null;
    var node = r.startContainer, text = node.data, off = r.startOffset;
    var start = -1, end = -1;
    if (window.Intl && Intl.Segmenter) {
      var segs = new Intl.Segmenter(undefined, { granularity: 'word' }).segment(text);
      for (var probe = off; probe >= Math.max(0, off - 1) && start < 0; probe--) {
        if (probe >= text.length) continue;
        var seg = segs.containing(probe);
        if (seg && seg.isWordLike) { start = seg.index; end = seg.index + seg.segment.length; }
      }
    } else {
      var re = /[\p{L}\p{N}'’-]/u;
      start = off; end = off;
      while (start > 0 && re.test(text[start - 1])) start--;
      while (end < text.length && re.test(text[end])) end++;
    }
    if (start < 0 || end <= start) return null;
    var w = document.createRange();
    w.setStart(node, start); w.setEnd(node, end);
    var rects = w.getClientRects(), hit = null;
    for (var i = 0; i < rects.length; i++) {
      var q = rects[i];
      if (x >= q.left - 3 && x <= q.right + 3 && y >= q.top - 3 && y <= q.bottom + 3) { hit = q; break; }
    }
    if (!hit) return null;   // 여백이나 줄 사이를 짚었으면 아무것도 하지 않는다
    var sel = window.getSelection();
    sel.removeAllRanges(); sel.addRange(w);
    var fs = parseFloat(getComputedStyle(node.parentElement || document.body).fontSize) || 16;
    return { text: w.toString(), x: hit.left, y: hit.bottom - fs * 0.22, fontSize: fs };
  };

  // ---------- 입력 ----------
  document.addEventListener('keydown', function (e) {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    var k = e.key;
    if ((k === 'ArrowRight' || k === 'ArrowDown') && !e.shiftKey || k === 'PageDown' || (k === ' ' && !e.shiftKey)) { e.preventDefault(); bm.next(); }
    else if ((k === 'ArrowLeft' || k === 'ArrowUp') && !e.shiftKey || k === 'PageUp' || (k === ' ' && e.shiftKey)) { e.preventDefault(); bm.prev(); }
    else if (k === 'Home') { e.preventDefault(); turnTo(0); }
    else if (k === 'End') { e.preventDefault(); turnTo(pageCount() - 1); }
  }, true);

  // 트랙패드 스와이프 / 마우스 휠 → 한 번에 한 페이지
  var wheelAcc = 0, wheelLock = false, wheelTimer = null;
  window.addEventListener('wheel', function (e) {
    e.preventDefault();
    clearTimeout(wheelTimer);
    wheelTimer = setTimeout(function () { wheelLock = false; wheelAcc = 0; }, 160);
    if (wheelLock) return;
    var d = Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY;
    wheelAcc += d;
    if (Math.abs(wheelAcc) > 24) {
      wheelLock = true;
      if (wheelAcc > 0) bm.next(); else bm.prev();
      wheelAcc = 0;
    }
  }, { passive: false });

  // 페이지 좌우 가장자리 클릭(탭)으로 넘기기. 터치 화면은 가장자리를 넓게 잡고, 가운데를 탭하면 앱에 알린다.
  var swiped = false;
  document.addEventListener('click', function (e) {
    if (e.defaultPrevented || e.button !== 0) return;
    if (swiped) { swiped = false; return; }
    if (e.target && e.target.closest && e.target.closest('a')) return;
    var s = window.getSelection();
    if (s && !s.isCollapsed) { if (TOUCH) bm.clearSelection(); return; }
    var w = W(), edge = TOUCH ? 0.25 : 0.1;
    var m = TOUCH && e.target && e.target.closest ? e.target.closest('mark.bm-hl') : null;
    if (m) { post({ type: 'tapHighlight', id: m.getAttribute('data-id') }); return; }
    if (e.clientX < w * edge) bm.prev();
    else if (e.clientX > w * (1 - edge)) bm.next();
    else post({ type: 'tapCenter' });
  });

  // 손가락으로 옆으로 쓸어 넘기기
  if (TOUCH) {
    var tx0 = 0, ty0 = 0, tt0 = 0, tracking = false;
    document.addEventListener('touchstart', function (e) {
      if (e.touches.length !== 1) { tracking = false; return; }
      tracking = true; swiped = false;
      tx0 = e.touches[0].clientX; ty0 = e.touches[0].clientY; tt0 = Date.now();
    }, { passive: true });
    document.addEventListener('touchmove', function (e) {
      // 글자 선택 중이 아니면 웹 문서가 직접 움직이지 않게 한다.
      var s = window.getSelection();
      if (tracking && (!s || s.isCollapsed)) e.preventDefault();
    }, { passive: false });
    document.addEventListener('touchend', function (e) {
      if (!tracking) return;
      tracking = false;
      var s = window.getSelection();
      if (s && !s.isCollapsed) return;
      var t = e.changedTouches[0], dx = t.clientX - tx0, dy = t.clientY - ty0;
      if (Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(dy) * 1.2 && Date.now() - tt0 < 800) {
        swiped = true;
        setTimeout(function () { swiped = false; }, 400);
        if (dx < 0) bm.next(); else bm.prev();
      }
    }, { passive: true });
  }

  // 선택한 글자의 화면 위치(형광펜 메뉴를 띄울 자리)
  bm.selectionRect = function () {
    var s = window.getSelection();
    if (!s || !s.rangeCount || s.isCollapsed) return null;
    var r = s.getRangeAt(0).getBoundingClientRect();
    return { x: r.left, y: r.top, width: r.width, height: r.height };
  };

  var lastHas = false;
  document.addEventListener('selectionchange', function () {
    var s = window.getSelection(), has = !!(s && !s.isCollapsed);
    if (has !== lastHas) { lastHas = has; post({ type: 'selection', has: has }); }
  });

  document.addEventListener('contextmenu', function (e) {
    var m = e.target && e.target.closest ? e.target.closest('mark.bm-hl') : null;
    post({ type: 'context', highlightId: m ? m.getAttribute('data-id') : null });
  }, true);

  var rt = null;
  window.addEventListener('resize', function () { clearTimeout(rt); rt = setTimeout(relayout, 60); });

  applyCSS();
  setTimeout(function () { document.documentElement.classList.add('bm-ready'); }, 3000);
})();
"""#
}
