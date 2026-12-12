window.renderFormula = function(source, display, token) {
  const target = document.getElementById('formula');
  target.replaceChildren();
  function math(value, block) {
    const element = document.createElement(block ? 'div' : 'span');
    try { katex.render(value, element, {displayMode: block, throwOnError: false, trust: false, maxExpand: 1000, maxSize: 50}); }
    catch (_) { element.textContent = value; }
    target.appendChild(element);
  }
  if (display) { math(source, true); }
  else {
    let i = 0, text = '', inCode = false;
    function flush() { if (text) { target.appendChild(document.createTextNode(text)); text = ''; } }
    while (i < source.length) {
      if (source[i] === '`') { inCode = !inCode; text += source[i++]; continue; }
      if (source[i] === '\\' && i + 1 < source.length) { text += source.slice(i, i + 2); i += 2; continue; }
      if (!inCode && source[i] === '$') {
        const delimiter = source[i + 1] === '$' ? '$$' : '$';
        const end = source.indexOf(delimiter, i + delimiter.length);
        if (end > i + delimiter.length && !/\s/.test(source[i + delimiter.length]) && !/\s/.test(source[end - 1])) {
          flush(); math(source.slice(i + delimiter.length, end), false); i = end + delimiter.length; continue;
        }
      }
      text += source[i++];
    }
    flush();
  }
  const report = () => window.webkit.messageHandlers.formulaSize.postMessage({height: Math.ceil(target.scrollHeight), token});
  if (document.fonts) document.fonts.ready.then(report);
  else report();
};
