/* Each chapter owns its visual. The sticky stage reuses the same DOM nodes. */
function setupStory(story) {
  const stage = story.querySelector('[data-story-stage]');
  const chapters = [...story.querySelectorAll('.chapter')];
  const visuals = chapters.map(chapter => chapter.querySelector('[data-story-visual]'));
  const desktopLayout = window.matchMedia(
    '(min-width: 880px) and (min-height: 700px) and (prefers-reduced-motion: no-preference)',
  );
  const mobileLayout = story.classList.contains('feature-flow')
    ? window.matchMedia('(max-width: 879px) and (min-height: 640px) and (prefers-reduced-motion: no-preference)')
    : null;
  const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  let currentChapter = null;
  let frame = 0;
  let revealObserver = null;

  function updateStory() {
    frame = 0;
    if (!desktopLayout.matches && !mobileLayout?.matches) return;
    let readingLine = window.innerHeight * 0.48;
    if (mobileLayout?.matches) {
      const stageBottom = stage.getBoundingClientRect().bottom;
      readingLine = stageBottom + Math.max(0, window.innerHeight - stageBottom) * 0.45;
    }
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
    const sticky = desktopLayout.matches || mobileLayout?.matches;
    story.classList.toggle('story-enhanced', Boolean(sticky));
    visuals.forEach((visual, index) => {
      if (sticky) {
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

  arrangeStory();
  arrangeReveal();
  window.addEventListener('scroll', scheduleStoryUpdate, { passive: true });
  window.addEventListener('resize', scheduleStoryUpdate, { passive: true });
  desktopLayout.addEventListener('change', arrangeStory);
  mobileLayout?.addEventListener('change', arrangeStory);
  reducedMotion.addEventListener('change', arrangeReveal);
}

const demoLink = document.querySelector('.demo-link');
const movedFragments = new Set([
  'story-title', 'scene-1', 'scene-1-choice', 'scene-2',
  'consultation-details', 'scene-2-invite', 'scene-2-compose', 'scene-2-context',
  'scene-2-answered', 'scene-2-review', 'watch-meals', 'watch-meal-waiting',
  'watch-meal-ready', 'watch-meal-eating', 'scene-4-portions', 'scene-4-shortfall',
  'analysis', 'analysis-title', 'meal-analysis', 'scene-4-add-on-request',
  'meal-alternative-title', 'family-title', 'decisions', 'communication-title',
  'photo', 'photo-title', 'restaurant', 'restaurant-title',
  'restaurant-chart', 'activity-title', 'activity-planning', 'target-reminders',
  'activity-meals', 'day-review', 'day-title', 'scene-3',
  'scene-4', 'day-analysis', 'low-treatment', 'integration-title',
  'food', 'activity', 'integration',
]);

function handleFragment() {
  let id;
  try {
    id = decodeURIComponent(window.location.hash.slice(1));
  } catch {
    id = '';
  }

  if (demoLink && movedFragments.has(id)) {
    const url = new URL(demoLink.href);
    url.hash = id;
    window.location.replace(url.href);
    return;
  }

  const target = document.getElementById(id);
  document.querySelectorAll('.languages a:not([aria-current])').forEach(link => {
    const url = new URL(link.href);
    url.hash = target ? window.location.hash : '';
    link.href = url.href;
  });
}

const story = document.querySelector('[data-story]');
if (story) setupStory(story);

function setupScreenPreviews() {
  const phones = document.querySelectorAll('.demo-page main figure .phone');
  if (!phones.length) return;

  const dialog = document.createElement('dialog');
  if (typeof dialog.showModal !== 'function') return;

  const polish = document.documentElement.lang === 'pl';
  dialog.className = 'screen-preview';
  dialog.setAttribute('aria-label', polish ? 'Powiększony zrzut' : 'Enlarged screenshot');

  const toolbar = document.createElement('div');
  toolbar.className = 'screen-preview-toolbar';
  const close = document.createElement('button');
  close.type = 'button';
  close.textContent = polish ? 'Zamknij' : 'Close';
  close.addEventListener('click', () => dialog.close());
  toolbar.append(close);

  const preview = new Image();
  dialog.append(toolbar, preview);
  dialog.addEventListener('click', event => {
    if (event.target === dialog) dialog.close();
  });
  document.body.append(dialog);

  for (const phone of phones) {
    const screenshot = phone.querySelector('.handoff-pip img') ?? phone.querySelector('.phone-screen img');
    if (!screenshot) continue;

    const zoom = document.createElement('button');
    zoom.type = 'button';
    zoom.className = 'screen-zoom';
    zoom.textContent = '+';
    const zoomLabel = polish ? 'Powiększ zrzut' : 'Enlarge screenshot';
    zoom.setAttribute('aria-label', `${zoomLabel} – ${screenshot.alt}`);
    zoom.addEventListener('click', () => {
      preview.src = screenshot.currentSrc || screenshot.src;
      preview.alt = screenshot.alt;
      dialog.showModal();
      dialog.scrollTop = 0;
    });
    phone.append(zoom);
  }
}

setupScreenPreviews();
handleFragment();
window.addEventListener('hashchange', handleFragment);
