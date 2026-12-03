// One assistant chat message: Markdown + KaTeX, sized to its content by the Swift side.
// Swift -> JS: window.update(text, streaming). JS -> Swift: messageHandlers.chat.postMessage({type: 'height' | 'open'}).
'use strict';

(function () {
  const h = window.digestHelpers;
  const md = window.markdownit({ html: false, linkify: true, typographer: false });
  const msg = document.getElementById('msg');
  let drawn = false;     // heights are reported only once a message is on the page, never for the empty page

  function post(m) {
    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.chat;
    if (handler) handler.postMessage(m); else console.log('postMessage', JSON.stringify(m));
  }

  window.update = function (text, streaming) {
    msg.innerHTML = h.renderMarkdown(md, streaming ? h.openMathCut(text) : text, new Set(), false);
    window.renderMathInElement(msg, {
      delimiters: [
        { left: '$$', right: '$$', display: true },
        { left: '\\[', right: '\\]', display: true },
        { left: '\\(', right: '\\)', display: false },
        { left: '$', right: '$', display: false },
      ],
      throwOnError: false,
    });
    drawn = true;
    reportHeight();
  };

  let lastHeight = -1;
  function reportHeight() {
    const height = Math.ceil(msg.getBoundingClientRect().height);
    if (!drawn || height === lastHeight) return;
    lastHeight = height;
    post({ type: 'height', height });
  }
  new ResizeObserver(reportHeight).observe(msg);

  // Links open in the browser (Swift checks the scheme); the view itself never navigates.
  document.addEventListener('click', (e) => {
    const a = e.target.closest('a[href]');
    if (!a) return;
    e.preventDefault();
    post({ type: 'open', url: a.href });
  });
})();
