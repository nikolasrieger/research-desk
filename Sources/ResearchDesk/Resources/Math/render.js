window.renderFormula = function(source) {
  const target = document.getElementById('formula');
  try { katex.render(source, target, {displayMode: true, throwOnError: false, trust: false, maxExpand: 1000, maxSize: 50}); }
  catch (_) { target.textContent = source; }
  const report = () => window.webkit.messageHandlers.formulaSize.postMessage(Math.ceil(document.documentElement.scrollHeight));
  report();
  if (document.fonts) document.fonts.ready.then(report);
};
