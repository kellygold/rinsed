(() => {
  const section = document.querySelector('#how.flow');
  const button = section.querySelector('.flow-replay');
  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  const root = document.documentElement;
  // Open the shared review link directly at the diagram, skipping the long hero scroll.
  if (location.hash === '#how') {
    root.style.scrollBehavior = 'auto';
    window.addEventListener('load', () => {
      requestAnimationFrame(() => root.style.removeProperty('scroll-behavior'));
    }, {once:true});
  }
  let seen = false, visible = false, folderVisible = false, ready = false, timer;
  function stop() {
    clearTimeout(timer);
    ready = false;
    section.classList.remove('playing','saving');
  }
  function showSave() {
    if (!ready || !folderVisible) return;
    ready = false;
    section.classList.add('saving');
    timer = setTimeout(stop, 2100);
  }
  function play() {
    stop();
    seen = true;
    void section.offsetWidth;
    section.classList.add('playing');
    timer = setTimeout(() => {
      ready = true;
      showSave();
    }, 3680);
  }
  function sync() {
    button.hidden = reduced.matches || root.classList.contains('paused');
    if (button.hidden) stop();
    else if (visible && !seen) play();
  }
  // Hold the final pulse until the destination is visible on short screens.
  new IntersectionObserver(([entry]) => {
    folderVisible = entry.intersectionRatio >= .9;
    showSave();
  }, {threshold:[0,.9]}).observe(section.querySelector('.local-folder'));
  button.addEventListener('click', play);
  new MutationObserver(sync).observe(root, {attributes:true, attributeFilter:['class']});
  reduced.addEventListener('change', sync);
  new IntersectionObserver(([entry]) => {
    visible = entry.intersectionRatio >= .9;
    sync();
  }, {threshold:[0,.9]}).observe(section.querySelector('.detect'));
  sync();
})();
