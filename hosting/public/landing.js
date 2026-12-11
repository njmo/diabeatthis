/* Progressive enhancement: the static HTML already contains every scene. */
(() => {
  const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
  const story = document.querySelector('[data-story]');
  let frame = 0;
  let current = -1;
  let observer = null;
  const chapters = story ? [...story.querySelectorAll('[data-scene]')] : [];
  const slides = story ? [...story.querySelectorAll('[data-slide]')] : [];
  const steps = story ? [...story.querySelectorAll('[data-step]')] : [];

  const updateScene = () => {
    frame = 0;
    if (motion.matches || !story) return;
    const anchor = window.innerHeight * 0.49;
    let active = 0;
    let distance = Infinity;
    chapters.forEach((chapter, index) => {
      const rect = chapter.getBoundingClientRect();
      const delta = Math.abs(rect.top + rect.height / 2 - anchor);
      if (delta < distance) { distance = delta; active = index; }
    });
    if (active === current) return;
    current = active;
    slides.forEach((slide, index) => slide.classList.toggle('is-active', index === active));
    steps.forEach((step, index) => {
      if (index === active) step.setAttribute('aria-current', 'step');
      else step.removeAttribute('aria-current');
    });
  };
  const schedule = () => { if (!frame) frame = requestAnimationFrame(updateScene); };
  function applyMotionPreference() {
    if (observer) { observer.disconnect(); observer = null; }
    document.body.classList.remove('reveal-ready');
    if (story) story.classList.toggle('story-enhanced', !motion.matches);
    if (motion.matches) return;
    if ('IntersectionObserver' in window) {
      observer = new IntersectionObserver(entries => {
        entries.forEach(({target, isIntersecting}) => {
          if (isIntersecting) { target.classList.add('is-visible'); observer.unobserve(target); }
        });
      }, {threshold: 0.08});
      document.querySelectorAll('.reveal').forEach(element => {
        if (element.getBoundingClientRect().top < window.innerHeight) element.classList.add('is-visible');
        else observer.observe(element);
      });
      document.body.classList.add('reveal-ready');
    }
    schedule();
  }
  applyMotionPreference();
  window.addEventListener('scroll', schedule, {passive: true});
  window.addEventListener('resize', schedule, {passive: true});
  motion.addEventListener?.('change', applyMotionPreference);
})();
