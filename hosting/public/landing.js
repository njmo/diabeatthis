/* Each chapter owns its visual. The desktop stage moves the same DOM nodes. */
const story = document.querySelector('[data-story]');
const stage = story.querySelector('[data-story-stage]');
const chapters = [...story.querySelectorAll('.chapter')];
const visuals = chapters.map(chapter => chapter.querySelector('[data-story-visual]'));
const stickyLayout = window.matchMedia(
  '(min-width: 880px) and (min-height: 700px) and (prefers-reduced-motion: no-preference)',
);
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
let currentChapter = null;
let frame = 0;
let revealObserver = null;

function updateStory() {
  frame = 0;
  if (!stickyLayout.matches) return;
  const readingLine = window.innerHeight * 0.48;
  const chapter = chapters.reduce((closest, candidate) => {
    const rect = candidate.getBoundingClientRect();
    const distance = Math.abs(rect.top + rect.height / 2 - readingLine);
    return distance < closest.distance ? { candidate, distance } : closest;
  }, { candidate: chapters[0], distance: Infinity }).candidate;
  if (chapter === currentChapter) return;
  currentChapter = chapter;
  visuals.forEach((visual, index) => {
    const active = chapters[index] === chapter;
    visual.classList.toggle('is-current', active);
    visual.inert = !active;
    visual.setAttribute('aria-hidden', String(!active));
  });
}

function scheduleStoryUpdate() {
  if (!frame) frame = requestAnimationFrame(updateStory);
}

function arrangeStory() {
  currentChapter = null;
  story.classList.toggle('story-enhanced', stickyLayout.matches);
  visuals.forEach((visual, index) => {
    if (stickyLayout.matches) {
      stage.append(visual);
      return;
    }
    chapters[index].append(visual);
    visual.classList.remove('is-current');
    visual.inert = false;
    visual.removeAttribute('aria-hidden');
  });
  scheduleStoryUpdate();
}

function arrangeReveal() {
  revealObserver?.disconnect();
  document.body.classList.remove('reveal-ready');
  if (reducedMotion.matches || !('IntersectionObserver' in window)) return;
  revealObserver = new IntersectionObserver(entries => {
    entries.forEach(({ target, isIntersecting }) => {
      if (!isIntersecting) return;
      target.classList.add('is-visible');
      revealObserver.unobserve(target);
    });
  }, { threshold: 0.08 });

  document.querySelectorAll('.reveal').forEach(element => {
    if (element.getBoundingClientRect().top < window.innerHeight) element.classList.add('is-visible');
    else revealObserver.observe(element);
  });
  document.body.classList.add('reveal-ready');
}

function fragmentTarget() {
  try {
    return document.getElementById(decodeURIComponent(window.location.hash.slice(1)));
  } catch {
    return null;
  }
}

function handleFragment() {
  const target = fragmentTarget();
  document.querySelectorAll('.languages a:not([aria-current])').forEach(link => {
    const url = new URL(link.href);
    url.hash = target ? window.location.hash : '';
    link.href = url.href;
  });

  scheduleStoryUpdate();
}

arrangeStory();
arrangeReveal();
handleFragment();
window.addEventListener('hashchange', handleFragment);
window.addEventListener('scroll', scheduleStoryUpdate, { passive: true });
window.addEventListener('resize', scheduleStoryUpdate, { passive: true });
stickyLayout.addEventListener('change', arrangeStory);
reducedMotion.addEventListener('change', arrangeReveal);
