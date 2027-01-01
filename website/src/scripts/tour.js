const tour = document.querySelector('[data-tour]');
const hero = document.querySelector('.hero');
const scenes = [...tour.querySelectorAll('.chapter')];
const links = [...tour.querySelectorAll('.tour-links a')];
const pin = tour.querySelector('.pin');
const track = document.createElement('div');
track.className = 'track';
const stops = scenes.map(() => track.appendChild(document.createElement('div')));
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const clamp = n => Math.min(1, Math.max(0, n));
const chat = tour.querySelector('.chat');
const input = chat.querySelector('.input');
const prompt = chat.querySelector('.bubble').textContent;
const state = chat.querySelector('.state');
const response = chat.querySelector('.response span');
const reply = response.textContent;
response.parentElement.dataset.reply = reply;
const before = tour.querySelector('.before');
const strip = tour.querySelector('.capture-strip');
let pending = false;

function conversation(p) {
  const typing = p < .43;
  chat.toggleAttribute('data-typing', typing);
  chat.toggleAttribute('data-sent', !typing && p < .54);
  chat.toggleAttribute('data-running', p >= .54 && p < .71);
  input.textContent = typing ? prompt.slice(0, Math.ceil(prompt.length * clamp(.16 + p * 2.35))) : 'Ask anything';
  state.textContent = p < .71 ? 'Running…' : '✓ Created';
  chat.style.setProperty('--lift', `${42 * (1 - clamp((p - .4) / .14))}%`);
  response.textContent = reply.slice(0, Math.ceil(reply.length * clamp((p - .71) / .18)));
}

function capture(p) {
  // Two rows of four native captures. Pause on the picker and selected date.
  const frames = [0, 1, 2, 3, 4, 5, 5, 6, 6, 7];
  const tile = frames[Math.min(Math.floor(p * frames.length), frames.length - 1)];
  strip.style.backgroundPosition = `${tile % 4 * 100 / 3}% ${Math.floor(tile / 4) * 100}%`;
}

function render() {
  pending = false;
  if (!track.isConnected) return;
  const heroRect = hero.getBoundingClientRect();
  const bounds = stops.map(stop => stop.getBoundingClientRect());
  const index = Math.max(0, bounds.findLastIndex(rect => rect.top <= 1));
  const p = clamp(-bounds[index].top / bounds[index].height);
  hero.style.setProperty('--hero-progress', clamp(-heroRect.top / heroRect.height));
  scenes.forEach((scene, i) => {
    scene.classList.toggle('active', i === index);
    if (i === index) links[i].setAttribute('aria-current', 'location');
    else links[i].removeAttribute('aria-current');
    links[i].style.setProperty('--played', i < index ? 1 : i === index ? p : 0);
  });
  const scene = scenes[index];
  const id = scene.dataset.scene;
  if (id === 'agents') conversation(p);
  if (id === 'today') before.classList.toggle('show', p < .48);
  if (id === 'capture') capture(p);
}

function schedule() {
  if (!pending) requestAnimationFrame(render);
  pending = true;
}

function layout() {
  const enabled = !reduced.matches && innerHeight >= 440;
  tour.toggleAttribute('data-enhanced', enabled);
  // Fall back to the complete, stacked transcript when the pin would clip.
  const fits = enabled && pin.querySelector('.scenes').offsetHeight +
    pin.querySelector('nav').offsetHeight + parseFloat(getComputedStyle(pin).rowGap) <= pin.clientHeight;
  tour.toggleAttribute('data-enhanced', fits);
  if (fits === track.isConnected) return;
  scenes.forEach((scene, i) => {
    (fits ? scene : stops[i]).removeAttribute('id');
    (fits ? stops[i] : scene).id = scene.dataset.scene;
  });
  if (fits) {
    tour.prepend(track);
    render();
  } else {
    track.remove();
    conversation(1);
    hero.style.removeProperty('--hero-progress');
    links.forEach(link => { link.removeAttribute('aria-current'); link.style.removeProperty('--played'); });
  }
}

window.addEventListener('scroll', schedule, {passive:true});
window.addEventListener('resize', () => { layout(); schedule(); });
reduced.addEventListener('change', layout);
layout();
